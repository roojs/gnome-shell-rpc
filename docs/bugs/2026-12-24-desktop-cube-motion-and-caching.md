# Desktop Cube mid-drag freeze: motion coalescing and transform caching

**User goal:** dragging the 3D Desktop Cube on desktop, panel, or overview in a live graphical `gsr` session visibly rotates the cube smoothly with the pointer, at the RPC boundary, with stock GNOME Shell and stock extensions unchanged.

**Status:** OPEN — Phase 1 applied (2026-12-24); Phase 2+ not started.

Prior bug reports closed and archived as superseded by this bug:
- [`docs/bugs/done/2026-11-14-desktop-cube-swipe-drag.md`](done/2026-11-14-desktop-cube-swipe-drag.md)
- [`docs/bugs/done/2026-12-11-workspace-cube-transform-rpc-flood.md`](done/2026-12-11-workspace-cube-transform-rpc-flood.md)

## Diagnosis

- Slow 16 Hz tablet/SPICE drags (`tests/live-session/virsh-tablet-hdrag.sh`, 60 ms between steps) visibly rotate the 3D cube mid-drag on the live VM (Dec 6 overview, Dec 10 desktop wallpaper).
- Real mouse/touchpad drags arrive at 60–125 Hz (8–16 ms between `MOTION` events), while one Desktop Cube `updateMonitorGroup()` / `_updateWorkspacesState()` call triggers ~120–250+ synchronous RPC round-trips (`get_translation`, `rotation_angle_y` getters inside `Array.sort`, `stage.perspective`, `apply_relative_transform_to_point`, `get_children`, `set_child_at_index`, and `_shouldShowWindow`).
- In `src/server/libmutter-clutter-18/Clutter.vala`, the stage event filter drains queued events in a `do { _clutter_stage_process_queued_events(flush_stage); } while (flush_again);` loop while `gsr-server` is blocked waiting on `gsr-client` for each `MOTION` event; whenever per-event RPC time exceeds the input interval, `flush_again` stays true and the compositor never returns to the main loop to paint a frame until motion stops or the button releases.
- The Dec 12–16 `Batch.vala` runtime-deferral path saves nearly zero RPCs on Desktop Cube because `Gsr.Client.Rpc.call_value` flushes `instance` before every non-batched call (`set_pivot_point`, `get_translation`, `clip_to_allocation`, `get_children`, `apply_relative_transform_to_point`, `rotation_angle_y` getter), `flush_runtime_transform_batch` replays 5–6 separate RPCs anyway, and `before-update` flush checks `notif.reply_id == 0` against a blocking subscription.

## Strategy

- ✅ **Phase 1 (first):** remove the dodgy runtime-batching code, `Context.notify_ready` trampoline, synthetic `primary_button_down` state hack, and artificial transform batch gate added during the Dec 11–18 work.
- 🔷 ⏳ **Phase 2:** measure actual per-motion RPC counts, method breakdown, and ms/event latency on the live drag path before optimizing.
- 🔷 ⏳ **Phase 3:** coalesce consecutive `MOTION` events and yield to the stage frame clock on `gsr-server` instead of spinning in `Clutter.vala`'s `do ... while (flush_again)` drain loop.
- 🔷 ⏳ **Phase 4:** cache pure-value transform and stage getters (`translation_*`, `rotation_angle_*`, `pivot_point_*`, `Stage.perspective`) on the client so Desktop Cube stops firing synchronous read round-trips on every update.
- 🔷 ⏳ **Phase 5:** add a real-rate (100 Hz) drag test that checks mid-drag scanout movement, fix the remaining panel `MOTION` `state=0` bug (`miss panel-swipe`) at its real source, and verify Stop A on Alan's graphical login.
- ℹ️ Keep the non-cube changes that landed alongside the Dec 16 commit (`OLLMrpc.Client.SocketSession` migration, `libocrpc-packaged-only` / `check-libocrpc-dev.sh` / `reject-private-ocrpc.sh` / `gsr-installed-ocrpc-gate.sh`, `Server.vala` `conn.ready` reparent guard).

## Phase 1 — Remove dodgy runtime-batching and synthetic-state code

Edits are **Remove** / **Replace with** from the current tree; verify surrounding context before applying.

- ✅ Revert the runtime transform deferral in `Batch.vala` back to construct-only `prop_batch_open` batching.
- ✅ Remove the `Context.notify_ready` → `Batch.notify_ready` → `Application.replace_alt_f2` circular C-symbol trampoline and `export_dynamic` hack.
- ✅ Remove the uncommitted `Event.compose_relay_state` / `primary_button_down` synthetic `BUTTON1_MASK` hack in `Event.vala` and `Actor.override.vala`.
- ✅ Delete the artificial `transform-property-batch-gate*` files and Meson target, plus `gsr-client-application.{h,vapi}`.
- ✅ Confirm `src/server/libmutter-clutter-18/ClutterActor.vala` stays free of `GSR_POINTER_HDRAG_PACE_US` / `Posix.usleep` (already removed in the working tree).
- ✅ Rebuild (`ninja -C build`) and run existing `meson test -C build` gates to verify a clean baseline before Phase 2.

