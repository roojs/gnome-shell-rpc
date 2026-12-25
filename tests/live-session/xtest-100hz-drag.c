/* Out-of-process 100 Hz XTest horizontal drag + mid-drag X11 scanout verifier.
 *
 * Drives pointer motion at a true fixed interval (e.g. 10 ms = 100 Hz) from
 * an independent OS process so events queue onto Mutter's main loop even while
 * gsr-smoke is inside an RPC handler. A second thread grabs Mutter's X11 stage
 * window via XGetImage while button 1 is still held down and fails (exit 1) if
 * mid-drag scanout pixels do not change (excluding the pointer band).
 *
 * Usage:
 *   xtest-100hz-drag <x0> <y0> <x1> <y1> <step_ms> <steps> <stage_w> <stage_h> [ppm_dir]
 *
 * Coordinates x0, y0, x1, y1 are in stage space; window root origin is queried
 * directly from the mapped X11 stage window matching stage_w x stage_h.
 */
#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/extensions/XTest.h>

#define NUM_FRAMES 4
#define CURSOR_MASK_HALF_H 32
#define PANEL_SKIP_Y 36
#define MIN_DIFF_PIXELS 1000

struct capture_args {
	Window win;
	int stage_w;
	int stage_h;
	int drag_ms;
	int drag_y;
	const char *ppm_dir;
	uint8_t *frames[NUM_FRAMES];
	int captured;
	int ok;
};

static int64_t
now_ms(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (int64_t) ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void
sleep_until_ns(int64_t target_ns)
{
	struct timespec ts;
	ts.tv_sec = target_ns / 1000000000LL;
	ts.tv_nsec = target_ns % 1000000000LL;
	while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &ts, NULL) == EINTR) {
	}
}

static void
sleep_ms(int ms)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	int64_t ns = (int64_t) ts.tv_sec * 1000000000LL + ts.tv_nsec
		+ (int64_t) ms * 1000000LL;
	sleep_until_ns(ns);
}

static Window
find_stage_window(Display *dpy, Window parent, int want_w, int want_h, int depth)
{
	Window root_ret;
	Window parent_ret;
	Window *children = NULL;
	unsigned int nchildren = 0;

	if (depth > 4)
		return None;
	if (!XQueryTree(dpy, parent, &root_ret, &parent_ret, &children, &nchildren))
		return None;

	Window found = None;
	for (unsigned int i = 0; i < nchildren && found == None; i++) {
		XWindowAttributes attr;
		if (XGetWindowAttributes(dpy, children[i], &attr)
				&& attr.map_state == IsViewable
				&& attr.class == InputOutput
				&& attr.width == want_w
				&& attr.height == want_h) {
			found = children[i];
			break;
		}
		found = find_stage_window(dpy, children[i], want_w, want_h, depth + 1);
	}
	if (children != NULL)
		XFree(children);
	return found;
}

static int
x_err_ignore(Display *dpy, XErrorEvent *ev)
{
	(void) dpy;
	(void) ev;
	return 0;
}

static uint8_t *
grab_rgb(Display *dpy, Window win, int w, int h)
{
	XImage *img = XGetImage(dpy, win, 0, 0, (unsigned int) w, (unsigned int) h,
		AllPlanes, ZPixmap);
	if (img == NULL)
		return NULL;

	uint8_t *rgb = malloc((size_t) w * (size_t) h * 3);
	if (rgb == NULL) {
		XDestroyImage(img);
		return NULL;
	}

	unsigned long rm = img->red_mask;
	unsigned long gm = img->green_mask;
	unsigned long bm = img->blue_mask;
	int rs = 0;
	int gs = 0;
	int bs = 0;
	while (rm != 0 && (rm & 1) == 0) {
		rm >>= 1;
		rs++;
	}
	while (gm != 0 && (gm & 1) == 0) {
		gm >>= 1;
		gs++;
	}
	while (bm != 0 && (bm & 1) == 0) {
		bm >>= 1;
		bs++;
	}

	size_t idx = 0;
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			unsigned long px = XGetPixel(img, x, y);
			rgb[idx++] = (uint8_t) ((px & img->red_mask) >> rs);
			rgb[idx++] = (uint8_t) ((px & img->green_mask) >> gs);
			rgb[idx++] = (uint8_t) ((px & img->blue_mask) >> bs);
		}
	}
	XDestroyImage(img);
	return rgb;
}

