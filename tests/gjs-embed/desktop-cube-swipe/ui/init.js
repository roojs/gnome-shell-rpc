/**
 * Enable desktop-cube and drag horizontally in the overview, on the
 * desktop background, and on the top panel to check that the cube
 * swipe rotates workspaces without crashing.
 *
 * Pass: `desktop-cube-swipe/ui/init: ok`
 * Fail: `desktop-cube-swipe/ui/init: miss <reason>`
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

const { GLib, Clutter } = imports.gi;

import 'resource:///org/gnome/shell/ui/environment.js';
import {formatError} from 'resource:///org/gnome/shell/misc/errorUtils.js';
import {ExtensionState} from 'resource:///org/gnome/shell/misc/extensionUtils.js';

const SMOKE = 'desktop-cube-swipe/ui/init';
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

function actorChain(actor) {
	const parts = [];
	let cur = actor;
	while (cur != null) {
		const nm = cur.name ? ('#' + cur.name) : '';
		parts.push(cur.constructor.name + nm + (cur.reactive ? '[R]' : ''));
		cur = cur.get_parent();
	}
	return parts.join(' -> ');
}

async function dragRange(virt, startX, endX, y, steps = 14) {
	const now = () => GLib.get_monotonic_time();
	const dx = (endX - startX) / steps;
	virt.notify_absolute_motion(now(), startX, y);
	await delay(50);
	virt.notify_button(now(), 1, Clutter.ButtonState.PRESSED);
	await delay(50);
	for (let step = 1; step <= steps; step++) {
		virt.notify_absolute_motion(now(), Math.round(startX + dx * step), y);
		await delay(30);
	}
	virt.notify_button(now(), 1, Clutter.ButtonState.RELEASED);
	await delay(600);
}

async function run(main) {
	const startupDisplay = main.overview._overview._controls._workspacesDisplay;
	smokeLog('startup leaving=' + startupDisplay._leavingOverview
		+ ' displayMapped=' + startupDisplay.mapped
		+ ' controlsMapped=' + main.overview._overview._controls.mapped
		+ ' groupMapped=' + main.layoutManager.overviewGroup.mapped
		+ ' overviewVisible=' + main.overview.visible);
	const manager = main.extensionManager;
	if (manager._initializationPromise)
		await manager._initializationPromise;
	// Wait for DING startup so it doesn't activate mid-overview and hide it.
	for (let i = 0; i < 20; i++) {
		const hasDing = global.get_window_actors().some(
			a => a.meta_window?.title?.includes('Desktop Icons'));
		if (hasDing)
			break;
		await delay(250);
	}
	await delay(500);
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
	extension = manager.lookup(UUID);
	const state = extension == null ? 'missing' : extension.state;
	const errs = JSON.stringify(extension?.errors ?? []);
	smokeLog('extension-state=' + state + ' hasStateObj=' + (extension?.stateObj != null)
		+ ' errs=' + errs);
	if (extension == null || extension.stateObj == null)
		throw new Error('miss enable-state=' + state + ' errs=' + errs);

	const wm = global.workspace_manager;
	while (wm.n_workspaces < 4)
		wm.append_new_workspace(false, global.get_current_time());

	const St = imports.gi.St;
	const probeParent = new St.Widget({name: 'probe-parent'});
	const probeChild = new St.Widget({name: 'probe-child'});
	main.layoutManager.uiGroup.add_child(probeParent);
	probeParent.add_child(probeChild);
	const probeGot = probeChild.get_parent();
	smokeLog('probe parentNull=' + (probeGot == null)
		+ ' same=' + (probeGot === probeParent)
		+ ' name=' + (probeGot?.name ?? 'none'));
	probeParent.destroy();

	const seat = Clutter.get_default_backend().get_default_seat();
	const virt = seat.create_virtual_device(
		Clutter.InputDeviceType.POINTER_DEVICE);

	const dg = extension.stateObj._desktopDragGesture?.gesture;
	if (dg != null) {
		const origHandle = dg.constructor.prototype._handleEvent;
		dg.constructor.prototype._handleEvent = function(event) {
			const tag = this._actor === main.panel
				? 'panel'
				: (this._actor === main.layoutManager._backgroundGroup ? 'bg' : 'ov');
			const pre = this._state;
			const res = origHandle.call(this, event);
			smokeLog('ev ' + tag + ' type=' + event.type()
				+ ' state=' + event.get_state()
				+ ' coords=' + event.get_coords()
				+ ' ' + pre + '->' + this._state
				+ ' grab=' + (this._lastGrab != null));
			return res;
		};
	}

	const persp = global.stage.perspective;
	smokeLog('stage perspective fovy=' + persp.fovy
		+ ' aspect=' + persp.aspect
		+ ' near=' + persp.z_near
		+ ' far=' + persp.z_far);

	// Calibrate XTest root-vs-stage origin offset (non-zero in nested X11).
	const now = () => GLib.get_monotonic_time();
	virt.notify_absolute_motion(now(), 400, 300);
	await delay(80);
	const [calX, calY] = global.get_pointer();
	const ox = 400 - calX;
	const oy = 300 - calY;
	const stageW = Math.round(global.stage.width);
	const stageH = Math.round(global.stage.height);
	smokeLog('stage=' + stageW + 'x' + stageH + ' origin=' + ox + ',' + oy);

	// Ensure we are on desktop (NORMAL), not startup overview.
	if (main.overview.visible) {
		main.overview.hide();
		await delay(800);
	}
	smokeLog('pre-panel vis=' + main.overview.visible + ' mode=' + main.actionMode);

	const deskTracker = main.wm._workspaceAnimation._swipeTracker;
	let panelBegan = 0;
	let panelUpdated = 0;
	let panelEnded = 0;
	let panelSampled = '';
	const pbId = deskTracker.connect('begin', () => { panelBegan++; });
	const puId = deskTracker.connect('update', () => {
		panelUpdated++;
		if (panelUpdated === 5) {
			const mon = main.wm._workspaceAnimation._switchData?.monitors?.[0];
			const groups = mon?._workspaceGroups ?? [];
			panelSampled = 'n=' + groups.length + ' ' + groups.map((g, i) =>
				i + ':ry=' + g.rotation_angle_y.toFixed(1)
				+ ',pz=' + g.pivot_point_z.toFixed(1)
				+ ',tz=' + g.translation_z.toFixed(1)).join(' ');
		}
	});
	const peId = deskTracker.connect('end', () => { panelEnded++; });
	let panelStartX = Math.round(stageW * 0.65);
	for (let x = stageW - 20; x >= 20; x -= 20) {
		if (global.stage.get_actor_at_pos(Clutter.PickMode.REACTIVE, x, 10) === main.panel) {
			panelStartX = x;
			break;
		}
	}
	const panelEndX = Math.max(20, panelStartX - Math.round(stageW * 0.5));
	smokeLog('panel-target startX=' + panelStartX + ' endX=' + panelEndX
		+ ' pick=' + actorChain(global.stage.get_actor_at_pos(Clutter.PickMode.REACTIVE, panelStartX, 10)));
	await dragRange(virt, ox + panelStartX, ox + panelEndX, oy + 10);
	deskTracker.disconnect(pbId);
	deskTracker.disconnect(puId);
	deskTracker.disconnect(peId);
	const activities = main.panel.statusArea?.activities;
	smokeLog('panel began=' + panelBegan + ' updated=' + panelUpdated
		+ ' ended=' + panelEnded + ' ws=' + wm.get_active_workspace_index()
		+ ' cgEnabled=' + main.panel._clickGesture?.enabled
		+ ' cgGetEnabled=' + main.panel._clickGesture?.get_enabled()
		+ ' activitiesGetEnabled=' + activities?._clickGesture?.get_enabled()
		+ ' cube=[' + panelSampled + ']');

	// 1b. Keyboard workspace switch (Ctrl+Alt+Left/Right) in NORMAL mode.
	const wsBeforeKey = wm.get_active_workspace_index();
	let keySampled = '';
	const keySym = wsBeforeKey > 0 ? Clutter.KEY_Left : Clutter.KEY_Right;
	global.fire_key(keySym,
		Clutter.ModifierType.CONTROL_MASK | Clutter.ModifierType.MOD1_MASK);
	await delay(120);
	const keyMon = main.wm._workspaceAnimation._switchData?.monitors?.[0];
	if (keyMon) {
		const groups = keyMon._workspaceGroups ?? [];
		keySampled = 'n=' + groups.length + ' ' + groups.map((g, i) =>
			i + ':ry=' + g.rotation_angle_y.toFixed(1)
			+ ',pz=' + g.pivot_point_z.toFixed(1)
			+ ',tz=' + g.translation_z.toFixed(1)).join(' ');
	}
	await delay(700);
	const wsAfterKey = wm.get_active_workspace_index();
	smokeLog('key-switch before=' + wsBeforeKey + ' after=' + wsAfterKey
		+ ' cube=[' + keySampled + ']');

	virt.notify_absolute_motion(now(), ox + 40, oy + 10);
	await delay(50);
	virt.notify_button(now(), 1, Clutter.ButtonState.PRESSED);
	await delay(50);
	virt.notify_button(now(), 1, Clutter.ButtonState.RELEASED);
	await delay(400);
	smokeLog('activities-click vis=' + main.overview.visible);

	// 2. Overview drag.
	const ovDisplay = main.overview._overview._controls._workspacesDisplay;
	smokeLog('ov-before-show leaving=' + ovDisplay._leavingOverview + ' mapped=' + ovDisplay.mapped);
	main.overview.show();
	await delay(1000);
	const ws0 = ovDisplay._workspacesViews?.[0]?._workspaces?.[0];
	const wsParent = ws0?.get_parent() ?? null;
	const ovFaces = (ovDisplay._workspacesViews?.[0]?._workspaces ?? []).map((w, i) =>
		i + ':ry=' + w.rotation_angle_y.toFixed(1)
		+ ',pz=' + w.pivot_point_z.toFixed(1)
		+ ',tz=' + w.translation_z.toFixed(1)).join(' ');
	smokeLog('ws parentNull=' + (wsParent == null)
		+ ' name=' + (wsParent?.name ?? 'none')
		+ ' n=' + (ovDisplay._workspacesViews?.[0]?._workspaces?.length ?? 0)
		+ ' faces=[' + ovFaces + ']');
	const ovTracker = ovDisplay._swipeTracker;
	smokeLog('ov-state vis=' + main.overview.visible
		+ ' mode=' + main.actionMode
		+ ' ctrl=' + main.overview._overview.controls._stateAdjustment.value
		+ ' leaving=' + ovDisplay._leavingOverview
		+ ' trackerEnabled=' + ovTracker.enabled);
	let ovBegan = 0;
	let ovUpdated = 0;
	let ovEnded = 0;
	ovTracker.connect('begin', () => { ovBegan++; });
	ovTracker.connect('update', () => { ovUpdated++; });
	ovTracker.connect('end', () => { ovEnded++; });
	await dragRange(virt, ox + Math.round(stageW * 0.70), ox + Math.round(stageW * 0.20), oy + Math.round(stageH * 0.55));
	smokeLog('overview began=' + ovBegan + ' updated=' + ovUpdated
		+ ' ended=' + ovEnded + ' ws=' + wm.get_active_workspace_index());

	main.overview.hide();
	await delay(800);

	// 3a. Desktop with DING enabled: record what actor is picked at (240, 400).
	const pickedWithDing = global.stage.get_actor_at_pos(
		Clutter.PickMode.REACTIVE, 240, 400);
	const wgKids = global.window_group.get_children().map(c =>
		c.constructor.name + (c.meta_window ? '(' + c.meta_window.title + ')' : '')
		+ '[' + Math.round(c.width) + 'x' + Math.round(c.height)
		+ (c.visible ? 'V' : '') + (c.reactive ? 'R' : '') + ']');
	smokeLog('desktop-ding-pick chain=' + actorChain(pickedWithDing));
	smokeLog('desktop-ding-wg kids=' + wgKids.join(' | '));

	// 3b. Desktop background with DING disabled.
	await manager._callExtensionDisable('ding@rastersoft.com');
	await delay(600);
	const pickedNoDing = global.stage.get_actor_at_pos(
		Clutter.PickMode.REACTIVE, 240, 400);
	smokeLog('desktop-noding-pick chain=' + actorChain(pickedNoDing));
	let deskBegan = 0;
	let deskUpdated = 0;
	let deskEnded = 0;
	const dbId = deskTracker.connect('begin', () => { deskBegan++; });
	const duId = deskTracker.connect('update', () => { deskUpdated++; });
	const deId = deskTracker.connect('end', () => { deskEnded++; });
	await dragRange(virt, ox + Math.round(stageW * 0.2), ox + Math.round(stageW * 0.85), oy + Math.round(stageH * 0.5));
	deskTracker.disconnect(dbId);
	deskTracker.disconnect(duId);
	deskTracker.disconnect(deId);
	smokeLog('desktop began=' + deskBegan + ' updated=' + deskUpdated
		+ ' ended=' + deskEnded + ' ws=' + wm.get_active_workspace_index());

	if (ovBegan < 1 || ovUpdated < 1)
		throw new Error('miss overview-swipe');
	if (deskBegan < 1 || deskUpdated < 1)
		throw new Error('miss desktop-swipe');
	if (panelBegan < 1 || panelUpdated < 1)
		throw new Error('miss panel-swipe');
	if (wsAfterKey === wsBeforeKey)
		throw new Error('miss key-switch');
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