### 1. `src/client/libmutter-clutter-rpc-16/Batch.vala` — restore construct-only `Batch`

**Why:** Runtime transform deferral in `Batch.vala` is flushed immediately by Desktop Cube's interleaved getters and non-batched calls, replays multiple RPCs anyway, and couples `libmutter-clutter-rpc` to `Application.replace_alt_f2`.

**Where:** Entire class body of `Gsr.Client.Clutter.Batch`.

**Depends on:** §2, §3, §4, §5, §6, §7, §8.

#### Remove
```vala
		/**
		 * When true (after {@code Meta.Context.notify_ready}),
		 * transform-like property writes may queue until
		 * {@link flush_all_deferred} — not during startup.
		 */
		public static bool enabled = false;

		/** Gate / test toggles without linking the static field as a C global. */
		public static void set_enabled(bool on)
		{
			enabled = on;
		}

		/**
		 * {@code Meta.Context.notify_ready} on the client.
		 * {@code init.js} does not return, so this is where boot finishes:
		 * {@link Gsr.Client.Application.replace_alt_f2}, then {@link enabled}.
		 */
		public static void notify_ready()
		{
			if (enabled) {
				return;
			}
			Gsr.Client.Application.replace_alt_f2();
			enabled = true;
		}

		internal static Gee.HashSet<global::Clutter.Actor>? deferred_actors;

		internal static bool defer_runtime_property(string name)
		{
			if (!enabled) {
				return false;
			}
			return name.has_prefix("rotation-angle-")
				|| name.has_prefix("translation-")
				|| name.has_prefix("pivot-point-")
				|| name.has_prefix("scale-");
		}

		static void note_deferred(global::Clutter.Actor actor)
		{
			if (deferred_actors == null) {
				deferred_actors = new Gee.HashSet<global::Clutter.Actor>();
			}
			deferred_actors.add(actor);
		}

		public static void flush_all_deferred() throws GLib.Error
		{
			if (deferred_actors == null || deferred_actors.size == 0) {
				return;
			}
			var pending = deferred_actors.to_array();
			deferred_actors.clear();
			foreach (unowned global::Clutter.Actor actor in pending) {
				if (actor.prop_batch.size > 0) {
					flush_prop(actor);
				}
			}
		}

		static void flush_prop_entry(
			global::Clutter.Actor actor,
			string pname,
			GLib.Value val
		) throws GLib.Error {
			if (val.type() == typeof(double)) {
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_property", actor,
					OLLMrpc.args("sd", pname, val.get_double()));
			} else if (val.type() == typeof(float)) {
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_property", actor,
					OLLMrpc.args("sf", pname, val.get_float()));
			} else if (val.type() == typeof(bool)) {
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_property", actor,
					OLLMrpc.args("sb", pname, val.get_boolean()));
			} else if (val.type() == typeof(int)) {
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_property", actor,
					OLLMrpc.args("si", pname, val.get_int()));
			} else if (val.type() == typeof(uint)) {
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_property", actor,
					OLLMrpc.args("su", pname, val.get_uint()));
			} else if (val.type().is_a(GLib.Type.OBJECT)) {
				var send = new Gee.ArrayList<GLib.Value?>();
				var key = GLib.Value(typeof(string));
				key.set_string(pname);
				send.add(key);
				send.add(val);
				Gsr.Client.Rpc.call_value(
					"Gsr-Clutter-Actor.add_properties", actor, send);
			} else {
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_property", actor,
					OLLMrpc.args("sv", pname, val.get_string()));
			}
		}

		static bool flush_via_runtime_transform(
			Gee.HashMap<string, GLib.Value?> batch
		) {
			if (!enabled || batch.size == 0) {
				return false;
			}
			foreach (var key in batch.keys) {
				if (!defer_runtime_property(key)) {
					return false;
				}
			}
			return true;
		}

		static void flush_runtime_transform_batch(
			global::Clutter.Actor actor,
			Gee.HashMap<string, GLib.Value?> pending
		) throws GLib.Error {
			if (pending.has_key("rotation-angle-x")) {
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_rotation_angle", actor,
					OLLMrpc.args("id", 0,
						pending.get("rotation-angle-x").get_double()));
			}
			if (pending.has_key("rotation-angle-y")) {
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_rotation_angle", actor,
					OLLMrpc.args("id", 1,
						pending.get("rotation-angle-y").get_double()));
			}
			if (pending.has_key("rotation-angle-z")) {
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_rotation_angle", actor,
					OLLMrpc.args("id", 2,
						pending.get("rotation-angle-z").get_double()));
			}
			if (pending.has_key("translation-x")
					|| pending.has_key("translation-y")
					|| pending.has_key("translation-z")) {
				double tx = pending.has_key("translation-x")
					? pending.get("translation-x").get_float()
					: (double) actor.translation_x;
				double ty = pending.has_key("translation-y")
					? pending.get("translation-y").get_float()
					: (double) actor.translation_y;
				double tz = pending.has_key("translation-z")
					? pending.get("translation-z").get_float()
					: (double) actor.translation_z;
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_translation", actor,
					OLLMrpc.args("fff", tx, ty, tz));
			}
			if (pending.has_key("scale-x") || pending.has_key("scale-y")) {
				double sx = pending.has_key("scale-x")
					? pending.get("scale-x").get_double()
					: actor.scale_x;
				double sy = pending.has_key("scale-y")
					? pending.get("scale-y").get_double()
					: actor.scale_y;
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_scale", actor,
					OLLMrpc.args("dd", sx, sy));
			}
			if (pending.has_key("pivot-point-x")
					&& pending.has_key("pivot-point-y")) {
				double px = pending.get("pivot-point-x").get_float();
				double py = pending.get("pivot-point-y").get_float();
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_pivot_point", actor,
					OLLMrpc.args("ff", (float) px, (float) py));
				if (pending.has_key("pivot-point-z")) {
					flush_prop_entry(
						actor, "pivot-point-z",
						pending.get("pivot-point-z"));
				}
			} else {
				foreach (var entry in pending.entries) {
					if (entry.key.has_prefix("pivot-point-")) {
						flush_prop_entry(actor, entry.key, entry.value);
					}
				}
			}
		}

		public static void flush_prop(GLib.Object? instance) throws GLib.Error
		{
			var actor = instance as global::Clutter.Actor;
			if (actor != null && actor.prop_batch_open && actor.prop_batch.size == 0) {
				actor.prop_batch_open = false;
			}
			if (actor != null && actor.prop_batch.size > 0) {
				actor.prop_batch_open = false;
				if (deferred_actors != null) {
					deferred_actors.remove(actor);
				}
				var pending = new Gee.HashMap<string, GLib.Value?>();
				foreach (var entry in actor.prop_batch.entries) {
					pending.set(entry.key, entry.value);
				}
				actor.prop_batch.clear();
				if (flush_via_runtime_transform(pending)) {
					flush_runtime_transform_batch(actor, pending);
					return;
				}
				var send = new Gee.ArrayList<GLib.Value?>();
				foreach (var entry in pending.entries) {
					var key = GLib.Value(typeof(string));
					key.set_string(entry.key);
					send.add(key);
					send.add(entry.value);
				}
				Gsr.Client.Rpc.call_value(
					"Gsr-Clutter-Actor.add_properties", actor, send);
			}
		}

		public static OLLMrpc.Response call_value(
			string method,
			global::Clutter.Actor actor,
			string name,
			Gee.ArrayList<GLib.Value?>? args = null,
			OLLMrpc.Live.Buffer? buffer = null
		) throws GLib.Error {
			var defer = actor.prop_batch_open
				|| (args != null
					&& args.size > 0
					&& defer_runtime_property(name));
			if (defer && args != null && args.size > 0) {
				actor.prop_batch.set(name, args.get(args.size - 1));
				if (!actor.prop_batch_open) {
					note_deferred(actor);
				}
				return new OLLMrpc.Response();
			}
			return Gsr.Client.Rpc.call_value(method, actor, args, buffer);
		}
```

