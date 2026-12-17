namespace Gsr.Client.Clutter
{
	public class Batch
	{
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
	}
}