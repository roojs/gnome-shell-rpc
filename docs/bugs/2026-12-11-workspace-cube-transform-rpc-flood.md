# Live GSR: workspace / Desktop Cube transform updates flood the RPC socket

## Status (2026-12-11)

**OPEN.** On a normal graphical `gsr` login with `desktop-cube@schneegans.github.com`, drag-to-spin is **not usable**: the cube lags far behind the pointer, often feels like it only “works” once, and does not feel like in-process GNOME Shell. Alan (2026-12-11): “a tad better” after unrelated fixes, but **still totally unusable**.

This bug is the **performance / RPC-volume** side. Gesture wiring, seat vs compositor input, and `window_group` reparent on harness disconnect are tracked in [`2026-11-14-desktop-cube-swipe-drag.md`](2026-11-14-desktop-cube-swipe-drag.md). That file’s Stop A (Alan confirms smooth cube on his pan) **depends on this bug being solved** for live `gsr`, not only on extension `DragGesture` behaviour.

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

## Reproduction

1. VM (or machine) with installed `/usr/bin/gsr-server` + `gsr-client`, session `gsr` from GDM, `desktop-cube@schneegans.github.com` enabled.
2. Log in as the normal user (no autologin required).
3. Open at least one window (e.g. Files). On desktop or overview, **click-and-hold** and drag horizontally to switch workspace with the cube effect.
4. Observe lag / no visible mid-drag rotation vs pointer.

Engineering-only (does **not** prove user-bar fix): `tests/gjs-embed/desktop-cube-swipe/ui/init.js` on headless `gsr-server` shows client-side `ry=` samples while dragging; compare to live session feel above.

**Do not** use frequent `live-panel-cube-stop-a --ws-only` on the same session without the `Connection.ready` reparent fix installed (`src/server/rpc/Server.vala`); that used to break desktop animation independently.

## Direction for fixes (debounce / filter / batch)

Work should follow [`docs/debugging.md`](../debugging.md): prove RPC volume on a gate or instrumented smoke, prove a batching/debounce approach off `src/`, then propose or apply.

Plausible approaches (not mutually exclusive):

1. **Extend property batching** — Add `set_rotation_angle`, `set_translation`, `set_pivot_point` / z (and matching GObject property names) to the batch whitelist or hand-deny generated bodies so `updateMonitorGroup` queues changes and flushes **once per actor per frame** (e.g. on `allocate` / `flush_prop` / end of `before-update` pass). Must preserve last-write-wins per property and still paint on the server.
2. **Per-frame transform coalescer** — Client-side: if multiple RPC transform methods target the same `rpc_lid` before the next `before-update`, merge into one `Gsr-Clutter-Actor.*` call (new **Gsr** API, documented in stub — not a fake `Meta` method).
3. **Workspace-animation scoped batch** — Open `prop_batch_open` (or equivalent) for the duration of `MonitorGroup` gesture / progress updates only, then flush; avoids changing behaviour for unrelated UI.
4. **Measure first** — Gate or smoke that counts `Clutter-Actor.set_rotation_angle` / `set_translation` RPCs during one `desktop-cube-swipe` drag and fails above a threshold; use the same harness to prove a batching change drops call count.

**Out of scope for a quick fix:** expecting users to disable Desktop Cube on `gsr`; claiming headless `ok` closes this bug.

## Related

- [`docs/bugs/2026-11-14-desktop-cube-swipe-drag.md`](2026-11-14-desktop-cube-swipe-drag.md) — input paths, `DragGesture`, harness, Stop A checklist.
- [`docs/bugs/done/2026-11-07-desktop-cube-lockup.md`](done/2026-11-07-desktop-cube-lockup.md) — cube enable / perspective lockup (different failure).

## LLM efforts

- 2026-12-11. Bug file created from Alan’s live login feedback and code audit (`Clutter_generated.vala` per-transform RPC, existing `batch.whitelist` / `Batch.vala`). Split from cube-swipe bug proposal section. No `src/` change in this step.