#### Replace with
```vala
		public static void flush_prop(GLib.Object? instance) throws GLib.Error
		{
			var actor = instance as global::Clutter.Actor;
			if (actor != null && actor.prop_batch_open && actor.prop_batch.size == 0) {
				actor.prop_batch_open = false;
			}
			if (actor != null && actor.prop_batch.size > 0) {
				actor.prop_batch_open = false;
				var send = new Gee.ArrayList<GLib.Value?>();
				foreach (var entry in actor.prop_batch.entries) {
					var key = GLib.Value(typeof(string));
					key.set_string(entry.key);
					send.add(key);
					send.add(entry.value);
				}
				actor.prop_batch.clear();
				Gsr.Client.Rpc.call_value("Gsr-Clutter-Actor.add_properties",
					 actor, send);
			}
		}

		public static OLLMrpc.Response call_value(
			string method,
			global::Clutter.Actor actor,
			string name,
			Gee.ArrayList<GLib.Value?>? args = null,
			OLLMrpc.Live.Buffer? buffer = null
		) throws GLib.Error {
			if (actor.prop_batch_open && args != null && args.size > 0) {
				actor.prop_batch.set(name, args.get(args.size - 1));
				return new OLLMrpc.Response();
			}
			return Gsr.Client.Rpc.call_value(method, actor, args, buffer);
		}
```

