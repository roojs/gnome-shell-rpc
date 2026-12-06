/**
 * Overview cube: client virtual pointer vs optional ydotool on same socket.
 *
 * Pass: `seat-drag-state-probe: ok client-ws-changed`
 * Fail: `seat-drag-state-probe: miss …`
 */
imports.gi.versions.Meta = '18';
imports.gi.versions.Shell = '18';
imports.gi.versions.Clutter = '18';

const { GLib, Clutter, Gio } = imports.gi;

import 'resource:///org/gnome/shell/ui/environment.js';
import {formatError} from 'resource:///org/gnome/shell/misc/errorUtils.js';
import {ExtensionState} from 'resource:///org/gnome/shell/misc/extensionUtils.js';

const TAG = 'seat-drag-state-probe';

function smokeLog(msg) {
	GLib.debug(TAG + ': ' + msg);
	console.log(TAG + ': ' + msg);
}

function delay(ms) {
	return new Promise(resolve => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
		resolve();
		return GLib.SOURCE_REMOVE;
	}));
}

function spawnSync(argv) {
	const launch = argv[0];
	const args = argv.slice(1);
	const proc = Gio.Subprocess.new(
		args,
		Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE,
		launch);
	const [, out, err] = proc.communicate_utf8(null, null);
	const status = proc.get_exit_status();
	return { status, out, err };
}

async function runClientDrag(wm, x0, y0, x1, y1) {
	const seat = Clutter.get_default_backend().get_default_seat();
	const virt = seat.create_virtual_device(Clutter.InputDeviceType.POINTER_DEVICE);
	const now = () => GLib.get_monotonic_time();
	virt.notify_absolute_motion(now(), x0, y0);
	await delay(30);
	virt.notify_button(now(), 1, Clutter.ButtonState.PRESSED);
	const step = x0 > x1 ? -40 : 40;
	for (let x = x0; step > 0 ? x <= x1 : x >= x1; x += step) {
		virt.notify_absolute_motion(now(), x, y0);
		await delay(30);
	}
	virt.notify_button(now(), 1, Clutter.ButtonState.RELEASED);
	await delay(600);
	return wm.get_active_workspace_index();
}

async function runYdotoolDrag(x0, y0, x1, y1) {
	const socket = GLib.getenv('YDOTOOL_SOCKET') || '/tmp/ydotool.sock';
	const wayland = GLib.getenv('WAYLAND_DISPLAY') || 'wayland-0';
	const runtime = GLib.getenv('XDG_RUNTIME_DIR') || `/run/user/${GLib.getuid()}`;
	const env = `YDOTOOL_SOCKET=${socket} WAYLAND_DISPLAY=${wayland} XDG_RUNTIME_DIR=${runtime}`;
	const step = x0 > x1 ? -40 : 40;
	let sh = `${env} ydotool mousemove -a ${x0} ${y0} && ${env} ydotool click 0xC0:1 0 && sleep 0.1`;
	for (let x = x0 + step; step > 0 ? x <= x1 : x >= x1; x += step) {
		sh += ` && ${env} ydotool mousemove -a ${x} ${y0} && sleep 0.06`;
	}
	sh += ` && ${env} ydotool click 0xC0:0 0`;
	const r = spawnSync(['bash', '-c', sh]);
	smokeLog('ydotool exit=' + r.status + ' err=' + (r.err || '').trim().slice(0, 120));
	if (r.status !== 0) {
		throw new Error('miss ydotool-exit=' + r.status);
	}
	await delay(800);
}

async function run(main) {
	const wm = main.wm.getWorkspaceManager();
	const extUuid = 'desktop-cube@schneegans.github.com';
	const manager = main.extensionManager;

	await manager._callExtensionEnable(extUuid);
	const state = manager.lookup(extUuid)?.state;
	if (state !== ExtensionState.ACTIVE) {
		throw new Error('miss extension state=' + state);
	}
	const extension = manager.lookup(extUuid);
	const swipe = extension.stateObj?._swipeTracker;
	const dgProto = extension.stateObj?._desktopDragGesture?.gesture?.constructor?.prototype;
	const stats = { began: 0, updated: 0, ended: 0 };
	if (dgProto != null) {
		const origHandle = dgProto._handleEvent;
		dgProto._handleEvent = function (event) {
			const tag = this._actor === main.panel ? 'panel' : 'ov';
			const res = origHandle.call(this, event);
			if (tag === 'ov') {
				const t = event.type();
				if (t === Clutter.EventType.BUTTON_PRESS)
					stats.began++;
				else if (t === Clutter.EventType.MOTION)
					stats.updated++;
				else if (t === Clutter.EventType.BUTTON_RELEASE)
					stats.ended++;
			}
			return res;
		};
	}

	if (main.overview.visible) {
		main.overview.hide();
		await delay(800);
	}
	main.overview.show();
	await delay(1200);
	smokeLog('overview vis=' + main.overview.visible
		+ ' leaving=' + main.overview._overview?.shouldToggleByCorner
		+ ' tracker=' + (swipe?.enabled ?? 'n/a'));

	const before = wm.get_active_workspace_index();
	smokeLog('before ws=' + before);

	const afterClient = await runClientDrag(wm, 800, 400, 240, 400);
	smokeLog('client ws before=' + before + ' after=' + afterClient
		+ ' ovSwipe began=' + stats.began + ' updated=' + stats.updated
		+ ' ended=' + stats.ended);
	if (afterClient === before) {
		throw new Error('miss client-ws-unchanged');
	}
	smokeLog('ok client-ws-changed');

	const tryYdotool = GLib.getenv('GSR_SEAT_PROBE_YDOTOOL') === '1';
	if (!tryYdotool) {
		return;
	}
	stats.began = stats.updated = stats.ended = 0;
	const b2 = wm.get_active_workspace_index();
	await runYdotoolDrag(800, 400, 240, 400);
	const a2 = wm.get_active_workspace_index();
	smokeLog('ydotool ws before=' + b2 + ' after=' + a2
		+ ' ovSwipe began=' + stats.began + ' updated=' + stats.updated);
	if (a2 === b2) {
		throw new Error('miss ydotool-ws-unchanged');
	}
	smokeLog('ok ydotool-ws-changed');
}

imports._promiseNative.setMainLoopHook(() => {
	GLib.idle_add(GLib.PRIORITY_DEFAULT, () => {
		import('resource:///org/gnome/shell/ui/main.js').then(main => {
			return main.start().then(() => run(main));
		}).then(() => {
			global.context.terminate();
		}).catch(e => {
			smokeLog('miss ' + formatError(e));
			global.context.terminate();
		});
		return GLib.SOURCE_REMOVE;
	});
	global.context.run_main_loop();
});