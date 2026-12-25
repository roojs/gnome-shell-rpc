/**
 * 100 Hz (10 ms step) real-rate drag + mid-drag X11 scanout verification.
 *
 * Drives pointer motion at a true 10 ms cadence from an independent OS process
 * (build/tests/live-session/xtest-100hz-drag) while a second thread captures
 * Mutter's X11 stage window via XGetImage BEFORE button 1 is released. Fails
 * if mid-drag scanout pixels stay frozen or stage before-update is starved.
 *
 * Pass: `desktop-cube-100hz-scanout/ui/init: ok`
 * Fail: `desktop-cube-100hz-scanout/ui/init: miss <reason>`
 */

imports.gi.versions.Meta = GLib_version();
function GLib_version() {
	try {
		imports.gi.versions.Meta = '18';
		const _m = imports.gi.Meta;
		return '18';
	} catch (e) {
		imports.gi.versions.Meta = '16';
		return '16';
	}
}
imports.gi.versions.Shell = imports.gi.versions.Meta;
imports.gi.versions.Clutter = imports.gi.versions.Meta;

const { GLib, Gio } = imports.gi;

import 'resource:///org/gnome/shell/ui/environment.js';
import {formatError} from 'resource:///org/gnome/shell/misc/errorUtils.js';
import {ExtensionState} from 'resource:///org/gnome/shell/misc/extensionUtils.js';

const SMOKE = 'desktop-cube-100hz-scanout/ui/init';
const UUID = 'desktop-cube@schneegans.github.com';

function smokeLog(message) {
	console.log(SMOKE + ': ' + message);
}

function delay(ms) {
	return new Promise(resolve => {
		GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
			resolve();
			return GLib.SOURCE_REMOVE;
		});
	});
}

function findHelper() {
	const embedDir = GLib.getenv('GI_RPC_GJS_EMBED_DIR') || '';
	const candidates = [
		GLib.build_filenamev([embedDir, '..', '..', 'build', 'tests', 'live-session', 'xtest-100hz-drag']),
		'/home/alan/gitlive/gnome-shell-rpc/build/tests/live-session/xtest-100hz-drag',
	];
	for (const p of candidates) {
		if (GLib.file_test(p, GLib.FileTest.IS_EXECUTABLE))
			return p;
	}
	throw new Error('miss xtest-100hz-drag-not-found');
}

function runXtestDrag(helper, x0, y0, x1, y1, stepMs, steps, stageW, stageH, ppmDir) {
	return new Promise((resolve, reject) => {
		const argv = [
			helper,
			String(x0), String(y0), String(x1), String(y1),
			String(stepMs), String(steps),
			String(stageW), String(stageH),
		];
		if (ppmDir != null)
			argv.push(ppmDir);
		const proc = Gio.Subprocess.new(
			argv,
			Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE);
		proc.communicate_utf8_async(null, null, (p, res) => {
			try {
				const [, stdout, stderr] = p.communicate_utf8_finish(res);
				resolve({
					ok: p.get_successful(),
					status: p.get_exit_status(),
					stdout: (stdout || '').trim(),
					stderr: (stderr || '').trim(),
				});
			} catch (e) {
				reject(e);
			}
		});
	});
}

async function runCase(label, helper, tracker, x0, y0, x1, y1, steps, stageW, stageH, ppmDir) {
	let began = 0;
	let updated = 0;
	let ended = 0;
	let active = false;
	let midFrames = 0;

	const buId = global.stage.connect('before-update', () => {
		if (active)
			midFrames++;
	});
	const bId = tracker.connect('begin', () => {
		began++;
		active = true;
	});
	const uId = tracker.connect('update', () => {
		updated++;
	});
	const eId = tracker.connect('end', () => {
		ended++;
		active = false;
	});

	const res = await runXtestDrag(helper, x0, y0, x1, y1, 10, steps, stageW, stageH, ppmDir);
	await delay(500);

	global.stage.disconnect(buId);
	tracker.disconnect(bId);
	tracker.disconnect(uId);
	tracker.disconnect(eId);

	smokeLog(label
		+ ' began=' + began + ' updated=' + updated + ' ended=' + ended
		+ ' midFrames=' + midFrames
		+ ' exit=' + res.status
		+ ' ' + res.stdout
		+ (res.stderr ? (' stderr=' + res.stderr) : ''));

	if (began < 1 || updated < 3)
		throw new Error('miss ' + label + '-swipe began=' + began + ' updated=' + updated);
	if (midFrames < 3)
		throw new Error('miss ' + label + '-starved midFrames=' + midFrames);
	if (!res.ok)
		throw new Error('miss ' + label + '-scanout-frozen ' + res.stdout);
}