### 2. `src/client/libmutter-clutter-rpc-16/batch.whitelist` — drop transform setters

**Why:** Transform setters should not route into the construct-only `add_properties` whitelist where Gi wire types caused `-32602` errors.

**Where:** End of `src/client/libmutter-clutter-rpc-16/batch.whitelist`.

**Depends on:** §1.

#### Remove
```text
Clutter.Actor.set_opacity
Clutter.Actor.set_rotation_angle_x
Clutter.Actor.set_rotation_angle_y
Clutter.Actor.set_rotation_angle_z
Clutter.Actor.set_pivot_point_z
```

#### Replace with
```text
Clutter.Actor.set_opacity
```

### 3. `src/client/libmutter-clutter-rpc-16/Clutter.deny` and `src/client/libmutter-clutter-rpc-18/Clutter.deny` — undeny `set_translation` and `set_rotation_angle`

**Why:** Restore generated `set_translation` and `set_rotation_angle` stubs until Phase 4 adds proper client-side caching.

**Where:** Actor translation block in both `Clutter.deny` files.

**Depends on:** §4.

#### Remove
```text
Actor.translation_x
Actor.translation_y
Actor.translation_z
Actor.set_translation
Actor.set_rotation_angle
```

#### Replace with
```text
Actor.translation_x
Actor.translation_y
Actor.translation_z
```

### 4. `src/client/libmutter-clutter-rpc-16/overrides/Actor.override.vala` — remove batch relays and synthetic state hook

**Why:** Remove hand-written batching relays (`set_rotation_angle`, `set_translation`, `Batch.enabled` branch in `set_scale`) and the uncommitted `Event.compose_relay_state` calls in `relay_event` / `relay_captured_event`.

**Where:** Four small regions in `Actor.override.vala`: `relay_event`, `relay_captured_event`, after `set_pivot_point`, and `set_scale`.

**Depends on:** §1, §3, §5.

##### Part 1 — `relay_event()`

#### Remove
```vala
			var state = 0u;
			if (type != EventType.scroll && call.args.size > 9) {
				state = call.args.get(9).get_uint();
			}
			state = Event.compose_relay_state(type, button, state);
			var ev = Event.from_local(type, x, y, button, state, keyval);
```

#### Replace with
```vala
			var state = 0u;
			if (type != EventType.scroll && call.args.size > 9) {
				state = call.args.get(9).get_uint();
			}
			var ev = Event.from_local(type, x, y, button, state, keyval);
```

##### Part 2 — `relay_captured_event()`

#### Remove
```vala
			var state = 0u;
			if (type != EventType.scroll && call.args.size > 9) {
				state = call.args.get(9).get_uint();
			}
			state = Event.compose_relay_state(type, button, state);
			var ev = Event.from_local(type, x, y, button, state, keyval);
```

#### Replace with
```vala
			var state = 0u;
			if (type != EventType.scroll && call.args.size > 9) {
				state = call.args.get(9).get_uint();
			}
			var ev = Event.from_local(type, x, y, button, state, keyval);
```

##### Part 3 — remove `set_rotation_angle()` and `set_translation()` after `set_pivot_point()`

#### Remove
```vala
	/**
	 * Construct {@code prop_batch_open} and post-startup
	 * {@link Gsr.Client.Clutter.Batch.enabled}
	 * route transform writes through {@link Gsr.Client.Clutter.Batch}.
	 */
	public void set_rotation_angle(RotateAxis axis, double angle)
	{
		string pname;
		switch ((int) axis) {
			case 0:
				pname = "rotation-angle-x";
				break;
			case 1:
				pname = "rotation-angle-y";
				break;
			case 2:
				pname = "rotation-angle-z";
				break;
			default:
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_rotation_angle", this,
					OLLMrpc.args("id", (int) axis, angle));
				return;
		}
		Gsr.Client.Clutter.Batch.call_value(
			"Clutter-Actor.set_rotation_angle", this, pname,
			OLLMrpc.args("d", angle));
	}

	public void set_translation(
		float translate_x,
		float translate_y,
		float translate_z
	) {
		if (Gsr.Client.Clutter.Batch.enabled) {
			Gsr.Client.Clutter.Batch.call_value(
				"Clutter-Actor.set_translation", this, "translation-x",
				OLLMrpc.args("f", (double) translate_x));
			Gsr.Client.Clutter.Batch.call_value(
				"Clutter-Actor.set_translation", this, "translation-y",
				OLLMrpc.args("f", (double) translate_y));
			Gsr.Client.Clutter.Batch.call_value(
				"Clutter-Actor.set_translation", this, "translation-z",
				OLLMrpc.args("f", (double) translate_z));
			return;
		}
		Gsr.Client.Rpc.call_value(
			"Clutter-Actor.set_translation", this,
			OLLMrpc.args("fff",
				(double) translate_x,
				(double) translate_y,
				(double) translate_z));
	}
```

