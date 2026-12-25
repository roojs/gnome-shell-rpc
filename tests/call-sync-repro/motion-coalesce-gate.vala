/**
 * 100 Hz drag motion starvation and coalescing gate (headless Mutter).
 *
 * Models {@code Gsr.Server.Clutter.Clutter}'s event filter under a
 * 100 Hz (10 ms) pointer drag where each delivered MOTION blocks the
 * main thread for 25 ms waiting on gsr-client.
 *
 * Modes:
 *   current — verbatim Clutter.vala filter ({@code flush_again} loop).
 *             Expect FAIL: starves stage paints mid-drag.
 *   fixed   — flush queued stage events only on {@code LEAVE} (dnd.js)
 *             so Mutter keeps motion compression and frame-clock yield.
 *             Expect PASS: mid_drag_frames >= 3, cube angle advances,
 *             final motion delivered before release, press/release
 *             intact, and dnd.js long-press cancel still gets MOTION.
 *
 *   ninja -C build tests/call-sync-repro/motion-coalesce-gate
 *   timeout 20 ./build/tests/call-sync-repro/motion-coalesce-gate fixed
 */
namespace MotionCoalesceGate
{
	class GatePlugin : Meta.Plugin
	{
	}

	[CCode (cname = "clutter_event_copy", cheader_filename = "clutter/clutter.h")]
	private static extern Clutter.Event clutter_event_copy(Clutter.Event event);

	[CCode (cname = "_clutter_stage_process_queued_events", cheader_filename = "gsr-clutter-event-key.h")]
	private static extern void _clutter_stage_process_queued_events(Clutter.Stage stage);

	class Runner : GLib.Object
	{
		private bool mode_fixed;
		private int block_ms;

		/* Filter state mirroring Gsr.Server.Clutter.Clutter */
		private int queued_flush_depth = 0;
		private bool flush_again = false;
		private Clutter.Stage? flush_stage = null;
		private Clutter.Event? open_event = null;

		/* Fixed-mode state: flush queued events only on LEAVE. */
		private bool flushing_leave = false;

		/* Drag test state */
		private Clutter.Stage stage;
		private Clutter.Actor cube_actor;
		private Clutter.VirtualInputDevice virt_pointer;
		private GLib.MainLoop drag_loop;
		private bool drag_active = false;
		private int total_motions_fed = 0;
		private int motions_delivered_mid_drag = 0;
		private int mid_drag_frames = 0;
		private int post_release_frames = 0;
		private int press_delivered = 0;
		private int release_delivered = 0;
		private float last_delivered_x = 0.0f;
		private double first_mid_angle = -1.0;
		private double last_mid_angle = -1.0;

		/* dnd.js long-press cancel state */
		private bool dnd_phase = false;
		private int cancel_count = 0;
		private bool cancel_current = false;
		private int cancel_type = -1;

		public Runner(bool mode_fixed, int block_ms)
		{
			this.mode_fixed = mode_fixed;
			this.block_ms = block_ms;
		}

		private bool filter_current(Clutter.Event event, Clutter.Actor? event_actor)
		{
			if (Clutter.get_current_event() == null) {
				this.open_event = clutter_event_copy(event);
			}
			if (event_actor != null) {
				var st = event_actor.get_stage();
				if (st != null) {
					this.flush_stage = (Clutter.Stage) st;
				}
			}
			if (this.flush_stage == null) {
				return false;
			}
			if (this.queued_flush_depth > 0) {
				this.flush_again = true;
				return false;
			}
			do {
				this.flush_again = false;
				this.queued_flush_depth++;
				_clutter_stage_process_queued_events(this.flush_stage);
				this.queued_flush_depth--;
			} while (this.flush_again);
			return false;
		}

		private bool filter_fixed(Clutter.Event event, Clutter.Actor? event_actor)
		{
			if (Clutter.get_current_event() == null) {
				this.open_event = clutter_event_copy(event);
			}
			if (event_actor != null) {
				var st = event_actor.get_stage() as Clutter.Stage;
				if (st != null) {
					this.flush_stage = st;
				}
			}
			if (this.flush_stage == null) {
				return false;
			}

			var et = event.get_type();
			if (et == Clutter.EventType.LEAVE && !this.flushing_leave) {
				this.flushing_leave = true;
				_clutter_stage_process_queued_events(this.flush_stage);
				this.flushing_leave = false;
			}
			return false;
		}