async function run(main) {
	const helper = findHelper();
	const manager = main.extensionManager;
	if (manager._initializationPromise)
		await manager._initializationPromise;

	for (let i = 0; i < 20; i++) {
		const hasDing = global.get_window_actors().some(
			a => a.meta_window?.title?.includes('Desktop Icons'));
		if (hasDing)
			break;
		await delay(250);
	}
	await delay(400);

	const deadline = GLib.get_monotonic_time() + 8 * GLib.USEC_PER_SEC;
	let extension = manager.lookup(UUID);
	while ((extension == null || extension.state == null)
			&& GLib.get_monotonic_time() < deadline) {
		await delay(200);
		extension = manager.lookup(UUID);
	}
	if (extension == null || extension.state == null)
		throw new Error('miss extension-not-loaded');
	global.settings.set_boolean('disable-user-extensions', false);
	if (extension.state !== ExtensionState.ACTIVE)
		await manager._callExtensionEnable(UUID);

	const wm = global.workspace_manager;
	while (wm.n_workspaces < 4)
		wm.append_new_workspace(false, global.get_current_time());

	const stageW = Math.round(global.stage.width);
	const stageH = Math.round(global.stage.height);
	const shotBase = GLib.build_filenamev([GLib.get_home_dir(), '.cache', 'gnome-shell-rpc', 'cube-100hz']);
	const deskDir = GLib.build_filenamev([shotBase, 'desktop']);
	const ovDir = GLib.build_filenamev([shotBase, 'overview']);
	GLib.mkdir_with_parents(deskDir, 0o755);
	GLib.mkdir_with_parents(ovDir, 0o755);

	// 1. Overview 100 Hz drag: Overview is already open after main.start().
	wm.get_workspace_by_index(0).activate(global.get_current_time());
	await new Promise(resolve => {
		if (main.overview.visible && !main.overview.animationInProgress) {
			resolve();
			return;
		}
		const sid = main.overview.connect('shown', () => {
			main.overview.disconnect(sid);
			resolve();
		});
		main.overview.show();
	});
	await delay(300);
	const ovTracker = main.overview._overview._controls._workspacesDisplay._swipeTracker;
	await runCase('overview-100hz', helper, ovTracker,
		Math.round(stageW * 0.62), Math.round(stageH * 0.55),
		Math.round(stageW * 0.38), Math.round(stageH * 0.55),
		100, stageW, stageH, ovDir);

	// 2. Desktop 100 Hz drag: wait for 'hidden' and disable DING.
	await new Promise(resolve => {
		if (!main.overview.visible && !main.overview.animationInProgress) {
			resolve();
			return;
		}
		const hid = main.overview.connect('hidden', () => {
			main.overview.disconnect(hid);
			resolve();
		});
		main.overview.hide();
	});
	await manager._callExtensionDisable('ding@rastersoft.com');
	await delay(500);

	const deskTracker = main.wm._workspaceAnimation._swipeTracker;
	await runCase('desktop-100hz', helper, deskTracker,
		Math.round(stageW * 0.80), Math.round(stageH * 0.50),
		Math.round(stageW * 0.20), Math.round(stageH * 0.50),
		120, stageW, stageH, deskDir);

	smokeLog('ok');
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