##### Part 4 — `set_scale()`

#### Remove
```vala
		this.cached_scale_x = scale_x;
		this.cached_scale_y = scale_y;
		if (Gsr.Client.Clutter.Batch.enabled) {
			Gsr.Client.Clutter.Batch.call_value(
				"Clutter-Actor.set_scale", this, "scale-x",
				OLLMrpc.args("d", scale_x));
			Gsr.Client.Clutter.Batch.call_value(
				"Clutter-Actor.set_scale", this, "scale-y",
				OLLMrpc.args("d", scale_y));
			return;
		}
		Gsr.Client.Rpc.call_value(
			"Clutter-Actor.set_scale", this,
			OLLMrpc.args("dd", scale_x, scale_y));
```

#### Replace with
```vala
		this.cached_scale_x = scale_x;
		this.cached_scale_y = scale_y;
		Gsr.Client.Rpc.call_value(
			"Clutter-Actor.set_scale", this,
			OLLMrpc.args("dd", scale_x, scale_y));
```

### 5. `src/client/libmutter-clutter-rpc-18/Event.vala` — remove synthetic `BUTTON1_MASK` state tracking

**Why:** Faking `BUTTON1_MASK` via a global static `primary_button_down` bool masks real state-packing bugs and can stick button state if a release is delivered to another surface.

**Where:** `compose_relay_state` helper and `apply_state` `button_press`/`button_release`/`motion` cases.

**Depends on:** §4.

##### Part 1 — remove `primary_button_down`, `SYNTH_BUTTON1_MASK`, and `compose_relay_state()`

#### Remove
```vala
		/* Virtual / relay events sometimes omit BUTTON1 on MOTION (cube swipe). */
		private static bool primary_button_down;
		private static const uint SYNTH_BUTTON1_MASK = 1u << 8;

		public static uint compose_relay_state(
			EventType type,
			uint32 button,
			uint state
		) {
			if (type == EventType.button_press && button == BUTTON_PRIMARY) {
				primary_button_down = true;
			} else if (type == EventType.button_release && button == BUTTON_PRIMARY) {
				primary_button_down = false;
			} else if (type == EventType.motion && state == 0 && primary_button_down) {
				state |= SYNTH_BUTTON1_MASK;
			}
			return state;
		}
```

##### Part 2 — `apply_state()`

#### Remove
```vala
					this.button = state.button;
					this.state = state.state;
					if (this.button == BUTTON_PRIMARY) {
						primary_button_down = this.event_type == EventType.button_press;
					}
					break;
```

#### Replace with
```vala
					this.button = state.button;
					this.state = state.state;
					break;
```

#### Remove
```vala
					this.y = (float) state.y;
					this.state = state.state;
					if (this.state == 0 && primary_button_down) {
						this.state |= SYNTH_BUTTON1_MASK;
					}
					break;
```

#### Replace with
```vala
					this.y = (float) state.y;
					this.state = state.state;
					break;
```

### 6. `src/client/rpc/namespace.vala` — remove `before-update` deferred flush hook

**Why:** `flush_all_deferred` no longer exists once `Batch` is construct-only. Keep the `OLLMrpc.Client.SocketSession` migration intact.

**Where:** Top externs and `client.notification.connect` inside `Gsr.Client.Rpc.register()`.

**Depends on:** §1.

##### Part 1 — extern declarations

#### Remove
```vala
	[CCode (cname = "gsr_client_clutter_batch_flush_prop")]
	private extern void gsr_client_clutter_batch_flush_prop(
		GLib.Object? instance
	) throws GLib.Error;

	[CCode (cname = "gsr_client_clutter_batch_flush_all_deferred")]
	private extern void gsr_client_clutter_batch_flush_all_deferred() throws GLib.Error;
```

#### Replace with
```vala
	[CCode (cname = "gsr_client_clutter_batch_flush_prop")]
	private extern void gsr_client_clutter_batch_flush_prop(
		GLib.Object? instance
	) throws GLib.Error;
```

##### Part 2 — `client.notification.connect`

#### Remove
```vala
		client.notification.connect((notif) => {
			if (notif.method == "RPC-Live-Callback.unregister") {
				if (handlers != null) {
					handlers.unset(notif.id);
				}
				return;
			}
			if (notif.method == "before-update" && notif.reply_id == 0) {
				try {
					gsr_client_clutter_batch_flush_all_deferred();
				} catch (GLib.Error e) {
					GLib.warning("transform batch flush before update: %s", e.message);
				}
			}
		});
```

#### Replace with
```vala
		client.notification.connect((notif) => {
			if (notif.method == "RPC-Live-Callback.unregister") {
				if (handlers != null) {
					handlers.unset(notif.id);
				}
			}
		});
```

