# Desktop Cube mid-drag freeze: motion coalescing and transform caching

**User goal:** dragging the 3D Desktop Cube on desktop, panel, or overview in a live graphical `gsr` session visibly rotates the cube smoothly with the pointer, at the RPC boundary, with stock GNOME Shell and stock extensions unchanged.

**Status:** OPEN — Phase 1 & Phase 2 complete (2026-12-24); ready for Phase 3.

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
- ✅ **Phase 2:** measure actual per-motion RPC counts, method breakdown, and ms/event latency on the live drag path before optimizing.
- ✅ **Phase 3:** coalesce consecutive `MOTION` events and yield to the stage frame clock on `gsr-server` instead of spinning in `Clutter.vala`'s `do ... while (flush_again)` drain loop.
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

- ✅ Record a hard baseline during a single Desktop Cube drag (overview and desktop) before designing Phase 3–4 patches:
  - Total synchronous RPCs per `MOTION` event and top 10 methods by count.
  - Wall-clock milliseconds spent inside one `MOTION` event round-trip vs. frame interval (16.6 ms at 60 Hz).
  - Number of stage paints (`before-update` / scanout frames) occurring during a 100 Hz drag vs. after release.
- ✅ Check whether `debug = true` in `src/client/rpc/namespace.vala` (`SocketSession`) measurably inflates per-RPC latency on hot drag loops (do not hard-disable without checking `libocrpc` contract and Alan's call).

### Phase 2 baseline (2026-12-24, nested `desktop-cube-swipe/ui/init`, 12 workspaces, 33 Hz drag)

Captured from `org.gnome.ShellRpc.debug.log` + `mutter-rpc.debug.log` with `Gsr.Debug` (`libdex-1` buffered logging) active on both processes.

- **Per-RPC RTT floor** (`n = 12,332` matched desktop-drag RPCs): **p50 = 253 µs**, avg = 276 µs (`129 µs` client→server + `119 µs` server→client). At 60 Hz (`16.67 ms` budget), the hard synchronous RPC ceiling per frame is **≤ 60 RPCs**.
- **`SocketSession.debug = true` overhead**: **negligible (< 0.8% of RTT)**. In `libocrpc.so`, `debug = true` emits only short `GLib.debug(...)` strings (`SocketSession.vala:170`, `Session.vala:443`, `Session.vala:455`) with no payload dumps. With `--debug` off, `Gsr.Debug.log` returns on line 1 (< 1 µs/RPC); with `--debug` on, `Gsr.Debug` buffers at `~0.69 µs/line` (~2 µs/RPC). Keep `debug = true`.
- **Overview drag steady-state** (excluding the `9,813`-RPC / `2.84 s` drag-begin setup burst):
  - **MOTION handler** (`captured-event` → `before-update`, `n = 8`): avg **529 RPCs** (438–503 typical), **146.1 ms** avg / **138.1 ms** p50 (**8.3×** 60 Hz budget). Split: **65.5% READ** (346.5), **29.9% WRITE** (158.5).
  - **Stage layout/paint** (`before-update` → next event): **~311 RPCs**, **95.9 ms** p50 (**5.8×** budget).
  - **Combined frame**: **~840 RPCs / ~234 ms (~4.3 FPS)** on 12 workspaces (~280 RPCs / ~78 ms scaled to 4 workspaces).
  - **Stage `before-update` rate**: **1.9 Hz** mid-drag (`10` in `5.25 s`) → jumps to **24.0 Hz** (`12` in `0.50 s`) immediately after release.
- **Desktop drag steady-state**:
  - **MOTION handler** (`captured-event` → `before-update`, `n = 14`): avg **740 RPCs** (~650 typical), **203.8 ms** avg / **195.8 ms** p50 (**11.8×** 60 Hz budget). Split: **65.1% READ** (481.1), **33.6% WRITE** (248.2).
  - **Stage layout/paint** (`before-update` → next event): **~64 RPCs**, **24.7 ms** p50 (**1.5×** budget).
  - **Combined frame**: **~715 RPCs / ~221 ms (~4.5 FPS)** on 12 workspaces (~240 RPCs / ~75 ms scaled to 4 workspaces).
  - **Stage `before-update` rate**: **4.8 Hz** mid-drag (`17` in `3.57 s`) → jumps to **40.0 Hz** (`20` in `0.50 s`) immediately after release. Even at 33 Hz, back-to-back motions (`+67 ms` 304 ms → `+375 ms` 318 ms) ran with **0 paints in between**. At real **100 Hz** (10 ms/event), 13–19 motions queue during every single handler, so `Clutter.vala`'s `do ... while (flush_again)` loop starves painting to **0 Hz mid-drag**.

#### Top methods per steady-state MOTION (12 workspaces)

| Rank | Desktop drag method | Cat | /motion | ms | Overview drag method | Cat | /motion | ms |
|---:|---|---|---:|---:|---|---|---:|---:|
| 1 | `Meta-WorkspaceManager.get_layout_rows` | READ | 67.1 | 15.9 | `St-Adjustment.get_value` | READ | 74.0 | 16.6 |
| 2 | `Clutter-Actor.get_x` | READ | 59.7 | 13.9 | `Clutter-Actor.apply_relative_transform_to_point` | READ | 54.0 | 14.8 |
| 3 | `Clutter-Actor.get_translation` | READ | 53.6 | 13.7 | `Clutter-Actor.get_translation` | READ | 40.6 | 9.7 |
| 4 | `Clutter-Actor.set_translation` | WRITE | 53.6 | 13.8 | `Clutter-Actor.set_translation` | WRITE | 40.6 | 9.7 |
| 5 | `Clutter-Actor.get_property` | READ | 50.0 | 13.1 | `Clutter-Actor.set_child_at_index` | WRITE | 40.5 | 10.1 |
| 6 | `St-Adjustment.get_value` | READ | 47.5 | 11.4 | `Clutter-Actor.get_property` | READ | 33.2 | 8.0 |
| 7 | `Clutter-Actor.get_next_sibling` | READ | 36.0 | 9.2 | `Clutter-Actor.get_height` | READ | 27.0 | 5.9 |
| 8 | `St-ThemeContext.get_for_stage` | READ | 33.9 | 8.7 | `Clutter-Actor.get_next_sibling` | READ | 22.5 | 5.0 |
| 9 | `St-ThemeContext.get_scale_factor` | READ | 33.9 | 8.1 | `Clutter-Actor.get_children` | READ | 15.4 | 3.8 |
| 10 | `Clutter-Actor.get_text_direction` | READ | 33.0 | 7.8 | `Clutter-Actor.set_pivot_point_z` | WRITE | 14.6 | 3.6 |
| 11 | `Clutter-Actor.set_pivot_point_z` | WRITE | 27.9 | 7.2 | `Clutter-Actor.set_property` | WRITE | 14.6 | 3.7 |
| 12 | `Clutter-Actor.set_pivot_point` | WRITE | 27.9 | 7.1 | `Clutter-Stage.get_perspective` | READ | 14.6 | 3.5 |
| 13 | `Clutter-Actor.set_property` | WRITE | 27.9 | 7.9 | `Clutter-Actor.get_parent` | READ | 14.6 | 3.5 |
| 14 | `Clutter-Actor.set_opacity` | WRITE | 27.6 | 6.9 | `Clutter-Actor.queue_relayout` | WRITE | 14.1 | 3.0 |
| 15 | `Clutter-Actor.set_clip_to_allocation` | WRITE | 26.7 | 6.7 | `Clutter-Actor.set_opacity` | WRITE | 14.0 | 3.4 |

#### Implications for Phase 3 & Phase 4

1. **Phase 3 (motion coalescing + paint yield)** is mandatory: even after caching, 12-workspace drags will exceed 10 ms/event, so without coalescing + yielding to `before-update` any 100 Hz input still starves painting.
2. **Phase 4 (client-side caching + no-op write elision)** has much larger headroom than transforms alone:
   - Pure transform/perspective getters (`get_translation`, `get_property` for `rotation-angle-*`, `Stage.get_perspective`) are ~15% of MOTION RPCs.
   - **Non-transform getters** (`Meta-WorkspaceManager.get_layout_rows`, `St-Adjustment.get_value`, `St-ThemeContext.get_for_stage` + `get_scale_factor`, `Clutter-Actor.get_x`/`get_height`/`get_text_direction`, and child-graph `get_first_child`/`get_next_sibling`/`get_children`/`get_parent`) are **another ~45–50%** of all steady-state RPCs!
   - **Unchanged no-op writes** (`set_pivot_point`, `set_pivot_point_z`, `set_opacity`, `set_clip_to_allocation`, `set_child_at_index` when already at index, unchanged `set_translation`) are **another ~15–20%**.
   - Together, **~70–75% of steady-state drag RPCs** are eliminable purely on the client without inventing batch protocols.

## Phase 3 — Motion coalescing and frame-clock yielding on `gsr-server`

- 🔷 ✔️ Standalone Vala gate added at `tests/call-sync-repro/motion-coalesce-gate.vala` (registered in `tests/call-sync-repro/meson.build` as `motion-coalesce-current` [`should_fail: true`] and `motion-coalesce-fixed`), exercising a real headless Mutter stage (`800x600`) under 100 Hz (10 ms) pointer drag plus the `dnd.js` batched-leave `Clutter.ClickAction` long-press cancel invariant:
  - **Key finding:** Returning `CLUTTER_EVENT_STOP` from `Clutter.Event.add_filter()` on `MOTION` makes `clutter_stage_handle_event()` call `clutter_click_action_release()` outside `current_event` (breaking `dnd.js` long-press cancel). Even better: **Mutter already compresses queued `MOTION` events and yields to `ClutterFrameClock` natively.** The sole cause of the 100 Hz starvation freeze is `src/server/libmutter-clutter-18/Clutter.vala`'s `do { _clutter_stage_process_queued_events(flush_stage); } while (flush_again);` loop running on **every** event (including every `MOTION`), draining all queued motions synchronously before returning to GLib.
  - Restricting `_clutter_stage_process_queued_events(flush_stage)` to `event.get_type() == global::Clutter.EventType.LEAVE` (with a re-entrancy guard `flushing_leave`) preserves the `dnd.js` batched-leave invariant while restoring Mutter's native motion compression and mid-drag painting:
    - `motion-coalesce-current` (25 ms block, `fed=40`): **`EXPECTEDFAIL`** — `delivered=40`, `mid_drag_frames=2`, `angle=0.0->2.0`, `last_x=500/500`, `dnd_cancel=1(cur=1,type=3)`.
    - `motion-coalesce-fixed` (25 ms block, `fed=40`): **`OK`** — `delivered=17`, `mid_drag_frames=17`, `angle=0.0->78.0`, `last_x=500/500`, `press=1`, `release=1`, `dnd_cancel=1(cur=1,type=3)`.
    - Stress run `fixed 80` (80 ms block, `fed=60`): **`PASS`** — `delivered=9`, `mid_drag_frames=9`, `angle=0.0->114.0`, `last_x=700/700`, `dnd_cancel=1(cur=1,type=3)`.
    - Stress run `fixed 150` (150 ms block, `fed=60`): **`PASS`** — `delivered=5`, `mid_drag_frames=6`, `angle=0.0->120.0`, `last_x=700/700`, `dnd_cancel=1(cur=1,type=3)`.
- ✅ Applied to `src/server/libmutter-clutter-18/Clutter.vala` and verified:
  - `ninja -C build` OK; `meson test -C build --no-rebuild motion-coalesce-current motion-coalesce-fixed` (`EXPECTEDFAIL` + `OK`).
  - Nested `GI_META_SMOKE=desktop-cube-swipe/ui/init` live proof:
    - **Overview drag:** 14 input steps compressed to `7` delivered updates (`602 -> 482 -> 402 -> 322 -> 242 -> 202`) with **`1 before-update` paint between every steady-state `MOTION`** (vs. Phase 2's back-to-back motions starving paints).
    - **Desktop drag:** 14 input steps compressed to `9` delivered updates (`242 -> 282 -> 362 -> ... -> 762`) with **`1 before-update` paint between every steady-state `MOTION`**.
  - `./scripts/weston-gsr-prove.sh`: **`prove ec=0`**, picker up in 18 s, clean shutdown.

### Proposed fix: `src/server/libmutter-clutter-18/Clutter.vala`

#### Remove

```vala
		private static int queued_flush_depth;
		private static bool flush_again;
		private static global::Clutter.Stage? flush_stage;
```

#### Replace with

```vala
		private static bool flushing_leave;
		private static global::Clutter.Stage? flush_stage;
```

#### Remove

```vala
			/* A pointer burst queues motions. Delivering one blocks on the
			 * client, and the main loop takes the rest of the burst while
			 * that delivery is still on the stack. Flush again when it
			 * returns, or the long-press timeout runs first and the drag
			 * never starts. */
			global::Clutter.Event.add_filter(null, (event, event_actor) => {
				if (global::Clutter.get_current_event() == null) {
					open_event = clutter_event_copy(event);
				}
				if (event_actor != null) {
					var stage = event_actor.get_stage();
					if (stage != null) {
						flush_stage = (global::Clutter.Stage) stage;
					}
				}
				if (flush_stage == null) {
					return false;
				}
				if (queued_flush_depth > 0) {
					flush_again = true;
					return false;
				}
				do {
					flush_again = false;
					queued_flush_depth++;
					_clutter_stage_process_queued_events(flush_stage);
					queued_flush_depth--;
				} while (flush_again);
				return false;
			});
```

#### Replace with

```vala
			/* Flush queued stage events only on LEAVE so batched drag motions
			 * still reach ClutterClickAction before a synthesized leave cancels
			 * long-press (dnd.js). Draining on MOTION defeats Mutter's native
			 * motion compression and starves ClutterFrameClock mid-drag. */
			global::Clutter.Event.add_filter(null, (event, event_actor) => {
				if (global::Clutter.get_current_event() == null) {
					open_event = clutter_event_copy(event);
				}
				if (event_actor != null) {
					var stage = event_actor.get_stage();
					if (stage != null) {
						flush_stage = (global::Clutter.Stage) stage;
					}
				}
				if (flush_stage == null) {
					return false;
				}
				if (event.get_type() == global::Clutter.EventType.LEAVE
						&& !flushing_leave) {
					flushing_leave = true;
					_clutter_stage_process_queued_events(flush_stage);
					flushing_leave = false;
				}
				return false;
			});
```

## Phase 4 — Client-side caching of pure transform and stage getters

### Phase 4A — Pure scalar/struct getter caches & easing-aware no-op write elision (✅ applied & verified)

- ✅ Applied across `WorkspaceManager.override.vala`, `ThemeContext.override.vala`, `Adjustment.override.vala`, `Stage.override.vala` (`16` & `18`), `Actor.override.vala`, and matching `.deny` lists (`Meta.deny` 16/18, `St.deny`, `Clutter.deny` 16/18).
- ✅ Verified:
  - `ninja -C build` OK; `meson test -C build --no-rebuild` **60 OK, 30 EXPECTEDFAIL** (zero regressions; same 4 pre-existing env/gate failures).
  - `./scripts/weston-gsr-prove.sh`: **`prove ec=0`**, picker up dropped from `18 s / 20,414 RPCs` → **`14 s / 17,992 RPCs`**.
  - Nested `GI_META_SMOKE=desktop-cube-swipe/ui/init` live proof (12 workspaces, `--debug` on):
    - **Desktop drag steady-state:** dropped from `~715 RPCs/frame` → **`239.1 RPCs/motion`** (**-67%**, `153.6 ms/motion` with `--debug`), `5.8 Hz` `before-update`.
    - **Overview drag steady-state:** dropped from `~840 RPCs/frame` → **`585.2 RPCs/motion`** (`3.2 Hz` `before-update`; remaining bulk is workspace indicator button churn + child-graph/transform queries).
    - Every targeted Phase 2 hotspot dropped to `~0/motion`: `get_layout_rows` (`75.2/46.8 → 0`), `St-ThemeContext.get_for_stage` + `get_scale_factor` (`67.8 → 0`), `St-Adjustment.get_value` (`47.5 → 0`), `get_translation` (`53.6/40.6 → 0`), `get_property` (`50.0/33.2 → 0`), `set_pivot_point*` (`55.8/14.6 → 0`), `Stage.get_perspective` (`14.6 → 0`), `set_opacity` (`27.6/14.0 → 1.9`).
  - **Remaining Desktop top 5 (140.2 of 239.1 RPCs = 59% of everything left):**
    1. `Clutter-Actor.get_x`: `45.8/motion` (and `get_height`: `23.3/motion` on Overview)
    2. `Clutter-Actor.get_next_sibling`: `29.3/motion`
    3. `Clutter-Actor.get_children`: `23.1/motion`
    4. `Clutter-Actor.set_child_at_index`: `21.3/motion` (`35.3/motion` on Overview)
    5. `Meta-Compositor.get_window_actors`: `20.7/motion`
    (plus `Clutter-Actor.get_first_child`: `7.1/motion` Desktop, `30.2/motion` Overview)

#### 1. `src/client/libmutter-rpc-16/overrides/WorkspaceManager.override.vala` (+ `Meta.deny` in `16` and `18`)

In `src/client/libmutter-rpc-16/Meta.deny` and `src/client/libmutter-rpc-18/Meta.deny`:

#### Add

```text
WorkspaceManager.layout_rows
WorkspaceManager.get_layout_rows
WorkspaceManager.layout_columns
WorkspaceManager.get_layout_columns
WorkspaceManager.override_workspace_layout
```

In `src/client/libmutter-rpc-16/overrides/WorkspaceManager.override.vala`:

#### Remove

```vala
		Gee.HashMap<int, Workspace>? workspaces_by_index;
		int cached_n_workspaces = -1;

		public int32 n_workspaces {
			[CCode (cname = "meta_workspace_manager_get_n_workspaces")]
			get {
				if (this.cached_n_workspaces >= 0) {
					return this.cached_n_workspaces;
				}
				var response = Gsr.Client.Rpc.call_value(
					"Meta-WorkspaceManager.get_n_workspaces", this);
				this.cached_n_workspaces = response.retval.get_int();
				return this.cached_n_workspaces;
			}
			/* Stock JS grows WorkspaceTracker._workspaces from
			 * notify::n-workspaces. A read-only property rejects that
			 * update, so remove_workspace is handed undefined. */
			set {
				this.cached_n_workspaces = value;
				this.workspaces_by_index = null;
			}
		}
```

#### Replace with

```vala
		Gee.HashMap<int, Workspace>? workspaces_by_index;
		int cached_n_workspaces = -1;
		int cached_layout_rows = -1;
		int cached_layout_columns = -1;

		public int32 n_workspaces {
			[CCode (cname = "meta_workspace_manager_get_n_workspaces")]
			get {
				if (this.cached_n_workspaces >= 0) {
					return this.cached_n_workspaces;
				}
				var response = Gsr.Client.Rpc.call_value(
					"Meta-WorkspaceManager.get_n_workspaces", this);
				this.cached_n_workspaces = response.retval.get_int();
				return this.cached_n_workspaces;
			}
			/* Stock JS grows WorkspaceTracker._workspaces from
			 * notify::n-workspaces. A read-only property rejects that
			 * update, so remove_workspace is handed undefined. */
			set {
				this.cached_n_workspaces = value;
				this.workspaces_by_index = null;
				this.cached_layout_rows = -1;
				this.cached_layout_columns = -1;
			}
		}

		public int32 layout_rows {
			[CCode (cname = "meta_workspace_manager_get_layout_rows")]
			get {
				if (this.cached_layout_rows >= 0) {
					return this.cached_layout_rows;
				}
				var response = Gsr.Client.Rpc.call_value(
					"Meta-WorkspaceManager.get_layout_rows", this);
				this.cached_layout_rows = response.retval.get_int();
				return this.cached_layout_rows;
			}
			set {
				this.cached_layout_rows = value;
			}
		}

		public int32 layout_columns {
			[CCode (cname = "meta_workspace_manager_get_layout_columns")]
			get {
				if (this.cached_layout_columns >= 0) {
					return this.cached_layout_columns;
				}
				var response = Gsr.Client.Rpc.call_value(
					"Meta-WorkspaceManager.get_layout_columns", this);
				this.cached_layout_columns = response.retval.get_int();
				return this.cached_layout_columns;
			}
			set {
				this.cached_layout_columns = value;
			}
		}

		public void override_workspace_layout(
			DisplayCorner starting_corner,
			bool vertical_layout,
			int32 n_rows,
			int32 n_columns
		) {
			this.cached_layout_rows = -1;
			this.cached_layout_columns = -1;
			Gsr.Client.Rpc.call_value(
				"Meta-WorkspaceManager.override_workspace_layout", this,
				OLLMrpc.args("ibii", (int) starting_corner, vertical_layout,
					(int) n_rows, (int) n_columns));
		}
```

#### 2. `src/client/libst-rpc-16/overrides/ThemeContext.override.vala` (+ `src/client/libst-rpc-16/St.deny`)

In `src/client/libst-rpc-16/St.deny`:

#### Add

```text
ThemeContext.scale_factor
ThemeContext.get_scale_factor
ThemeContext.set_scale_factor
```

In `src/client/libst-rpc-16/overrides/ThemeContext.override.vala`:

#### Remove

```vala
		private static Gee.HashMap<int, Theme>? themes_by_lid;

		public static ThemeContext get_for_stage(Clutter.Stage stage)
		{
			var response = Gsr.Client.Rpc.call_value(
				"St-ThemeContext.get_for_stage", null,
				OLLMrpc.args("o", stage));
			return (ThemeContext) response.retval.get_object();
		}
```

#### Replace with

```vala
		private static Gee.HashMap<int, Theme>? themes_by_lid;
		private static Gee.HashMap<uint64?, ThemeContext>? contexts_by_stage;
		private int cached_scale_factor = -1;

		public static ThemeContext get_for_stage(Clutter.Stage stage)
		{
			var stage_lid = ((OLLMrpc.Live.Interface) stage).rpc_lid;
			if (stage_lid != 0 && contexts_by_stage != null
					&& contexts_by_stage.has_key(stage_lid)) {
				return contexts_by_stage.get(stage_lid);
			}
			var response = Gsr.Client.Rpc.call_value(
				"St-ThemeContext.get_for_stage", null,
				OLLMrpc.args("o", stage));
			var ctx = (ThemeContext) response.retval.get_object();
			if (stage_lid != 0) {
				if (contexts_by_stage == null) {
					contexts_by_stage = new Gee.HashMap<uint64?, ThemeContext>(
						GLib.int64_hash, GLib.int64_equal);
				}
				contexts_by_stage.set(stage_lid, ctx);
			}
			return ctx;
		}

		public int32 scale_factor {
			[CCode (cname = "st_theme_context_get_scale_factor")]
			get {
				if (this.cached_scale_factor > 0) {
					return this.cached_scale_factor;
				}
				var response = Gsr.Client.Rpc.call_value(
					"St-ThemeContext.get_scale_factor", this);
				this.cached_scale_factor = response.retval.get_int();
				return this.cached_scale_factor;
			}
			[CCode (cname = "st_theme_context_set_scale_factor")]
			set {
				if (this.cached_scale_factor == value) {
					return;
				}
				this.cached_scale_factor = value;
				Gsr.Client.Rpc.call_value(
					"St-ThemeContext.set_scale_factor", this,
					OLLMrpc.args("i", (int) value));
			}
		}
```

#### 3. `src/client/libst-rpc-16/overrides/Adjustment.override.vala` (+ `src/client/libst-rpc-16/St.deny`)

In `src/client/libst-rpc-16/St.deny`:

#### Add

```text
Adjustment.set_values
Adjustment.clamp_page
Adjustment.lower
Adjustment.upper
Adjustment.page_size
```

In `src/client/libst-rpc-16/overrides/Adjustment.override.vala`:

#### Remove

```vala
		private double priv_value;
		private bool setting_value;

		public double @value {
			get {
				var response = Gsr.Client.Rpc.call_value(
					"St-Adjustment.get_value", this);
				return (double) response.retval.get_double();
			}
			set {
				/* Notify is applied with set_property before call_value
				 * returns. Stock clamps, so the notified double is not
				 * always the one just stored, and NaN never compares
				 * equal. Swallow that re-entry. */
				if (this.setting_value) {
					this.priv_value = value;
					return;
				}
				if (this.priv_value == value
					|| (this.priv_value != this.priv_value && value != value)) {
					return;
				}
				this.priv_value = value;
				this.setting_value = true;
				try {
					Gsr.Client.Rpc.call_value("St-Adjustment.set_value", this,
						OLLMrpc.args("d", value));
				} catch (GLib.Error e) {
					this.setting_value = false;
					GLib.warning("St-Adjustment.set_value: %s", e.message);
					return;
				}
				this.setting_value = false;
			}
		}
```

#### Replace with

```vala
		private double priv_value;
		private bool priv_value_known = false;
		private bool setting_value;
		private bool notified_in_set;

		public double @value {
			get {
				if (this.priv_value_known && this.transitions.size == 0) {
					return this.priv_value;
				}
				var response = Gsr.Client.Rpc.call_value(
					"St-Adjustment.get_value", this);
				this.priv_value = (double) response.retval.get_double();
				if (this.transitions.size == 0) {
					this.priv_value_known = true;
				}
				return this.priv_value;
			}
			set {
				/* Notify is applied with set_property before call_value
				 * returns. Stock clamps, so the notified double is not
				 * always the one just stored, and NaN never compares
				 * equal. Swallow that re-entry. */
				if (this.setting_value) {
					this.priv_value = value;
					this.notified_in_set = true;
					return;
				}
				if (this.priv_value_known && this.transitions.size == 0
					&& (this.priv_value == value
						|| (this.priv_value != this.priv_value && value != value))) {
					return;
				}
				this.priv_value = value;
				this.notified_in_set = false;
				this.setting_value = true;
				try {
					Gsr.Client.Rpc.call_value("St-Adjustment.set_value", this,
						OLLMrpc.args("d", value));
				} catch (GLib.Error e) {
					this.setting_value = false;
					this.priv_value_known = false;
					GLib.warning("St-Adjustment.set_value: %s", e.message);
					return;
				}
				this.setting_value = false;
				/* Only trust cached priv_value when notify::value delivered
				 * the clamped server truth; unsubscribed adjustments fetch
				 * once on next get_value(). */
				this.priv_value_known = this.notified_in_set
					&& this.transitions.size == 0;
			}
		}

		public double lower {
			[CCode (cname = "st_adjustment_get_lower")]
			get {
				var response = Gsr.Client.Rpc.call_value("St-Adjustment.get_lower", this);
				return (double) response.retval.get_double();
			}
			[CCode (cname = "st_adjustment_set_lower")]
			set {
				this.priv_value_known = false;
				Gsr.Client.Rpc.call_value("St-Adjustment.set_lower", this,
					OLLMrpc.args("d", value));
			}
		}

		public double upper {
			[CCode (cname = "st_adjustment_get_upper")]
			get {
				var response = Gsr.Client.Rpc.call_value("St-Adjustment.get_upper", this);
				return (double) response.retval.get_double();
			}
			[CCode (cname = "st_adjustment_set_upper")]
			set {
				this.priv_value_known = false;
				Gsr.Client.Rpc.call_value("St-Adjustment.set_upper", this,
					OLLMrpc.args("d", value));
			}
		}

		public double page_size {
			[CCode (cname = "st_adjustment_get_page_size")]
			get {
				var response = Gsr.Client.Rpc.call_value("St-Adjustment.get_page_size", this);
				return (double) response.retval.get_double();
			}
			[CCode (cname = "st_adjustment_set_page_size")]
			set {
				this.priv_value_known = false;
				Gsr.Client.Rpc.call_value("St-Adjustment.set_page_size", this,
					OLLMrpc.args("d", value));
			}
		}

		public void clamp_page(double lower, double upper)
		{
			this.priv_value_known = false;
			Gsr.Client.Rpc.call_value("St-Adjustment.clamp_page", this,
				OLLMrpc.args("dd", lower, upper));
		}

		public void set_values(
			double value,
			double lower,
			double upper,
			double step_increment,
			double page_increment,
			double page_size
		) {
			this.priv_value_known = false;
			Gsr.Client.Rpc.call_value("St-Adjustment.set_values", this,
				OLLMrpc.args("dddddd", value, lower, upper,
					step_increment, page_increment, page_size));
		}
```

And in `add_transition` (also invalidate `this.priv_value_known = false;`).

#### 4. `src/client/libmutter-clutter-rpc-16/overrides/Stage.override.vala` & `18/overrides/Stage.override.vala`

#### Remove

```vala
	[CCode (cname = "clutter_stage_get_perspective")]
	public void get_perspective(out Perspective perspective)
	{
		var response = Gsr.Client.Rpc.call_value(
			"Clutter-Stage.get_perspective", this);
		var blob = (GLib.Bytes) response.args.get(0).get_boxed();
		perspective = *((Perspective*) blob.get_data());
	}
```

#### Replace with

```vala
	private Perspective cached_perspective;
	private bool perspective_known = false;
	private bool perspective_watch_connected = false;

	[CCode (cname = "clutter_stage_get_perspective")]
	public void get_perspective(out Perspective perspective)
	{
		if (!this.perspective_watch_connected) {
			this.perspective_watch_connected = true;
			this.notify["allocation"].connect(() => {
				this.perspective_known = false;
			});
		}
		if (this.perspective_known) {
			perspective = this.cached_perspective;
			return;
		}
		var response = Gsr.Client.Rpc.call_value(
			"Clutter-Stage.get_perspective", this);
		var blob = (GLib.Bytes) response.args.get(0).get_boxed();
		this.cached_perspective = *((Perspective*) blob.get_data());
		this.perspective_known = true;
		perspective = this.cached_perspective;
	}
```

#### 5. `src/client/libmutter-clutter-rpc-16/overrides/Actor.override.vala` (+ `Clutter.deny` in `16` and `18`)

In `src/client/libmutter-clutter-rpc-16/Clutter.deny` and `src/client/libmutter-clutter-rpc-18/Clutter.deny`:

#### Add

```text
Actor.get_translation
Actor.set_translation
Actor.rotation_angle_x
Actor.rotation_angle_y
Actor.rotation_angle_z
Actor.get_rotation_angle
Actor.set_rotation_angle
Actor.pivot_point_z
Actor.get_pivot_point_z
Actor.set_pivot_point_z
Actor.opacity
Actor.get_opacity
Actor.set_opacity
Actor.clip_to_allocation
Actor.get_clip_to_allocation
Actor.set_clip_to_allocation
Actor.text_direction
Actor.get_text_direction
Actor.set_text_direction
Actor.save_easing_state
Actor.restore_easing_state
Actor.set_easing_duration
Actor.add_transition
Actor.remove_transition
Actor.remove_all_transitions
```

In `src/client/libmutter-clutter-rpc-16/overrides/Actor.override.vala`:

- Add cache fields & easing-stack helpers next to `cached_scale_x` / `cached_scale_y`:

#### Add

```vala
	uint32[] easing_durations = {};
	float cached_tx = 0.0f;
	float cached_ty = 0.0f;
	float cached_tz = 0.0f;
	bool translation_known = false;
	double cached_rx = 0.0;
	double cached_ry = 0.0;
	double cached_rz = 0.0;
	bool rx_known = false;
	bool ry_known = false;
	bool rz_known = false;
	float cached_pivot_x = 0.0f;
	float cached_pivot_y = 0.0f;
	bool pivot_known = false;
	float cached_pivot_z = 0.0f;
	bool pivot_z_known = false;
	uint32 cached_opacity = 255;
	bool opacity_known = false;
	bool cached_clip_to_allocation = false;
	bool clip_to_allocation_known = false;
	TextDirection cached_text_direction = TextDirection.default;
	bool text_direction_known = false;

	private bool is_easing()
	{
		return this.easing_durations.length > 0
			&& this.easing_durations[this.easing_durations.length - 1] > 0;
	}

	private void invalidate_animatable_caches()
	{
		this.translation_known = false;
		this.rx_known = false;
		this.ry_known = false;
		this.rz_known = false;
		this.pivot_known = false;
		this.pivot_z_known = false;
		this.opacity_known = false;
	}
```

- Replace `pivot_point` / `set_pivot_point` and `translation_x/y/z` with cached + easing-aware implementations, and add cached `pivot_point_z`, `rotation_angle_{x,y,z}`, `get_rotation_angle` / `set_rotation_angle`, `get_translation` / `set_translation`, `opacity`, `clip_to_allocation`, `text_direction`, `save_easing_state` / `set_easing_duration` / `restore_easing_state`, and `add_transition` / `remove_transition` / `remove_all_transitions` (all non-virtual, preserving exact stock C symbols and `Batch.call_value` for `opacity` during construct).

#### Remove

```vala
	public Graphene.Point pivot_point {
		get {
			var response = Gsr.Client.Rpc.call_value(
				"Clutter-Actor.get_pivot_point", this);
			var x = (float) response.args.get(0).get_float();
			var y = (float) response.args.get(1).get_float();
			Graphene.Point point = {};
			point.init(x, y);
			return point;
		}
		[CCode (cname = "gsr_clutter_actor_set_pivot_point_point")]
		set {
			this.set_pivot_point((double) value.x, (double) value.y);
		}
	}
	[CCode (cname = "clutter_actor_set_pivot_point")]
	public void set_pivot_point(double pivot_x, double pivot_y)
	{
		Gsr.Client.Rpc.call_value(
			"Clutter-Actor.set_pivot_point", this,
			OLLMrpc.args("ff", pivot_x, pivot_y));
	}
```

#### Replace with

```vala
	public Graphene.Point pivot_point {
		get {
			if (!this.pivot_known) {
				var response = Gsr.Client.Rpc.call_value(
					"Clutter-Actor.get_pivot_point", this);
				this.cached_pivot_x = (float) response.args.get(0).get_float();
				this.cached_pivot_y = (float) response.args.get(1).get_float();
				this.pivot_known = !this.is_easing();
			}
			Graphene.Point point = {};
			point.init(this.cached_pivot_x, this.cached_pivot_y);
			return point;
		}
		[CCode (cname = "gsr_clutter_actor_set_pivot_point_point")]
		set {
			this.set_pivot_point((double) value.x, (double) value.y);
		}
	}
	[CCode (cname = "clutter_actor_set_pivot_point")]
	public void set_pivot_point(double pivot_x, double pivot_y)
	{
		var px = (float) pivot_x;
		var py = (float) pivot_y;
		if (!this.is_easing() && this.pivot_known
				&& this.cached_pivot_x == px && this.cached_pivot_y == py) {
			return;
		}
		this.cached_pivot_x = px;
		this.cached_pivot_y = py;
		this.pivot_known = !this.is_easing();
		Gsr.Client.Rpc.call_value(
			"Clutter-Actor.set_pivot_point", this,
			OLLMrpc.args("ff", pivot_x, pivot_y));
	}

	public float pivot_point_z {
		[CCode (cname = "clutter_actor_get_pivot_point_z")]
		get {
			if (!this.pivot_z_known) {
				var response = Gsr.Client.Rpc.call_value(
					"Clutter-Actor.get_pivot_point_z", this);
				this.cached_pivot_z = (float) response.retval.get_float();
				this.pivot_z_known = !this.is_easing();
			}
			return this.cached_pivot_z;
		}
		[CCode (cname = "clutter_actor_set_pivot_point_z")]
		set {
			if (!this.is_easing() && this.pivot_z_known
					&& this.cached_pivot_z == value) {
				return;
			}
			this.cached_pivot_z = value;
			this.pivot_z_known = !this.is_easing();
			Gsr.Client.Rpc.call_value(
				"Clutter-Actor.set_pivot_point_z", this,
				OLLMrpc.args("f", (double) value));
		}
	}

	public uint32 opacity {
		[CCode (cname = "clutter_actor_get_opacity")]
		get {
			if (!this.opacity_known) {
				var response = Gsr.Client.Rpc.call_value(
					"Clutter-Actor.get_opacity", this);
				this.cached_opacity = (uint32) response.retval.get_uchar();
				this.opacity_known = !this.is_easing();
			}
			return this.cached_opacity;
		}
		[CCode (cname = "clutter_actor_set_opacity")]
		set {
			if (!this.is_easing() && this.opacity_known
					&& this.cached_opacity == value) {
				return;
			}
			this.cached_opacity = value;
			this.opacity_known = !this.is_easing();
			Gsr.Client.Clutter.Batch.call_value(
				"Clutter-Actor.set_opacity", this, "opacity",
				OLLMrpc.args("y", (int) value));
		}
	}

	public bool clip_to_allocation {
		[CCode (cname = "clutter_actor_get_clip_to_allocation")]
		get {
			if (!this.clip_to_allocation_known) {
				var response = Gsr.Client.Rpc.call_value(
					"Clutter-Actor.get_clip_to_allocation", this);
				this.cached_clip_to_allocation = (bool) response.retval.get_boolean();
				this.clip_to_allocation_known = true;
			}
			return this.cached_clip_to_allocation;
		}
		[CCode (cname = "clutter_actor_set_clip_to_allocation")]
		set {
			if (this.clip_to_allocation_known
					&& this.cached_clip_to_allocation == value) {
				return;
			}
			this.cached_clip_to_allocation = value;
			this.clip_to_allocation_known = true;
			Gsr.Client.Rpc.call_value(
				"Clutter-Actor.set_clip_to_allocation", this,
				OLLMrpc.args("b", value));
		}
	}

	public TextDirection text_direction {
		[CCode (cname = "clutter_actor_get_text_direction")]
		get {
			if (!this.text_direction_known) {
				var response = Gsr.Client.Rpc.call_value(
					"Clutter-Actor.get_text_direction", this);
				this.cached_text_direction = (TextDirection) response.retval.get_int();
				this.text_direction_known = true;
			}
			return this.cached_text_direction;
		}
		[CCode (cname = "clutter_actor_set_text_direction")]
		set {
			if (this.text_direction_known
					&& this.cached_text_direction == value) {
				return;
			}
			this.cached_text_direction = value;
			this.text_direction_known = (value != TextDirection.default);
			Gsr.Client.Rpc.call_value(
				"Clutter-Actor.set_text_direction", this,
				OLLMrpc.args("i", (int) value));
		}
	}

	public void save_easing_state()
	{
		uint32 dur = this.easing_durations.length == 0
			? 250u
			: this.easing_durations[this.easing_durations.length - 1];
		this.easing_durations += dur;
		Gsr.Client.Rpc.call_value("Clutter-Actor.save_easing_state", this);
	}

	public void set_easing_duration(uint32 msecs)
	{
		if (this.easing_durations.length > 0) {
			this.easing_durations[this.easing_durations.length - 1] = msecs;
		}
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_easing_duration", this,
			OLLMrpc.args("u", (uint) msecs));
	}

	public void restore_easing_state()
	{
		if (this.easing_durations.length > 0) {
			this.easing_durations.resize(this.easing_durations.length - 1);
		}
		Gsr.Client.Rpc.call_value("Clutter-Actor.restore_easing_state", this);
	}

	public void add_transition(string name, Transition transition)
	{
		this.invalidate_animatable_caches();
		Gsr.Client.Rpc.call_value("Clutter-Actor.add_transition", this,
			OLLMrpc.args("so", name, transition));
	}

	public void remove_transition(string name)
	{
		this.invalidate_animatable_caches();
		Gsr.Client.Rpc.call_value("Clutter-Actor.remove_transition", this,
			OLLMrpc.args("s", name));
	}

	public void remove_all_transitions()
	{
		this.invalidate_animatable_caches();
		Gsr.Client.Rpc.call_value("Clutter-Actor.remove_all_transitions", this);
	}
```

And replace `translation_x/y/z` with cached `get_translation` / `set_translation` + `rotation_angle_x/y/z` + `get_rotation_angle` / `set_rotation_angle`:

#### Remove

```vala
	public float translation_x {
		get {
			float tx, ty, tz;
			this.get_translation(out tx, out ty, out tz);
			return tx;
		}
		set {
			float tx, ty, tz;
			this.get_translation(out tx, out ty, out tz);
			this.set_translation(value, ty, tz);
		}
	}

	public float translation_y {
		get {
			float tx, ty, tz;
			this.get_translation(out tx, out ty, out tz);
			return ty;
		}
		set {
			float tx, ty, tz;
			this.get_translation(out tx, out ty, out tz);
			this.set_translation(tx, value, tz);
		}
	}

	public float translation_z {
		get {
			float tx, ty, tz;
			this.get_translation(out tx, out ty, out tz);
			return tz;
		}
		set {
			float tx, ty, tz;
			this.get_translation(out tx, out ty, out tz);
			this.set_translation(tx, ty, value);
		}
	}
```

#### Replace with

```vala
	public void get_translation(
		out float translate_x,
		out float translate_y,
		out float translate_z
	) {
		if (!this.translation_known) {
			var response = Gsr.Client.Rpc.call_value(
				"Clutter-Actor.get_translation", this);
			this.cached_tx = (float) response.args.get(0).get_float();
			this.cached_ty = (float) response.args.get(1).get_float();
			this.cached_tz = (float) response.args.get(2).get_float();
			this.translation_known = !this.is_easing();
		}
		translate_x = this.cached_tx;
		translate_y = this.cached_ty;
		translate_z = this.cached_tz;
	}

	public void set_translation(
		float translate_x,
		float translate_y,
		float translate_z
	) {
		if (!this.is_easing() && this.translation_known
				&& this.cached_tx == translate_x
				&& this.cached_ty == translate_y
				&& this.cached_tz == translate_z) {
			return;
		}
		this.cached_tx = translate_x;
		this.cached_ty = translate_y;
		this.cached_tz = translate_z;
		this.translation_known = !this.is_easing();
		Gsr.Client.Rpc.call_value(
			"Clutter-Actor.set_translation", this,
			OLLMrpc.args("fff",
				(double) translate_x, (double) translate_y, (double) translate_z));
	}

	public float translation_x {
		get {
			float tx, ty, tz;
			this.get_translation(out tx, out ty, out tz);
			return tx;
		}
		set {
			float tx, ty, tz;
			this.get_translation(out tx, out ty, out tz);
			this.set_translation(value, ty, tz);
		}
	}

	public float translation_y {
		get {
			float tx, ty, tz;
			this.get_translation(out tx, out ty, out tz);
			return ty;
		}
		set {
			float tx, ty, tz;
			this.get_translation(out tx, out ty, out tz);
			this.set_translation(tx, value, tz);
		}
	}

	public float translation_z {
		get {
			float tx, ty, tz;
			this.get_translation(out tx, out ty, out tz);
			return tz;
		}
		set {
			float tx, ty, tz;
			this.get_translation(out tx, out ty, out tz);
			this.set_translation(tx, ty, value);
		}
	}

	public double get_rotation_angle(RotateAxis axis)
	{
		switch (axis) {
			case RotateAxis.x_axis:
				if (this.rx_known) {
					return this.cached_rx;
				}
				break;
			case RotateAxis.y_axis:
				if (this.ry_known) {
					return this.cached_ry;
				}
				break;
			case RotateAxis.z_axis:
				if (this.rz_known) {
					return this.cached_rz;
				}
				break;
		}
		var response = Gsr.Client.Rpc.call_value(
			"Clutter-Actor.get_rotation_angle", this,
			OLLMrpc.args("i", (int) axis));
		var angle = (double) response.retval.get_double();
		switch (axis) {
			case RotateAxis.x_axis:
				this.cached_rx = angle;
				this.rx_known = !this.is_easing();
				break;
			case RotateAxis.y_axis:
				this.cached_ry = angle;
				this.ry_known = !this.is_easing();
				break;
			case RotateAxis.z_axis:
				this.cached_rz = angle;
				this.rz_known = !this.is_easing();
				break;
		}
		return angle;
	}

	public void set_rotation_angle(RotateAxis axis, double angle)
	{
		var easing = this.is_easing();
		switch (axis) {
			case RotateAxis.x_axis:
				if (!easing && this.rx_known && this.cached_rx == angle) {
					return;
				}
				this.cached_rx = angle;
				this.rx_known = !easing;
				break;
			case RotateAxis.y_axis:
				if (!easing && this.ry_known && this.cached_ry == angle) {
					return;
				}
				this.cached_ry = angle;
				this.ry_known = !easing;
				break;
			case RotateAxis.z_axis:
				if (!easing && this.rz_known && this.cached_rz == angle) {
					return;
				}
				this.cached_rz = angle;
				this.rz_known = !easing;
				break;
		}
		Gsr.Client.Rpc.call_value(
			"Clutter-Actor.set_rotation_angle", this,
			OLLMrpc.args("id", (int) axis, angle));
	}

	public double rotation_angle_x {
		[CCode (cname = "actor_get_rotation_angle_x_gprop")]
		get {
			return this.get_rotation_angle(RotateAxis.x_axis);
		}
		[CCode (cname = "actor_set_rotation_angle_x_gprop")]
		set {
			this.set_rotation_angle(RotateAxis.x_axis, value);
		}
	}

	public double rotation_angle_y {
		[CCode (cname = "actor_get_rotation_angle_y_gprop")]
		get {
			return this.get_rotation_angle(RotateAxis.y_axis);
		}
		[CCode (cname = "actor_set_rotation_angle_y_gprop")]
		set {
			this.set_rotation_angle(RotateAxis.y_axis, value);
		}
	}

	public double rotation_angle_z {
		[CCode (cname = "actor_get_rotation_angle_z_gprop")]
		get {
			return this.get_rotation_angle(RotateAxis.z_axis);
		}
		[CCode (cname = "actor_set_rotation_angle_z_gprop")]
		set {
			this.set_rotation_angle(RotateAxis.z_axis, value);
		}
	}
```

- 💩 ⏳ Only if Phase 4A + Phase 4B still leaves per-frame RPC time above ~8–10 ms: add a single GSR-owned `Gsr-Clutter-Actor.set_transforms` RPC (bitmask + values) so all dirty transforms on an actor cross the wire in one message instead of 5–6.

### Phase 4B — Turn-scoped caches for `get_window_actors`, actor geometry (`x`/`y`/`width`/`height`), and child list / `set_child_at_index` no-op elision (✅ applied & verified)

The remaining 140.2 of 239.1 Desktop RPCs/motion (59%) and ~95 Overview RPCs/motion are repeated reads of `Meta.Compositor.get_window_actors()`, `Clutter.Actor` geometry (`x`, `y`, `width`, `height`), and `Clutter.Actor` child order (`get_children`, `get_first_child`, `get_next_sibling`, plus no-op `set_child_at_index`) inside a single synchronous drag handler.

Caching them **strictly within the current main-loop turn** (`public uint64 turn = 1;` instance field on a `Gsr.Client.Rpc.Session : OLLMrpc.Client.SocketSession` subclass held in `Gsr.Client.Rpc.client`, incremented via `this.turn++` on `this.invoke`, structural/geometry `this.notification`, and a one-shot end-of-turn `GLib.Idle` armed in `call_poll`) PLUS immediate invalidation on every local mutator gives **zero cross-frame staleness risk** (even for server-mutated actors like `MetaWindowGroup` / `MetaWindowActor`). Applied with `GLib.GenericArray<Actor>` for `children_cache` (so `.get(i)` returns `unowned Actor` directly, matching stock GIR `transfer="none"` on `first_child` and `get_next_sibling`).

- ✅ **Applied & verified** (`ninja -C build` clean; `meson test -C build --no-rebuild`: **60 OK, 30 EXPECTEDFAIL** after re-running parallel-contended `blocking-void-signal` `0.02s OK`, zero regressions).
- ✅ **`./scripts/weston-gsr-prove.sh`**: `prove ec=0`, picker up in **9 s** (down from 18 s baseline / 14 s Phase 4A).
- ✅ **`GI_META_SMOKE=desktop-cube-swipe/ui/init`** steady-state drags:
  - **Desktop**: **174.2 RPCs/motion** (down from ~715 baseline / 239.1 Phase 4A — **-76%**), single `captured-event` MOTION handler down to **26.8 ms** (from **196 ms** — **7.3× faster**), `before-update` jumped **4.8 Hz → 19.6 Hz**, `Meta-Compositor.get_window_actors` dropped **20.7 → 0/motion** (1/turn total).
  - **Overview**: **392.3 RPCs/motion** (down from ~840 baseline / 585.2 Phase 4A — **-53%**), `before-update` jumped **1.9 Hz → 7.2 Hz**.

#### 1. `src/client/rpc/namespace.vala` — `Gsr.Client.Rpc.Session` subclass owning `this.turn`

No new namespace statics: `Session` subclasses `OLLMrpc.Client.SocketSession` (only assigned at `namespace.vala:193`), owns `this.turn` and `this.turn_idle` as instance fields, wires `this.invoke` and `this.notification` in `construct`, and arms the end-of-turn `GLib.Idle` in `call_poll`. Callers read `Gsr.Client.Rpc.client.turn`.

#### Remove

```vala
	public OLLMrpc.Client.SocketSession client;
	private bool connected = false;
```

#### Replace with

```vala
	public class Session : OLLMrpc.Client.SocketSession
	{
		public uint64 turn = 1;
		private uint turn_idle = 0;

		public Session(string socket_path)
		{
			base("", "", socket_path);
		}

		construct {
			this.invoke.connect((call) => {
				this.turn++;
			});
			this.notification.connect((notif) => {
				switch (notif.method) {
					case "notify::allocation":
					case "notify::width":
					case "notify::height":
					case "notify::x":
					case "notify::y":
						this.turn++;
						return;

					default:
						break;
				}
				if (!notif.method.has_prefix("notify::")) {
					this.turn++;
				}
			});
		}

		public override OLLMrpc.Response call_poll(OLLMrpc.Request request) throws GLib.Error
		{
			if (this.turn_idle != 0) {
				return base.call_poll(request);
			}
			this.turn_idle = GLib.Idle.add(() => {
				this.turn_idle = 0;
				this.turn++;
				return GLib.Source.REMOVE;
			});
			return base.call_poll(request);
		}
	}

	public Session client;
	private bool connected = false;
```

And construct `Session` in `register()`:

#### Remove

```vala
		client = new OLLMrpc.Client.SocketSession("", "", socket_path) {
			live_handles = true,
			/* OLLMrpc default is true; keep it. Never hard-disable. */
			debug = true,
		};
```

#### Replace with

```vala
		client = new Session(socket_path) {
			live_handles = true,
			/* OLLMrpc default is true; keep it. Never hard-disable. */
			debug = true,
		};
```

#### 2. `src/client/libmutter-rpc-16/overrides/Compositor.override.vala` — turn-scoped `get_window_actors`

#### Remove

```vala
		public GLib.List<WindowActor> get_window_actors()
		{
			var response = Gsr.Client.Rpc.call_value(
				"Meta-Compositor.get_window_actors", this);
			var list = new GLib.List<WindowActor>();
			var n = response.args.size;
			for (var i = 0; i + 1 < n; i += 2) {
				var actor_val = response.args.get(i);
				var win_val = response.args.get(i + 1);
				if (!actor_val.type().is_a(typeof(GLib.Object))
					|| !win_val.type().is_a(typeof(GLib.Object))) {
					continue;
				}
				var actor = actor_val.get_object() as WindowActor;
				var win = win_val.get_object() as Window;
				if (actor == null || win == null) {
					continue;
				}
				if (actor.bound_meta_window == null) {
					actor.bound_meta_window = win;
				}
				list.append(actor);
			}
			return list;
		}
```

#### Replace with

```vala
		private Gee.ArrayList<WindowActor> window_actors_cache = new Gee.ArrayList<WindowActor>();
		private uint64 window_actors_turn = 0;

		public GLib.List<WindowActor> get_window_actors()
		{
			var list = new GLib.List<WindowActor>();
			if (this.window_actors_turn == Gsr.Client.Rpc.client.turn) {
				foreach (var actor in this.window_actors_cache) {
					list.append(actor);
				}
				return list;
			}
			var response = Gsr.Client.Rpc.call_value("Meta-Compositor.get_window_actors", this);
			this.window_actors_cache.clear();
			for (var i = 0; i + 1 < response.args.size; i += 2) {
				var actor_val = response.args.get(i);
				var win_val = response.args.get(i + 1);
				if (!actor_val.type().is_a(typeof(GLib.Object))
					|| !win_val.type().is_a(typeof(GLib.Object))) {
					continue;
				}
				var actor = actor_val.get_object() as WindowActor;
				var win = win_val.get_object() as Window;
				if (actor == null || win == null) {
					continue;
				}
				if (actor.bound_meta_window == null) {
					actor.bound_meta_window = win;
				}
				this.window_actors_cache.add(actor);
				list.append(actor);
			}
			this.window_actors_turn = Gsr.Client.Rpc.client.turn;
			return list;
		}
```

#### 3. `src/client/libmutter-clutter-rpc-16/overrides/Actor.override.vala` (+ `Clutter.deny` in `16` and `18`)

In `src/client/libmutter-clutter-rpc-16/Clutter.deny` and `src/client/libmutter-clutter-rpc-18/Clutter.deny`:

#### Add

```text
Actor.x
Actor.get_x
Actor.set_x
Actor.y
Actor.get_y
Actor.set_y
Actor.width
Actor.get_width
Actor.set_width
Actor.height
Actor.get_height
Actor.set_height
Actor.set_position
Actor.set_size
Actor.get_children
Actor.first_child
Actor.get_first_child
Actor.get_next_sibling
Actor.set_child_at_index
Actor.add_child
Actor.insert_child_at_index
Actor.insert_child_above
Actor.insert_child_below
Actor.remove_child
Actor.remove_all_children
Actor.replace_child
Actor.set_child_above_sibling
Actor.set_child_below_sibling
```

In `src/client/libmutter-clutter-rpc-16/overrides/Actor.override.vala`:

#### Add (fields next to `text_direction_known`)

```vala
	float cached_x = 0.0f;
	uint64 x_turn = 0;
	float cached_y = 0.0f;
	uint64 y_turn = 0;
	float cached_width = 0.0f;
	uint64 width_turn = 0;
	float cached_height = 0.0f;
	uint64 height_turn = 0;

	Gee.ArrayList<Actor> children_cache = new Gee.ArrayList<Actor>();
	uint64 children_turn = 0;
	weak Actor? cached_parent;
	uint64 cached_parent_turn = 0;
```

#### Remove (`destroy`)

```vala
	public void destroy()
	{
		if (this.priv_destroying) {
			return;
		}
		this.priv_destroying = true;
		unowned string type_name = this.get_type().name();
		if (type_name.has_prefix("Gjs_")) {
			GLib.Signal.emit_by_name(this, "destroy");
		}
		Gsr.Client.Rpc.call_value("Clutter-Actor.destroy", this);
	}
```

#### Replace with

```vala
	public void destroy()
	{
		if (this.priv_destroying) {
			return;
		}
		this.priv_destroying = true;
		this.children_turn = 0;
		this.children_cache.clear();
		if (this.cached_parent != null) {
			this.cached_parent.children_turn = 0;
			this.cached_parent.children_cache.clear();
		}
		this.x_turn = 0;
		this.y_turn = 0;
		this.width_turn = 0;
		this.height_turn = 0;
		unowned string type_name = this.get_type().name();
		if (type_name.has_prefix("Gjs_")) {
			GLib.Signal.emit_by_name(this, "destroy");
		}
		Gsr.Client.Rpc.call_value("Clutter-Actor.destroy", this);
	}
```

#### Remove (`allocation_relay`, `allocation`, `relay_allocation`)

```vala
	public ActorBox allocation_relay {
		get {
			return this.allocation_priv;
		}
		set {
			this.allocation_priv = value;
			this.notify_property("allocation");
		}
	}
	/* Not a GIR field. valac 0.56 does not support gir_skip (Vala 0.57+). */
	// [CCode (gir_skip = true)]
	ActorBox allocation_priv = ActorBox();

	public ActorBox allocation {
		get {
			return this.allocation_priv;
		}
		[CCode (cname = "gsr_clutter_actor_note_allocation")]
		set {
			this.allocation_priv = value;
		}
	}

	[CCode (cname = "clutter_actor_set_allocation", gir_skip = true)]
	public void relay_allocation(ActorBox box)
	{
		this.allocation_priv = box;
		uint8[] data = new uint8[sizeof(ActorBox)];
		*((ActorBox*) data) = box;
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_allocation", this,
			OLLMrpc.args("ay", new GLib.Bytes(data)));
	}
```

#### Replace with

```vala
	public ActorBox allocation_relay {
		get {
			return this.allocation_priv;
		}
		set {
			this.allocation_priv = value;
			this.x_turn = 0;
			this.y_turn = 0;
			this.width_turn = 0;
			this.height_turn = 0;
			this.notify_property("allocation");
		}
	}
	/* Not a GIR field. valac 0.56 does not support gir_skip (Vala 0.57+). */
	// [CCode (gir_skip = true)]
	ActorBox allocation_priv = ActorBox();

	public ActorBox allocation {
		get {
			return this.allocation_priv;
		}
		[CCode (cname = "gsr_clutter_actor_note_allocation")]
		set {
			this.allocation_priv = value;
			this.x_turn = 0;
			this.y_turn = 0;
			this.width_turn = 0;
			this.height_turn = 0;
		}
	}

	[CCode (cname = "clutter_actor_set_allocation", gir_skip = true)]
	public void relay_allocation(ActorBox box)
	{
		this.allocation_priv = box;
		this.x_turn = 0;
		this.y_turn = 0;
		this.width_turn = 0;
		this.height_turn = 0;
		uint8[] data = new uint8[sizeof(ActorBox)];
		*((ActorBox*) data) = box;
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_allocation", this,
			OLLMrpc.args("ay", new GLib.Bytes(data)));
	}
```

#### Add (geometry properties + child-list cache + mutators)

```vala
	public float x {
		[CCode (cname = "clutter_actor_get_x")]
		get {
			if (!this.easing && this.x_turn == Gsr.Client.Rpc.client.turn) {
				return this.cached_x;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_x", this);
			this.cached_x = (float) response.retval.get_float();
			this.x_turn = this.easing ? 0 : Gsr.Client.Rpc.client.turn;
			return this.cached_x;
		}
		[CCode (cname = "clutter_actor_set_x")]
		set {
			this.cached_x = value;
			this.x_turn = this.easing ? 0 : Gsr.Client.Rpc.client.turn;
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_x", this, OLLMrpc.args("f", (double) value));
		}
	}

	public float y {
		[CCode (cname = "clutter_actor_get_y")]
		get {
			if (!this.easing && this.y_turn == Gsr.Client.Rpc.client.turn) {
				return this.cached_y;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_y", this);
			this.cached_y = (float) response.retval.get_float();
			this.y_turn = this.easing ? 0 : Gsr.Client.Rpc.client.turn;
			return this.cached_y;
		}
		[CCode (cname = "clutter_actor_set_y")]
		set {
			this.cached_y = value;
			this.y_turn = this.easing ? 0 : Gsr.Client.Rpc.client.turn;
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_y", this, OLLMrpc.args("f", (double) value));
		}
	}

	public float width {
		[CCode (cname = "clutter_actor_get_width")]
		get {
			if (!this.easing && this.width_turn == Gsr.Client.Rpc.client.turn) {
				return this.cached_width;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_width", this);
			this.cached_width = (float) response.retval.get_float();
			this.width_turn = this.easing ? 0 : Gsr.Client.Rpc.client.turn;
			return this.cached_width;
		}
		[CCode (cname = "clutter_actor_set_width")]
		set {
			this.cached_width = value;
			this.width_turn = this.easing ? 0 : Gsr.Client.Rpc.client.turn;
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_width", this, OLLMrpc.args("f", (double) value));
		}
	}

	public float height {
		[CCode (cname = "clutter_actor_get_height")]
		get {
			if (!this.easing && this.height_turn == Gsr.Client.Rpc.client.turn) {
				return this.cached_height;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_height", this);
			this.cached_height = (float) response.retval.get_float();
			this.height_turn = this.easing ? 0 : Gsr.Client.Rpc.client.turn;
			return this.cached_height;
		}
		[CCode (cname = "clutter_actor_set_height")]
		set {
			this.cached_height = value;
			this.height_turn = this.easing ? 0 : Gsr.Client.Rpc.client.turn;
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_height", this, OLLMrpc.args("f", (double) value));
		}
	}

	public void set_position(float x, float y)
	{
		this.cached_x = x;
		this.cached_y = y;
		this.x_turn = this.easing ? 0 : Gsr.Client.Rpc.client.turn;
		this.y_turn = this.x_turn;
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_position", this,
			OLLMrpc.args("ff", (double) x, (double) y));
	}

	public void set_size(float width, float height)
	{
		this.cached_width = width;
		this.cached_height = height;
		this.width_turn = this.easing ? 0 : Gsr.Client.Rpc.client.turn;
		this.height_turn = this.width_turn;
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_size", this,
			OLLMrpc.args("ff", (double) width, (double) height));
	}

	public GLib.List<Actor> get_children()
	{
		var list = new GLib.List<Actor>();
		if (this.children_turn == Gsr.Client.Rpc.client.turn) {
			foreach (var child in this.children_cache) {
				list.append(child);
			}
			return list;
		}
		var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_children", this);
		this.children_cache.clear();
		this.children_turn = Gsr.Client.Rpc.client.turn;
		if (!response.retval.type().is_a(typeof(Gee.ArrayList))) {
			return list;
		}
		foreach (var obj in (Gee.ArrayList<GLib.Object>) response.retval.get_object()) {
			var child = (Actor) obj;
			child.cached_parent = this;
			child.cached_parent_turn = Gsr.Client.Rpc.client.turn;
			this.children_cache.add(child);
			list.append(child);
		}
		return list;
	}

	public Actor? first_child {
		[CCode (cname = "clutter_actor_get_first_child")]
		get {
			if (this.children_turn == Gsr.Client.Rpc.client.turn) {
				return this.children_cache.size > 0 ? this.children_cache.get(0) : null;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_first_child", this);
			if (response.retval.type() == GLib.Type.INVALID) {
				return null;
			}
			return (Actor) response.retval.get_object();
		}
	}

	public Actor? get_next_sibling()
	{
		var idx = this.cached_parent != null
			&& this.cached_parent_turn == Gsr.Client.Rpc.client.turn
			&& this.cached_parent.children_turn == Gsr.Client.Rpc.client.turn
			? this.cached_parent.children_cache.index_of(this) : -1;
		if (idx >= 0) {
			return idx + 1 < this.cached_parent.children_cache.size
				? this.cached_parent.children_cache.get(idx + 1) : null;
		}
		var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_next_sibling", this);
		if (response.retval.type() == GLib.Type.INVALID) {
			return null;
		}
		return (Actor) response.retval.get_object();
	}

	public void set_child_at_index(Actor child, int32 index_)
	{
		if (this.children_turn != Gsr.Client.Rpc.client.turn) {
			this.children_cache.clear();
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_child_at_index", this,
				OLLMrpc.args("oi", child, (int) index_));
			return;
		}
		var target = index_ < 0 || index_ >= this.children_cache.size
			? this.children_cache.size - 1 : (int) index_;
		if (this.children_cache.size > 0 && this.children_cache.get(target) == child) {
			return;
		}
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_child_at_index", this,
			OLLMrpc.args("oi", child, (int) index_));
		if (this.children_turn != Gsr.Client.Rpc.client.turn) {
			return;
		}
		var cur = this.children_cache.index_of(child);
		if (cur < 0) {
			this.children_turn = 0;
			this.children_cache.clear();
			return;
		}
		this.children_cache.remove_at(cur);
		var ins = index_ < 0 || index_ >= this.children_cache.size
			? this.children_cache.size : (int) index_;
		this.children_cache.insert(ins, child);
	}

	public void add_child(Actor child)
	{
		this.children_turn = 0;
		this.children_cache.clear();
		Gsr.Client.Rpc.call_value("Clutter-Actor.add_child", this, OLLMrpc.args("o", child));
	}

	public void insert_child_at_index(Actor child, int32 index_)
	{
		this.children_turn = 0;
		this.children_cache.clear();
		Gsr.Client.Rpc.call_value("Clutter-Actor.insert_child_at_index", this,
			OLLMrpc.args("oi", child, (int) index_));
	}

	public void insert_child_above(Actor child, Actor? sibling)
	{
		this.children_turn = 0;
		this.children_cache.clear();
		Gsr.Client.Rpc.call_value("Clutter-Actor.insert_child_above", this,
			OLLMrpc.args("oo", child, sibling));
	}

	public void insert_child_below(Actor child, Actor? sibling)
	{
		this.children_turn = 0;
		this.children_cache.clear();
		Gsr.Client.Rpc.call_value("Clutter-Actor.insert_child_below", this,
			OLLMrpc.args("oo", child, sibling));
	}

	public void remove_child(Actor child)
	{
		this.children_turn = 0;
		this.children_cache.clear();
		child.cached_parent = null;
		child.cached_parent_turn = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.remove_child", this, OLLMrpc.args("o", child));
	}

	public void remove_all_children()
	{
		this.children_turn = 0;
		this.children_cache.clear();
		Gsr.Client.Rpc.call_value("Clutter-Actor.remove_all_children", this);
	}

	public void replace_child(Actor old_child, Actor new_child)
	{
		this.children_turn = 0;
		this.children_cache.clear();
		old_child.cached_parent = null;
		old_child.cached_parent_turn = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.replace_child", this,
			OLLMrpc.args("oo", old_child, new_child));
	}

	public void set_child_above_sibling(Actor child, Actor? sibling)
	{
		this.children_turn = 0;
		this.children_cache.clear();
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_child_above_sibling", this,
			OLLMrpc.args("oo", child, sibling));
	}

	public void set_child_below_sibling(Actor child, Actor? sibling)
	{
		this.children_turn = 0;
		this.children_cache.clear();
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_child_below_sibling", this,
			OLLMrpc.args("oo", child, sibling));
	}
```

And in `add_transition` / `remove_transition` / `remove_all_transitions`, also clear `this.x_turn = 0; this.y_turn = 0; this.width_turn = 0; this.height_turn = 0;` right next to `this.anim_known = 0;` so geometry animated via transitions never hits a stale turn cache:

#### Remove (`add_transition`, `remove_transition`, `remove_all_transitions`)

```vala
	public void add_transition(string name, Transition transition)
	{
		this.anim_known = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.add_transition", this,
			OLLMrpc.args("so", name, transition));
	}

	public void remove_transition(string name)
	{
		this.anim_known = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.remove_transition", this, OLLMrpc.args("s", name));
	}

	public void remove_all_transitions()
	{
		this.anim_known = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.remove_all_transitions", this);
	}
```

#### Replace with

```vala
	public void add_transition(string name, Transition transition)
	{
		this.anim_known = 0;
		this.x_turn = 0;
		this.y_turn = 0;
		this.width_turn = 0;
		this.height_turn = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.add_transition", this,
			OLLMrpc.args("so", name, transition));
	}

	public void remove_transition(string name)
	{
		this.anim_known = 0;
		this.x_turn = 0;
		this.y_turn = 0;
		this.width_turn = 0;
		this.height_turn = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.remove_transition", this, OLLMrpc.args("s", name));
	}

	public void remove_all_transitions()
	{
		this.anim_known = 0;
		this.x_turn = 0;
		this.y_turn = 0;
		this.width_turn = 0;
		this.height_turn = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.remove_all_transitions", this);
	}
```

## Phase 5 — Real-rate drag harness, panel `state=0` fix, and Stop A

- ✅ Added real-rate 100 Hz mid-drag scanout test (`tests/live-session/xtest-100hz-drag.c` + `tests/gjs-embed/desktop-cube-100hz-scanout/ui/init.js`). Both `overview-100hz` (`midFrames=4`, `changed_pairs=2/3`, `total03=200494`) and `desktop-100hz` (`midFrames=6`, `changed_pairs=2/3`, `total03=384809`) pass within the stock 35 s nested Weston prove timeout.
- ✅ Root-caused `desktop-cube-swipe/ui/init` `miss panel-swipe` (`state=0`): under nested X11 inside Weston, `notify_absolute_motion` uses X11 root coords while Mutter's stage window is offset (`+38,+59`), so hardcoded `y=10` landed above Mutter's window. Calibrated root-vs-stage origin and empty panel pixel in `tests/gjs-embed/desktop-cube-swipe/ui/init.js`; also caught and fixed a real `St.Adjustment:value` bug (`[CCode (notify = false)]` / `G_PARAM_EXPLICIT_NOTIFY` in `Adjustment.override.vala`) where same-value writes (`DragGesture.js` `this.pitch = 0`) fired spurious `notify::value` → `queue_relayout()` → `WorkspacesDisplay.width == 0` (`dist=0` → `ws=11`). Overview swipe now steps cleanly `ws=0 → ws=1`.
- ✅ Replaced `Gsr.Client.Rpc.Session` / `client.turn` with per-instance invalidation (`Session.vala` deleted; `namespace.vala` back on stock `OLLMrpc.Client.SocketSession`; `Compositor.get_window_actors` invalidated via `display` `window-created`/`restacked` + `window_group` `child-added`/`child-removed`; `Actor` child list via `child-added`/`child-removed` + local mutators; `Actor` geometry via per-instance `GLib.Idle` + `allocation`/`queue_relayout`/transitions).
- 🔷 ⏳ Stop A (only completion bar): Alan logs into the graphical `gsr` session after install, drags with his real pan input on desktop/panel/overview, and confirms the 3D cube tracks smoothly mid-drag.

## LLM notes

- 🚫 Do not touch gnome-shell JavaScript, Desktop Cube extension code, or `GI_RPC_JS_OVERRIDE_DIR`; all fixes stay at the RPC boundary.
- 🚫 Do not revert the `OLLMrpc.Client.SocketSession` migration or `libocrpc-packaged-only` scripts/gates that landed in commit `7bf0faa8`.
- 🚫 Do not `meson install` onto `/usr` or restart the live session without an explicit ask.

## LLM efforts

- 2026-12-24. Created from analysis of archived `2026-11-14-desktop-cube-swipe-drag.md` and `2026-12-11-workspace-cube-transform-rpc-flood.md`. Phase 1 cleanup fences proposed; awaiting approval before modifying `src/`.
- 2026-12-24. **Phase 1 applied** per fences: construct-only `Batch.vala`; removed runtime deferral, `Batch.notify_ready` / `Context.override` client hook, `Application` `js_context`/`replace_alt_f2` boot path (inline `restart.js` again); removed synthetic relay state; restored generated `set_translation`/`set_rotation_angle`; deleted `transform-property-batch-gate*`, `gsr-client-application.{h,vapi}`; dropped client `export_dynamic`. `meson setup build --reconfigure` + `ninja -C build` OK. `meson test -C build --no-rebuild`: Ok 59, Expected Fail 29, **Fail 4** (`gsr-installed-ocrpc`, `live-interface-gir-gate` SIGSEGV, `class-struct-offset-gate`, `later-callback-nested-add` SIGSEGV) — unchanged environment/gate issues, not introduced by Phase 1. **Stop A** still open.
- 2026-12-24. **Phase 2 baseline recorded** from nested `GI_META_SMOKE=desktop-cube-swipe/ui/init` (12 workspaces, 33 Hz drag, after adding missing `OLLMrpc.rpc_register()` to standalone `SocketSession` clients). Per-RPC RTT p50 = `253 µs`; `SocketSession.debug = true` overhead < 0.8% (negligible). Steady-state MOTION handlers: Overview **529 RPCs / 138 ms p50** (+ 311 RPCs / 96 ms layout), Desktop **740 RPCs / 196 ms p50** (+ 64 RPCs / 25 ms layout); **65% READs** + **~15–20% unchanged no-op WRITEs**. Mid-drag `before-update` rate: **1.9 Hz** overview / **4.8 Hz** desktop vs. **24–40 Hz** post-release. Big Phase 4 finding: non-transform getters (`get_layout_rows`, `St-Adjustment.get_value`, `St-ThemeContext.get_for_stage`/`get_scale_factor`, `get_x`/`get_height`/`get_text_direction`, child-graph getters) dwarf transform getters (~45–50% vs. ~15%). Ready for Phase 3.
- 2026-12-24. **Phase 3 gate (`tests/call-sync-repro/motion-coalesce-gate.vala`) & proposal ready**: Vala headless-Mutter gate proves `Clutter.vala`'s `do ... while (flush_again)` on every event starves 100 Hz drags (`fed=40 delivered=40 mid_drag_frames=2 angle=0.0->2.0`, `motion-coalesce-current` `EXPECTEDFAIL`). Also proved returning `CLUTTER_EVENT_STOP` on `MOTION` from `Clutter.Event.add_filter` cancels `Clutter.ClickAction` (`clutter_click_action_release` outside `current_event`), AND that Mutter already compresses queued `MOTION` events and yields to `ClutterFrameClock` natively once the filter only flushes on `LEAVE` (`motion-coalesce-fixed` `OK`: `delivered=17 mid_drag_frames=17 angle=0.0->78.0`; stress `80 ms`: `delivered=9 frames=9`; stress `150 ms`: `delivered=5 frames=6`; `dnd_cancel=1(cur=1,type=3)` across all). Proposed 2 small hunks for `src/server/libmutter-clutter-18/Clutter.vala`; awaiting review.
- 2026-12-24. **Phase 3 applied & verified**: Applied approved `LEAVE`-only flush in `src/server/libmutter-clutter-18/Clutter.vala`. `ninja -C build` OK; `motion-coalesce-current` (`EXPECTEDFAIL`) + `motion-coalesce-fixed` (`OK`). Nested `desktop-cube-swipe/ui/init` live proof shows Mutter compressing 14 drag steps to 7 (overview) / 9 (desktop) with **`1 before-update` paint between every steady-state `MOTION`** and exact final coords delivered before release. `./scripts/weston-gsr-prove.sh` passed (`prove ec=0`, picker up in 18 s). Ready for Phase 4.
- 2026-12-24. **Phase 4A applied & verified**: Applied approved scalar/struct getter caches and easing-aware no-op write elision across `WorkspaceManager`, `ThemeContext`, `Adjustment`, `Stage` (16 & 18), and `Actor`. `ninja -C build` OK; `meson test` **60 OK, 30 EXPECTEDFAIL** (zero regressions). `./scripts/weston-gsr-prove.sh`: `prove ec=0`, picker up dropped `18 s / 20,414 RPCs → 14 s / 17,992 RPCs`. Nested `desktop-cube-swipe/ui/init`: Desktop steady-state dropped `~715 → 239.1 RPCs/motion` (**-67%**), Overview `~840 → 585.2 RPCs/motion`; all targeted Phase 2 getters hit `~0/motion`. Proposed **Phase 4B** turn-scoped caches for the remaining 59% on Desktop (`get_window_actors`, `x/y/width/height`, `get_children`/`first_child`/`get_next_sibling`/`set_child_at_index`); awaiting review.
- 2026-12-24. **Phase 4B applied & verified**: Cleaned up Phase 4A + 4B against `docs/coding-standards.md` (moved `turn`/`turn_idle` onto `Gsr.Client.Rpc.Session : OLLMrpc.Client.SocketSession`, non-nullable `GLib.GenericArray<Actor>` for `children_cache` matching GIR `transfer="none"` on `first_child`/`get_next_sibling`, early returns everywhere). `ninja -C build` OK; `meson test` **60 OK, 30 EXPECTEDFAIL** (zero regressions). `./scripts/weston-gsr-prove.sh`: `prove ec=0`, picker up dropped **`14 s → 9 s`**. Nested `desktop-cube-swipe/ui/init`: Desktop steady-state dropped **`239.1 → 174.2 RPCs/motion` (-76% vs. baseline)** with single MOTION handler **`26.8 ms`** (vs. `196 ms` baseline, **7.3× faster**) and `before-update` **`19.6 Hz`** (vs. `4.8 Hz`); Overview dropped **`585.2 → 392.3 RPCs/motion` (-53%)**, `before-update` **`7.2 Hz`** (vs. `1.9 Hz`). Moving to Phase 5 (`panel-swipe` `state=0` root cause + 100 Hz mid-drag scanout test).
- 2026-12-25. **Phase 5 verified & `Session`/`client.turn` removed**: Deleted `src/client/rpc/Session.vala` and reverted `namespace.vala` to plain `OLLMrpc.Client.SocketSession`. Moved all three caches to per-instance invalidation (`Compositor.override.vala`: `window-created`/`restacked`/`child-added`/`child-removed`; `Actor.override.vala`: `child-added`/`child-removed` for children, per-instance `GLib.Idle` + `allocation`/`queue_relayout`/transitions for geometry, early returns throughout). Verified `ninja -C build` OK; `GI_META_SMOKE=desktop-cube-100hz-scanout/ui/init ./scripts/weston-gsr-prove.sh` **`ok`** inside stock 35 s timeout (`overview-100hz`: `midFrames=4`, `changed_pairs=2/3`, `total03=200494`; `desktop-100hz`: `midFrames=6`, `changed_pairs=2/3`, `total03=384809`); `desktop-cube-swipe/ui/init` overview swipe cleanly steps `ws=0 → ws=1` (fixing `St.Adjustment` `EXPLICIT_NOTIFY` `dist=0` jump to `ws=11`); stock `./scripts/weston-gsr-prove.sh` picker up (`16s`); `motion-coalesce-fixed`, `signal-reentrancy-clutter-drag-leave`, `signal-reentrancy-clutter-event-frame-order`, `notify-proxy-setter-echo-gate` all PASS (`motion-coalesce-current` `EXPECTEDFAIL`). Only **Stop A** (Alan's live graphical session test after install) remains open.
