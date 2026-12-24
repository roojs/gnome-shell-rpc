# Live GSR: workspace / Desktop Cube transform updates flood the RPC socket

**Status:** ✔️ archived 2026-12-24 — superseded by [`docs/bugs/2026-12-24-desktop-cube-motion-and-caching.md`](../2026-12-24-desktop-cube-motion-and-caching.md). Analysis showed the `Batch.vala` runtime transform-deferral path saved nearly zero RPCs (interleaved getters and non-batched calls flush every actor immediately) and missed the primary cause of mid-drag freeze (`Clutter.vala` `do ... while (flush_again)` event-drain starvation under 60–125 Hz motion). Cleanup of the `Batch.vala` / synthetic-state code is Phase 1 of [`2026-12-24-desktop-cube-motion-and-caching.md`](../2026-12-24-desktop-cube-motion-and-caching.md).

## Historical status (2026-12-13)

**2026-12-13 VM live prove (`192.168.122.115`, installed `/usr`, `wayland-0`, cube extension enabled):** `live-panel-cube-stop-a --panel-only` → workspace unchanged; `ydotool` panel drag → `ws 0→0` (ydotool reports all motion at `y=110` regardless of requested Y — cannot drive overview/panel from SSH). Compositor `pointer_hdrag` overview path → `ok before=3 after=2` but **virsh console frames stay flat desktop** — no overview/cube visible mid-drag (matches “changes workspace but cube does not track”).

**Proved on VM journal (`org.gnome.ShellRpc@wayland`):** ~9k `uncaught error … -32602` from `Clutter_generated.vala` during swipe while runtime defer flushed transforms via `Gsr-Clutter-Actor.add_properties`. Headless cube log with batch on had **1044** `-32602` at `set_scale` / batch flush.

**Fix tried in tree (superseded — scheduled for removal in [`2026-12-24-desktop-cube-motion-and-caching.md`](../2026-12-24-desktop-cube-motion-and-caching.md) Phase 1):** `Batch.flush_prop` applies deferred transforms with per-key `Clutter-Actor.set_property` / `set_rotation_angle` / `set_translation` RPCs, not bulk `add_properties`.

This bug was the **performance / RPC-volume** side alongside [`2026-11-14-desktop-cube-swipe-drag.md`](2026-11-14-desktop-cube-swipe-drag.md). Both are now superseded by [`docs/bugs/2026-12-24-desktop-cube-motion-and-caching.md`](../2026-12-24-desktop-cube-motion-and-caching.md).

## Guiding constraints (Alan, 2026-12-12)

Fixes stay at the **RPC boundary** — client stub / override / batch layer, server method handlers, and flush timing on the wire. **Do not** change gnome-shell JavaScript, Desktop Cube extension code, `GI_RPC_JS_OVERRIDE_DIR` overrides, or workspace-animation JS to “open a batch” or throttle updates. Stock shell + stock extensions must keep calling the same Clutter APIs; GSR coalesces or batches those calls transparently.

**First approach (tried and retired):** extend the existing **property batch** path (`batch.whitelist`, `Gsr.Client.Clutter.Batch`, `Gsr-Clutter-Actor.add_properties`, generated-method deny + hand relays in `Actor.override.vala`).

## What the user sees

- Click-and-drag (touchpad as mouse) on desktop, panel, or overview: workspace may change, but the **3D cube does not track** the drag smoothly.
- First drag sometimes shows rotation; later drags may look **stuck or flat** until release (when unrelated bugs broke `MonitorGroup` insertion, that was separate — see sibling bug).
- Headless / nested smokes can report `desktop-cube-swipe/ui/init: ok` with sampled `rotation_angle_y` on the **client** tree; that does **not** prove live-session usability.

## Diagnosis

### Why Desktop Cube is RPC-heavy

`desktop-cube@schneegans.github.com` hooks `WorkspaceAnimationController._prepareWorkspaceSwitch` and, on each `MonitorGroup` `progress` change and each gesture swipe update, runs `updateMonitorGroup`. For **each** workspace face it sets multiple transform-related properties, for example:

- `group._container`: `translation_x`, `pivot_point_z`, `rotation_angle_x`, …
- Each child in `group._workspaceGroups`: `rotation_angle_y`, `translation_z`, `translation_x`, `pivot_point_z`, opacity on `_background`, optional `translation_z` on window clones, depth sort, …