### 7. `src/client/libmutter-rpc-16/overrides/Context.override.vala`, `Meta.deny` (16 & 18), `Application.vala`, `SmokeApplication.vala`, and client Meson files — remove `Batch.notify_ready` / `replace_alt_f2` trampoline

**Why:** `Context.notify_ready` override, `gsr-client-application.{h,vapi}`, and `export_dynamic: true` were only added so `Batch.enabled` could flip from `init.js`; removing them restores clean library boundaries matching `docs/plans/done/1.2.4-shell-boot.md`.

**Where:** `Context.override.vala`, `libmutter-rpc-{16,18}/Meta.deny`, `Application.vala`, `SmokeApplication.vala`, `src/client/meson.build`, `src/client/libmutter-clutter-rpc-16/meson.build`, and delete `src/client/libmutter-clutter-rpc-16/gsr-client-application.{h,vapi}`.

**Depends on:** §1.

##### Part 1 — `src/client/libmutter-rpc-16/overrides/Context.override.vala`

#### Remove
```vala
		/**
		 * Stock calls this after startup; enables runtime transform batching
		 * ({@code init.js} never returns to Vala).
		 */
		public void notify_ready()
		{
			Gsr.Client.Clutter.Batch.notify_ready();
			try {
				Gsr.Client.Rpc.call_value("Meta-Context.notify_ready", this);
			} catch (GLib.Error e) {
				GLib.warning("Meta.Context.notify_ready: %s", e.message);
			}
		}
```

##### Part 2 — `src/client/libmutter-rpc-16/Meta.deny` and `src/client/libmutter-rpc-18/Meta.deny`

#### Remove
```text
Context.run_main_loop
Context.notify_ready
```

#### Replace with
```text
Context.run_main_loop
```

##### Part 3 — `src/client/Application.vala`

#### Remove
```vala
		internal static Gjs.Context? js_context;
		private static bool boot_complete = false;

		private const string APPLICATION_ID = "org.gnome.ShellRpc";
```

#### Replace with
```vala
		private const string APPLICATION_ID = "org.gnome.ShellRpc";
```

#### Remove
```vala
		/**
		 * Replace Alt+F2 restart. {@code restart.js} overwrites
		 * {@code RunDialog._restart} so {@code r} replaces the client.
		 * {@code init.js} does not return, so
		 * {@link Clutter.Batch.notify_ready} calls this.
		 */
		[CCode (cname = "gsr_client_application_replace_alt_f2")]
		public static void replace_alt_f2()
		{
			if (Application.boot_complete || Application.js_context == null) {
				return;
			}
			uint8 status = 0;
			Application.js_context.eval_module_file(
				"resource:///org/gnome/shell-rpc/restart.js",
				out status);
			Application.boot_complete = true;
		}
```

#### Remove
```vala
			var ctx = this.open_context({ "resource:///org/gnome/shell" });
			Application.js_context = ctx;
			Gsr.Client.Rpc.call_value("Server-Bootstrap.begin_shell_startup");
			uint8 status = 0;
			ctx.eval_module_file("resource:///org/gnome/shell/ui/init.js", out status);
			return 0;
```

#### Replace with
```vala
			var ctx = this.open_context({ "resource:///org/gnome/shell" });
			Gsr.Client.Rpc.call_value("Server-Bootstrap.begin_shell_startup");
			uint8 status = 0;
			ctx.eval_module_file("resource:///org/gnome/shell/ui/init.js", out status);
			ctx.eval_module_file("resource:///org/gnome/shell-rpc/restart.js", out status);
			return 0;
```

##### Part 4 — `src/client/SmokeApplication.vala`

#### Remove
```vala
			var ctx = this.open_context(search_path);
			Application.js_context = ctx;
			var booting_shell = script == "resource:///org/gnome/shell/ui/init.js"
```

#### Replace with
```vala
			var ctx = this.open_context(search_path);
			var booting_shell = script == "resource:///org/gnome/shell/ui/init.js"
```

#### Remove
```vala
			} else {
				ctx.eval_file(script, out status);
			}
			return status;
```

#### Replace with
```vala
			} else {
				ctx.eval_file(script, out status);
			}
			if (booting_shell) {
				ctx.eval_module_file(
					"resource:///org/gnome/shell-rpc/restart.js",
					out module_status);
			}
			return status;
```

##### Part 5 — `src/client/meson.build` and `src/client/libmutter-clutter-rpc-16/meson.build`

#### Remove
```meson
  # Batch.notify_ready calls Application.replace_alt_f2 in this binary.
  export_dynamic: true,
```

#### Remove
```meson
  link_depends: [st_rpc_lib],
  export_dynamic: true,
  build_rpath: ocrpc_rpath + ':' + client_lib_rpath + ':' + gnome_shell_pkglibdir,
```