		private void pump(int ms)
		{
			var loop = new GLib.MainLoop();
			GLib.Timeout.add(ms, () => {
				loop.quit();
				return GLib.Source.REMOVE;
			});
			loop.run();
		}

		public int run()
		{
			string[] raw_args = {
				"motion-coalesce-gate",
				"--headless",
				"--no-x11",
				"--virtual-monitor",
				"800x600",
			};
			unowned string[] argv = raw_args;
			var context = new Meta.Context("motion-coalesce-gate");
			context.set_plugin_gtype(typeof(GatePlugin));
			try {
				if (!context.configure(ref argv)
						|| !context.setup()
						|| !context.start()) {
					stderr.printf("FAIL motion-coalesce-gate: setup failed\n");
					return 1;
				}
			} catch (GLib.Error e) {
				stderr.printf("FAIL motion-coalesce-gate: setup %s\n", e.message);
				return 1;
			}

			var backend = context.get_backend();
			this.stage = (Clutter.Stage) backend.get_stage();
			var seat = Clutter.get_default_backend().get_default_seat();

			this.cube_actor = new Clutter.Actor();
			this.cube_actor.set_reactive(true);
			this.cube_actor.set_position(0, 0);
			this.cube_actor.set_size(800, 600);
			this.stage.add_child(this.cube_actor);

			var dnd_child = new Clutter.Actor();
			dnd_child.set_reactive(true);
			dnd_child.set_position(100, 100);
			dnd_child.set_size(200, 120);
			this.stage.add_child(dnd_child);

			var click_action = new Clutter.ClickAction();
			dnd_child.add_action(click_action);
			click_action.long_press.connect((action, actor, state) => {
				if (state != Clutter.LongPressState.CANCEL) {
					return true;
				}
				this.cancel_count++;
				unowned var cur = Clutter.get_current_event();
				unowned var ev = cur != null ? cur : this.open_event;
				this.cancel_current = ev != null;
				this.cancel_type = ev == null ? -1 : (int) ev.get_type();
				return true;
			});

			this.drag_loop = new GLib.MainLoop();

			this.stage.captured_event.connect((actor, event) => {
				if (this.dnd_phase) {
					return false;
				}
				var et = event.get_type();
				var x = 0.0f;
				var y = 0.0f;
				event.get_coords(out x, out y);
				if (et == Clutter.EventType.BUTTON_PRESS) {
					this.press_delivered++;
				} else if (et == Clutter.EventType.BUTTON_RELEASE) {
					this.release_delivered++;
					this.drag_active = false;
					GLib.Timeout.add(120, () => {
						this.drag_loop.quit();
						return GLib.Source.REMOVE;
					});
				} else if (et == Clutter.EventType.MOTION && this.drag_active) {
					this.motions_delivered_mid_drag++;
					this.last_delivered_x = x;
					/* Simulate gsr-client sync RPC blocking server
					 * main thread (Connection.emit_wait_poll). */
					GLib.Thread.usleep((ulong) this.block_ms * 1000);
					var angle = (double) (x - 100.0f) * 0.2;
					this.cube_actor.set_rotation_angle(
						Clutter.RotateAxis.Y_AXIS, angle);
					this.stage.schedule_update();
				}
				return false;
			});

			this.stage.before_update.connect((st, view, frame) => {
				if (this.dnd_phase) {
					return;
				}
				if (this.drag_active) {
					var angle = this.cube_actor.get_rotation_angle(
						Clutter.RotateAxis.Y_AXIS);
					this.mid_drag_frames++;
					if (this.first_mid_angle < 0.0) {
						this.first_mid_angle = angle;
					}
					this.last_mid_angle = angle;
				} else if (this.release_delivered > 0) {
					this.post_release_frames++;
				}
			});

			this.stage.show();
			this.cube_actor.show();
			dnd_child.show();

			Clutter.Event.add_filter(null, (event, event_actor) => {
				if (this.mode_fixed) {
					return this.filter_fixed(event, event_actor);
				}
				return this.filter_current(event, event_actor);
			});

			this.pump(150);

			this.virt_pointer = seat.create_virtual_device(
				Clutter.InputDeviceType.POINTER_DEVICE);

			/* === Phase A: 100 Hz drag starvation test === */
			this.virt_pointer.notify_absolute_motion(
				GLib.get_monotonic_time(), 100.0f, 300.0f);
			this.pump(50);

			this.drag_active = true;
			this.virt_pointer.notify_button(
				GLib.get_monotonic_time(),
				1u,
				Clutter.ButtonState.PRESSED);
			this.pump(40);

			var max_steps = this.block_ms > 40 ? 60 : 40;
			var safety_id = GLib.Timeout.add(10000, () => {
				this.drag_loop.quit();
				return GLib.Source.REMOVE;
			});
			var feed_thread = new GLib.Thread<void*>("feed-100hz", () => {
				for (var step = 1; step <= max_steps; step++) {
					var x = 100.0f + (float) step * 10.0f;
					GLib.Thread.usleep(10000);
					this.virt_pointer.notify_absolute_motion(
						GLib.get_monotonic_time(), x, 300.0f);
					GLib.AtomicInt.inc(ref this.total_motions_fed);
				}
				GLib.Thread.usleep(10000);
				this.virt_pointer.notify_button(
					GLib.get_monotonic_time(),
					1u,
					Clutter.ButtonState.RELEASED);
				return null;
			});
			this.drag_loop.run();
			feed_thread.join();
			GLib.Source.remove(safety_id);

			var expected_final_x = 100.0f + (float) max_steps * 10.0f;

			/* Phase B: dnd.js batched long-press cancel invariant. */
			this.dnd_phase = true;
			this.virt_pointer.notify_absolute_motion(
				GLib.get_monotonic_time(), 150.0f, 140.0f);
			this.pump(50);
			this.virt_pointer.notify_button(
				GLib.get_monotonic_time(),
				1u,
				Clutter.ButtonState.PRESSED);
			this.pump(50);
			for (var i = 1; i <= 4; i++) {
				this.virt_pointer.notify_absolute_motion(
					GLib.get_monotonic_time(),
					150.0f + (float) (i * 10),
					140.0f);
			}
			this.virt_pointer.notify_absolute_motion(
				GLib.get_monotonic_time(), 400.0f, 140.0f);
			this.pump(100);
			this.virt_pointer.notify_button(
				GLib.get_monotonic_time(),
				1u,
				Clutter.ButtonState.RELEASED);
			this.pump(50);

			var passed = this.mid_drag_frames >= 3
				&& this.last_mid_angle > this.first_mid_angle + 1.0
				&& Math.fabs(this.last_delivered_x - expected_final_x) < 1.0
				&& this.press_delivered >= 1
				&& this.release_delivered >= 1
				&& this.cancel_count >= 1
				&& this.cancel_current
				&& this.cancel_type == (int) Clutter.EventType.MOTION;

			stderr.printf(
				"%s motion-coalesce-gate(%s): fed=%d delivered=%d mid_drag_frames=%d "
				+ "post_frames=%d angle=%.1f->%.1f last_x=%.0f/%.0f "
				+ "press=%d release=%d dnd_cancel=%d(cur=%d,type=%d)\n",
				passed ? "PASS" : "FAIL",
				this.mode_fixed ? "fixed" : "current",
				this.total_motions_fed,
				this.motions_delivered_mid_drag,
				this.mid_drag_frames,
				this.post_release_frames,
				this.first_mid_angle,
				this.last_mid_angle,
				this.last_delivered_x,
				expected_final_x,
				this.press_delivered,
				this.release_delivered,
				this.cancel_count,
				this.cancel_current ? 1 : 0,
				this.cancel_type
			);

			return passed ? 0 : 1;
		}
	}

	public static int main(string[] args)
	{
		if (args.length < 2 || (args[1] != "current" && args[1] != "fixed")) {
			stderr.printf("usage: %s <current|fixed> [block_ms]\n", args[0]);
			return 2;
		}
		var block_ms = args.length >= 3 ? int.parse(args[2]) : 25;
		if (block_ms < 1) {
			block_ms = 25;
		}
		var runner = new Runner(args[1] == "fixed", block_ms);
		return runner.run();
	}
}