On **stock** gnome-shell, those are in-process `Clutter` property writes on the compositor’s actor tree.

On **GSR**, the shell runs in `gsr-client`. GJS calls generated `Clutter.Actor` stubs. Methods such as `set_rotation_angle`, `set_translation`, and GObject setters for `rotation-angle-*` / `translation-*` use **`Gsr.Client.Rpc.call_value`** — typically **one synchronous RPC per call** — to update the matching actor on `gsr-server`.

Example (client generated stub):

```1693:1704:build/src/client/libmutter-clutter-rpc-16/Clutter_generated.vala
		public void set_rotation_angle(RotateAxis axis, double angle)
		{
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_rotation_angle", this, OLLMrpc.args("id", (int) axis, angle));
		}
		public void set_translation(float translate_x, float translate_y, float translate_z)
		{
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_translation", this, OLLMrpc.args("fff", (double) translate_x, (double) translate_y, (double) translate_z));
		}
```

One horizontal drag step can therefore trigger **tens of RPC round-trips** (4 workspaces × several properties × container + clones). Pointer events arrive at frame rate; cube `update` handlers run at swipe rate. The socket and compositor cannot keep up, so animation **stalls** and input feels disconnected.

### What we already have (partial coalescing)

The tree already batches **some** actor properties during layout, not transforms:

| Mechanism | Location | Behaviour |
|-----------|----------|-----------|
| `prop_batch` / `Gsr.Client.Clutter.Batch` | `src/client/libmutter-clutter-rpc-16/Batch.vala`, `Actor.override.vala` | While `prop_batch_open`, whitelisted setters queue values; flush via `Gsr-Clutter-Actor.add_properties` (one RPC per actor per flush). |
| `batch.whitelist` | `src/client/libmutter-clutter-rpc-16/batch.whitelist` | Today: `set_x_expand`, `set_y_expand`, `set_x_align`, `set_y_align`, `set_reactive`, `set_opacity` — **not** rotation or translation. |
| `queue_relayout` coalesce | `Actor.override.vala` | At most one `Clutter-Actor.queue_relayout` RPC until allocate (dash scale flood). |

`translation_x` / `translation_y` / `translation_z` **properties** on the client route to `set_translation`, which is **not** on the whitelist, so each axis write can still RPC immediately.

Transforms used by Desktop Cube (`set_rotation_angle`, `set_translation`, `set_pivot_point`, GObject `rotation-angle-y`, etc.) are **outside** this batch path today.

### Server paint loop

`src/server/rpc/Server.vala` can `schedule_update` on `before-update` notifications from the shell connection. That is frame-related but does **not** reduce the number of RPC **requests** issued from GJS during a single frame.

### Phase 1 attempt: runtime defer + `before-update` flush (failed, reverted)

Tried (2026-12-12): when `prop_batch_open` was false, still queue `rotation-angle-*`, `translation-*`, `pivot-point-*`, `scale-*`, and **`opacity`** in `prop_batch` and flush all deferred actors on client `before-update` (`gsr_client_clutter_batch_flush_all_deferred` from `namespace.vala`).

**Why it broke the session:** deferred setters returned an empty `OLLMrpc.Response` without sending RPC. During `init.js`, thousands of writes never reached `gsr-server` until flush; server actors kept wrong opacity/geometry → blank UI. `gsr-client` stayed in the main loop (journal eventually `GNOME Shell started` only after revert).

**Retry (same day):** enable runtime batch only after `Application` / `SmokeApplication` finish shell boot; exclude `opacity` from `defer_runtime_property`; restore `before-update` flush. Gate exercises post-`get_name` runtime sets with the flag on.

**If login regresses again:** turn the flag off or narrow defer further — do not remove the startup gate.

## Reproduction

1. VM (or machine) with installed `/usr/bin/gsr-server` + `gsr-client`, session `gsr` from GDM, `desktop-cube@schneegans.github.com` enabled.
2. Log in as the normal user (no autologin required).
3. Open at least one window (e.g. Files). On desktop or overview, **click-and-hold** and drag horizontally to switch workspace with the cube effect.
4. Observe lag / no visible mid-drag rotation vs pointer.