#### Replace with
```meson
  link_depends: [st_rpc_lib],
  build_rpath: ocrpc_rpath + ':' + client_lib_rpath + ':' + gnome_shell_pkglibdir,
```

#### Remove
```meson
    '--pkg=gsr-clutter-effect-abi',
    '--pkg=gsr-client-application',
```

#### Replace with
```meson
    '--pkg=gsr-clutter-effect-abi',
```

Delete files:
- `src/client/libmutter-clutter-rpc-16/gsr-client-application.h`
- `src/client/libmutter-clutter-rpc-16/gsr-client-application.vapi`

### 8. `tests/call-sync-repro/meson.build` — remove `transform-property-batch-gate`

**Why:** The gate only exercised 30 consecutive `rotation_angle_y` sets with no interleaved reads, giving false green confidence for the removed `Batch.vala` path. Keep `gsr-installed-ocrpc` intact.

**Where:** End of `tests/call-sync-repro/meson.build`, and delete `transform-property-batch-gate*`.

**Depends on:** §1.

#### Remove
```meson
transform_property_batch_gate = executable(
  'transform-property-batch-gate',
  [
    'transform-property-batch-gate.vala',
    'transform-property-batch-gate-stubs.c',
  ],
  link_with: [
    gsr_rpc_lib,
    mutter_clutter_rpc_lib,
    gsr_server_rpc_lib,
  ],
  dependencies: [
    ocrpc_dep,
    gsr_rpc_dep,
    dependency('gio-unix-2.0'),
    dependency('atk'),
    dependency('pango'),
    dependency('graphene-gobject-1.0'),
    dependency('mutter-cogl-' + mutter_api_version),
    dependency('mutter-mtk-' + mutter_api_version),
  ],
  vala_args: ocrpc_vala_args + [
    '--pkg=gsr-rpc-16',
    '--pkg=gsr-rpc-shared',
    '--pkg=gsr-server-rpc',
    '--pkg=mutter-clutter-rpc-' + mutter_api_version,
    '--pkg=atk',
    '--pkg=pango',
    '--pkg=graphene-gobject-1.0',
    '--pkg=mutter-cogl-' + mutter_api_version,
    '--pkg=mutter-mtk-' + mutter_api_version,
    '--vapidir', gsr_rpc_build_dir,
    '--vapidir', gsr_server_build_dir,
    '--vapidir', clutter_rpc_build_dir,
    '--vapidir', meson.project_build_root() / 'vapi',
  ],
  c_args: [
    '-rdynamic',
    '-I' + meson.current_source_dir(),
    '-include', 'transform-property-batch-gate-extern.h',
    '-I' + gsr_rpc_build_dir,
    '-I' + gsr_server_build_dir,
    '-I' + clutter_rpc_build_dir,
    '-I' + meson.project_source_root() / 'src' / 'client' / 'libmutter-clutter-rpc-16',
  ],
  link_args: ['-rdynamic'],
  build_rpath: ocrpc_rpath + ':' + client_lib_rpath,
  install: false,
)
```

#### Remove
```meson
transform_batch_gate_src = meson.project_build_root() / 'src'
test(
  'transform-property-batch-deferred',
  transform_property_batch_gate,
  env: [
    'GI_TYPELIB_PATH=' + transform_batch_gate_src + ':' + mutter_typelib_dir,
    'LD_LIBRARY_PATH=' + client_lib_rpath,
  ],
  depends: [clutter_rpc_typelib, mutter_clutter_rpc_lib],
  timeout: 10,
)
```

Delete files:
- `tests/call-sync-repro/transform-property-batch-gate.vala`
- `tests/call-sync-repro/transform-property-batch-gate-extern.h`
- `tests/call-sync-repro/transform-property-batch-gate-stubs.c`

## Phase 2 — Measure live drag RPC volume and frame latency

- 🔷 ⏳ Record a hard baseline during a single Desktop Cube drag (overview and desktop) before designing Phase 3–4 patches:
  - Total synchronous RPCs per `MOTION` event and top 10 methods by count.
  - Wall-clock milliseconds spent inside one `MOTION` event round-trip vs. frame interval (16.6 ms at 60 Hz).
  - Number of stage paints (`before-update` / scanout frames) occurring during a 100 Hz drag vs. after release.