static void
write_ppm(const char *dir, int idx, const uint8_t *rgb, int w, int h)
{
	char path[512];
	snprintf(path, sizeof path, "%s/mid-drag-%d.ppm", dir, idx);
	FILE *f = fopen(path, "wb");
	if (f == NULL)
		return;
	fprintf(f, "P6\n%d %d\n255\n", w, h);
	fwrite(rgb, 1, (size_t) w * (size_t) h * 3, f);
	fclose(f);
}

static int
count_diff_pixels(const uint8_t *a, const uint8_t *b, int w, int h, int drag_y)
{
	int changed = 0;
	for (int y = PANEL_SKIP_Y; y < h; y++) {
		if (y >= drag_y - CURSOR_MASK_HALF_H && y <= drag_y + CURSOR_MASK_HALF_H)
			continue;
		size_t row = (size_t) y * (size_t) w * 3;
		for (int x = 0; x < w; x++) {
			size_t i = row + (size_t) x * 3;
			int dr = (int) a[i] - (int) b[i];
			int dg = (int) a[i + 1] - (int) b[i + 1];
			int db = (int) a[i + 2] - (int) b[i + 2];
			if (dr < 0)
				dr = -dr;
			if (dg < 0)
				dg = -dg;
			if (db < 0)
				db = -db;
			if (dr > 4 || dg > 4 || db > 4)
				changed++;
		}
	}
	return changed;
}

static void *
capture_thread_fn(void *arg)
{
	struct capture_args *ca = arg;
	Display *dpy = XOpenDisplay(NULL);
	if (dpy == NULL) {
		ca->ok = 0;
		return NULL;
	}
	XSetErrorHandler(x_err_ignore);

	/* Capture 4 frames strictly inside [30%, 90%] of the active drag window. */
	int64_t t0 = now_ms();
	for (int i = 0; i < NUM_FRAMES; i++) {
		int target_offset = (ca->drag_ms * (30 + i * 20)) / 100;
		int wait = target_offset - (int) (now_ms() - t0);
		if (wait > 0)
			sleep_ms(wait);
		ca->frames[i] = grab_rgb(dpy, ca->win, ca->stage_w, ca->stage_h);
		if (ca->frames[i] != NULL) {
			ca->captured++;
			if (ca->ppm_dir != NULL)
				write_ppm(ca->ppm_dir, i, ca->frames[i],
					ca->stage_w, ca->stage_h);
		}
	}

	XCloseDisplay(dpy);
	ca->ok = (ca->captured == NUM_FRAMES);
	return NULL;
}