Engineering-only (does **not** prove user-bar fix): `tests/gjs-embed/desktop-cube-swipe/ui/init.js` on headless `gsr-server` shows client-side `ry=` samples while dragging; compare to live session feel above.

**Do not** use frequent `live-panel-cube-stop-a --ws-only` on the same session without the `Connection.ready` reparent fix installed (`src/server/rpc/Server.vala`); that used to break desktop animation independently.

## Plan (superseded by [`2026-12-24-desktop-cube-motion-and-caching.md`](../2026-12-24-desktop-cube-motion-and-caching.md))

Superseded by [`docs/bugs/2026-12-24-desktop-cube-motion-and-caching.md`](../2026-12-24-desktop-cube-motion-and-caching.md).

## Related

- [`docs/bugs/2026-12-24-desktop-cube-motion-and-caching.md`](../2026-12-24-desktop-cube-motion-and-caching.md) — replacement strategy (cleanup, measure, motion coalescing, getter caching).
- [`docs/bugs/done/2026-11-14-desktop-cube-swipe-drag.md`](2026-11-14-desktop-cube-swipe-drag.md) — input paths, `DragGesture`, harness, Stop A checklist.
- [`docs/bugs/done/2026-11-07-desktop-cube-lockup.md`](2026-11-07-desktop-cube-lockup.md) — cube enable / perspective lockup (different failure).

## LLM efforts