- 💩 ⏳ Check whether `debug = true` in `src/client/rpc/namespace.vala` (`SocketSession`) measurably inflates per-RPC latency on hot drag loops (do not hard-disable without checking `libocrpc` contract and Alan's call).

## Phase 3 — Motion coalescing and frame-clock yielding on `gsr-server`

- 🔷 ⏳ Write a standalone gate under `tests/call-sync-repro/` proving the starvation bug off `src/`:
  - Feed `MOTION` events at 100 Hz (every 10 ms) while each client motion handler takes ~25 ms of nested RPCs.
  - `current` reproduces the failure: `do ... while (flush_again)` in `Clutter.vala` starves frame paints until the burst ends (`mid_drag_frames == 0`).
  - `fixed` coalesces queued `MOTION` events to the latest pointer coordinates and yields to the stage paint cycle between deliveries (`mid_drag_frames >= 3`), while never dropping `BUTTON_PRESS`, `BUTTON_RELEASE`, `ENTER`, `LEAVE`, or `KEY_*`.
- 🔷 ⏳ Verify that `dnd.js` long-press cancellation (the reason `Clutter.vala`'s event filter exists) still passes when `MOTION` is coalesced to the latest coordinates rather than eagerly draining every historical motion point synchronously.
- 🔷 ⏳ Propose and review concrete `src/server/libmutter-clutter-18/Clutter.vala` (and `16` counterpart if applicable) hunks here before editing `src/`.

## Phase 4 — Client-side caching of pure transform and stage getters

- 🔷 ⏳ Follow the existing `cached_scale_x` / `cached_scale_y` / `actor_visible` / `actor_name` pattern in `Actor.override.vala` to eliminate Desktop Cube's synchronous read RPCs:
  - Cache `translation_x`, `translation_y`, `translation_z` locally so setting one axis does not call `get_translation` over RPC.
  - Cache `rotation_angle_x`, `rotation_angle_y`, `rotation_angle_z` locally so `_depthSortCubeFaces`'s `Array.sort` does 0 RPCs instead of ~10–12.
  - Cache `pivot_point_x`, `pivot_point_y`, `pivot_point_z` locally.
  - Cache `Stage.perspective` in `Stage.override.vala` (invalidate on stage allocation / monitor change) so `_getExplodeFactors` and `_depthSortWindowActors` stop re-fetching perspective ~5+ times per frame.
- 🔷 ⏳ Handle invalidation cleanly when a `Clutter.Transition` / implicit ease animates a cached transform property on the server (read from server or mark dirty while an animation touches that property).
- 💩 ⏳ Only if Phase 2 + Phase 3 + getter caching still leaves per-frame RPC time above ~8–10 ms: add a single GSR-owned `Gsr-Clutter-Actor.set_transforms` RPC (bitmask + values) so all dirty transforms on an actor cross the wire in one message instead of 5–6.
- 🔷 ⏳ Prove with a gate exercising real interleaved read+write Desktop Cube patterns (not a write-only loop) and re-run the Phase 2 measurement to confirm RPC count and ms/event drop.

## Phase 5 — Real-rate drag harness, panel `state=0` fix, and Stop A

- 🔷 ⏳ Add a 100 Hz drag test (10 ms step interval, not 60 ms `virsh-tablet-hdrag.sh`) that captures mid-drag scanout frames and fails if pixels do not change while the drag is still active.
- 🔷 ⏳ Root-cause and fix the remaining nested `desktop-cube-swipe` `miss panel-swipe` (`MOTION` `state=0` on the `St` captured path) at the real server/relay boundary without any client-side synthetic button-state guess.
- 🔷 ⏳ Stop A (only completion bar): Alan logs into the graphical `gsr` session after install, drags with his real pan input on desktop/panel/overview, and confirms the 3D cube tracks smoothly mid-drag.

## LLM notes

- 🚫 Do not touch gnome-shell JavaScript, Desktop Cube extension code, or `GI_RPC_JS_OVERRIDE_DIR`; all fixes stay at the RPC boundary.
- 🚫 Do not revert the `OLLMrpc.Client.SocketSession` migration or `libocrpc-packaged-only` scripts/gates that landed in commit `7bf0faa8`.
- 🚫 Do not `meson install` onto `/usr` or restart the live session without an explicit ask.

## LLM efforts

- 2026-12-24. Created from analysis of archived `2026-11-14-desktop-cube-swipe-drag.md` and `2026-12-11-workspace-cube-transform-rpc-flood.md`. Phase 1 cleanup fences proposed; awaiting approval before modifying `src/`.
- 2026-12-24. **Phase 1 applied** per fences: construct-only `Batch.vala`; removed runtime deferral, `Batch.notify_ready` / `Context.override` client hook, `Application` `js_context`/`replace_alt_f2` boot path (inline `restart.js` again); removed synthetic relay state; restored generated `set_translation`/`set_rotation_angle`; deleted `transform-property-batch-gate*`, `gsr-client-application.{h,vapi}`; dropped client `export_dynamic`. `meson setup build --reconfigure` + `ninja -C build` OK. `meson test -C build --no-rebuild`: Ok 59, Expected Fail 29, **Fail 4** (`gsr-installed-ocrpc`, `live-interface-gir-gate` SIGSEGV, `class-struct-offset-gate`, `later-callback-nested-add` SIGSEGV) — unchanged environment/gate issues, not introduced by Phase 1. **Stop A** still open.