int
main(int argc, char **argv)
{
	if (argc < 9) {
		fprintf(stderr,
			"usage: xtest-100hz-drag x0 y0 x1 y1 step_ms steps stage_w stage_h [ppm_dir]\n");
		return 2;
	}

	int x0 = atoi(argv[1]);
	int y0 = atoi(argv[2]);
	int x1 = atoi(argv[3]);
	int y1 = atoi(argv[4]);
	int step_ms = atoi(argv[5]);
	int steps = atoi(argv[6]);
	int stage_w = atoi(argv[7]);
	int stage_h = atoi(argv[8]);
	const char *ppm_dir = argc >= 10 ? argv[9] : NULL;

	if (step_ms < 1 || steps < 4 || stage_w < 16 || stage_h < 16) {
		fprintf(stderr, "xtest-100hz-drag: invalid args\n");
		return 2;
	}

	XInitThreads();
	Display *dpy = XOpenDisplay(NULL);
	if (dpy == NULL) {
		fprintf(stderr, "xtest-100hz-drag: XOpenDisplay failed\n");
		return 2;
	}

	Window root = DefaultRootWindow(dpy);
	Window stage_win = find_stage_window(dpy, root, stage_w, stage_h, 0);
	if (stage_win == None) {
		fprintf(stderr, "xtest-100hz-drag: no mapped %dx%d window\n",
			stage_w, stage_h);
		XCloseDisplay(dpy);
		return 2;
	}

	int ox = 0;
	int oy = 0;
	Window child = None;
	XTranslateCoordinates(dpy, stage_win, root, 0, 0, &ox, &oy, &child);

	/* Warp to start, settle, press button 1. */
	XTestFakeMotionEvent(dpy, -1, ox + x0, oy + y0, CurrentTime);
	XFlush(dpy);
	sleep_ms(60);

	XTestFakeButtonEvent(dpy, 1, True, CurrentTime);
	XFlush(dpy);
	sleep_ms(60);

	struct capture_args ca;
	memset(&ca, 0, sizeof ca);
	ca.win = stage_win;
	ca.stage_w = stage_w;
	ca.stage_h = stage_h;
	ca.drag_ms = step_ms * steps;
	ca.drag_y = y0;
	ca.ppm_dir = ppm_dir;

	pthread_t cap_tid;
	if (pthread_create(&cap_tid, NULL, capture_thread_fn, &ca) != 0) {
		fprintf(stderr, "xtest-100hz-drag: pthread_create failed\n");
		XTestFakeButtonEvent(dpy, 1, False, CurrentTime);
		XFlush(dpy);
		XCloseDisplay(dpy);
		return 2;
	}

	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	int64_t start_ns = (int64_t) ts.tv_sec * 1000000000LL + ts.tv_nsec;
	int64_t step_ns = (int64_t) step_ms * 1000000LL;

	for (int s = 1; s <= steps; s++) {
		sleep_until_ns(start_ns + (int64_t) s * step_ns);
		int sx = x0 + ((x1 - x0) * s) / steps;
		int sy = y0 + ((y1 - y0) * s) / steps;
		XTestFakeMotionEvent(dpy, -1, ox + sx, oy + sy, CurrentTime);
		XFlush(dpy);
	}

	/* Ensure all mid-drag captures finished BEFORE button 1 is released. */
	pthread_join(cap_tid, NULL);

	clock_gettime(CLOCK_MONOTONIC, &ts);
	int64_t elapsed_ms = (((int64_t) ts.tv_sec * 1000000000LL + ts.tv_nsec)
		- start_ns) / 1000000LL;

	XTestFakeButtonEvent(dpy, 1, False, CurrentTime);
	XFlush(dpy);
	XCloseDisplay(dpy);

	int diffs[NUM_FRAMES - 1] = { 0, 0, 0 };
	int diff03 = 0;
	int changed_pairs = 0;
	if (ca.ok) {
		for (int i = 0; i < NUM_FRAMES - 1; i++) {
			diffs[i] = count_diff_pixels(ca.frames[i], ca.frames[i + 1],
				stage_w, stage_h, y0);
			if (diffs[i] >= MIN_DIFF_PIXELS)
				changed_pairs++;
		}
		diff03 = count_diff_pixels(ca.frames[0], ca.frames[NUM_FRAMES - 1],
			stage_w, stage_h, y0);
	}

	for (int i = 0; i < NUM_FRAMES; i++)
		free(ca.frames[i]);

	printf("xtest-100hz-drag: win=0x%lx origin=%d,%d fed=%d step_ms=%d elapsed_ms=%lld "
		"captured=%d diffs=%d,%d,%d total03=%d changed_pairs=%d/%d\n",
		(unsigned long) stage_win, ox, oy, steps, step_ms,
		(long long) elapsed_ms, ca.captured,
		diffs[0], diffs[1], diffs[2], diff03,
		changed_pairs, NUM_FRAMES - 1);
	fflush(stdout);

	if (!ca.ok || changed_pairs < 2 || diff03 < MIN_DIFF_PIXELS)
		return 1;
	return 0;
}