- 2026-12-11. Bug file created from Alan’s live login feedback and code audit (`Clutter_generated.vala` per-transform RPC, existing `batch.whitelist` / `Batch.vala`). Split from cube-swipe bug proposal section. No `src/` change in this step.
- 2026-12-12. Alan: plan must target RPC client/server batching and debounce — **not** shell JS or Desktop Cube hacks; **first** work is extending `batch.whitelist` / `Batch.vala` / flush for transforms. Guiding constraints + phased plan added above.
- 2026-12-12. Phase 1 implemented in `src/`: extended `batch.whitelist` (rotation / pivot-z); `Batch.vala` defers `rotation-angle-*`, `translation-*`, `pivot-point-*`, `scale-*`, `opacity` after construct and flushes on `before-update` via `gsr_client_clutter_batch_flush_all_deferred`; hand relays for `set_rotation_angle` / `set_translation` and batched `set_scale` in `Actor.override.vala`. `tests/call-sync-repro/transform-property-batch-gate.vala` added (30 `rotation_angle_y` → 1 `add_properties`); meson gate links client clutter + needs `--pkg=gsr-rpc-shared`. VM `gsr-client` built earlier 2026-12-12; full-tree rsync later broke `gnome-shell` vendor (48 vs 50) — repair vendor before `meson install` + Alan feel test.
- 2026-12-12. **Runtime transform defer reverted** — blank/frozen GDM session after install; diagnosis and revert recorded under **Phase 1 attempt** above. VM `gdb` on `gsr-client` during hang; after revert + `meson install`, journal `GNOME Shell started` / `Registering display with GDM` again.
- 2026-12-12 (VM `192.168.122.115`). Vendor repaired (`rm -rf vendor/gnome-shell && ./scripts/gnome-shell-fetch.sh --ref=50.1 --refresh`). Gate: link stubs + `GI_TYPELIB_PATH` on test; `[CCode (cname = …)]` on batch flush externs in `namespace.vala`; `get_counts` wire sig `""`. **`meson test transform-property-batch-deferred` PASS** (construct path, pre-revert).
- 2026-12-12. **Retry after revert:** extended gate (4 phases); VM gate **PASS**; VM headless `desktop-cube-swipe/ui/init: ok` (exit 124 = timeout after ok). `sudo meson install` on VM. Did **not** ask Alan for Stop A until gate extended — prior ask was premature.
- 2026-12-12. Alan: **zero movement** on pan. VM journal: `-32602` flood at swipe; headless `cube-err.log` 1044× `-32602` with runtime batch + `add_properties` flush. **Fix:** `Batch.flush_prop` → `Clutter-Actor.set_property` per deferred key; gate PASS; headless `cube-err2.log` 0× `-32602`; `sudo ninja -C build install` + ShellRpc restart.
- 2026-12-12. Alan: **session won’t boot** after that fix. VM journal: `unsupported bin value type 'GVariant'` on construct `set_property` id=162 (`Application.vala` / `init.js`). **Cause:** all `flush_prop` used set_property loop; construct batches need `add_properties`. **Fix:** set_property loop only when batch is runtime-transform-only and flag on; construct仍 `add_properties`. Headless `/tmp/gsr-boot.log`: `GNOME Shell started`, 0× GVariant; VM install + restart → `GNOME Shell started` in journal.
- 2026-12-15. Agent continued (not a valid stop): restarted ShellRpc; **virsh** frame `/tmp/gsr-desk-cube/f05` shows **3D cube mid desktop wallpaper drag** (compositor `pointer_hdrag`, `ws 1→2`). Harness `--desktop-only` added; VM rebuild initially failed on **stale gsr using monolithic `OLLMrpc.Client`** vs split libocrpc (`SocketSession`) — migrated sources + `check-libocrpc-dev.sh`. **Seat path** (ydotool / touchpad) still not automatable on VM (`y=110`). **Not Stop A.**
- 2026-12-13. Alan: stop chat progress without **live pan** proof. Added top banner; reran VM console prove (ydotool panel fail; hdrag overview `3→2` with flat scanout throughout — captures under host `/tmp/gsr-live-pan{,2,3,4}/`). **Not** claiming fix or asking Alan to retest until console shows mid-drag cube.
- 2026-12-12 (later). **Root cause:** `Batch.enabled` never flipped — `init.js` blocks in `run_main_loop`, so code after `eval_module_file(init.js)` never ran; defer stayed off → wrong per-axis `set_scale`/`set_translation` RPC (`-32602`). **Fix:** `Batch.on_shell_notify_ready()` from `Context.notify_ready` override; `restart.js` via `notify_ready_boot_fn`; full `fff`/`dd` when flag off. VM `/usr` headless cube: **0× `-32602`** in panel-drag window (was ~620). Live restart: shell started, **1×** `-32602` at boot (Meta_generated), not swipe flood.
- 2026-12-16. **OLLMrpc `SocketSession` migration** + rename `Batch.enabled`. Local `ninja -C build` OK. VM `192.168.122.115`: rsync had stripped `vendor/gnome-shell/.git` → `rm -rf vendor/gnome-shell && ./scripts/gnome-shell-fetch.sh --ref=50.1`; full build; `sudo ninja -C build install`; ShellRpc restart. `meson test transform-property-batch-deferred` PASS. `live-panel-cube-stop-a --desktop-only` **ok** (`desktop` + `desktop-reverse`, ws changes). Post-run journal (2 min): **1×** `-32602` in `Meta_window_generated.vala` (not panel-drag flood). **Not Stop A** — no graphical pan proof.
- 2026-12-16 (later). `Batch.flush_runtime_transform_batch` coalesces `pivot-point-x/y` → `set_pivot_point`. Brief `GSR_POINTER_HDRAG_PACE_US` + `usleep` in `pointer_hdrag` **reverted** — blocks gsr-server/compositor for the whole RPC. Desktop hdrag: **0×** `-32602`; console still flat mid-burst. **Not Stop A**.
- 2026-12-17. Harness rework: [`tests/live-session/README.md`](../../../tests/live-session/README.md), `live-seat-cube-bar.sh`, tiered stdout (`seat-ok` vs `engineering-ok`), default CLI is preflight-only (no silent hdrag `ok`). Manual retest only after seat bar + nested `desktop-cube-swipe` pass — not after compositor hdrag alone.
- 2026-12-18. `GSR_POINTER_HDRAG_PACE_US` / `Posix.usleep` in `pointer_hdrag` removed (blocked compositor RPC thread). Live seat: `live-seat-cube-bar-host.sh` PASS on `192.168.122.115` via virsh tablet; guest `ydotool` seat bar fails stuck-Y preflight. Nested smoke default timeout 180s; still `miss panel-swipe` (input-state on panel path — cube bug). **Not Stop A.**
- 2026-12-24. User: close and archive as superseded by [`docs/bugs/2026-12-24-desktop-cube-motion-and-caching.md`](../2026-12-24-desktop-cube-motion-and-caching.md); removal of the ineffective `Batch.vala` runtime-deferral code is Phase 1 of that plan.
