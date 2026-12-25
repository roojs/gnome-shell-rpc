		/**
		 * Stock {@code meta_compositor_get_window_actors}. Each arg
		 * pair is the actor object, then its window object. Decode
		 * reuses a proxy already stored for that lease. An actor
		 * with no window is left out of the list.
		 */
		private Gee.ArrayList<WindowActor> window_actors_cache {
			get; default = new Gee.ArrayList<WindowActor>();
		}
		private bool window_actors_known = false;
		private bool window_actors_wired = false;

		public GLib.List<WindowActor> get_window_actors()
		{
			var list = new GLib.List<WindowActor>();
			if (this.window_actors_known) {
				foreach (var actor in this.window_actors_cache) {
					list.append(actor);
				}
				return list;
			}
			if (!this.window_actors_wired) {
				this.window_actors_wired = true;
				var disp = this.display;
				if (disp != null) {
					Gsr.Client.Rpc.ensure_signal_subscribe(disp, "window-created");
					Gsr.Client.Rpc.ensure_signal_subscribe(disp, "restacked");
					disp.signal_window_created.connect(() => {
						this.window_actors_known = false;
					});
					disp.signal_restacked.connect(() => {
						this.window_actors_known = false;
					});
				}
				var group = this.get_window_group();
				if (group != null) {
					Gsr.Client.Rpc.ensure_signal_subscribe(group, "child-added");
					Gsr.Client.Rpc.ensure_signal_subscribe(group, "child-removed");
					group.signal_child_added.connect(() => {
						this.window_actors_known = false;
					});
					group.signal_child_removed.connect(() => {
						this.window_actors_known = false;
					});
				}
			}
			var response = Gsr.Client.Rpc.call_value(
				"Meta-Compositor.get_window_actors", this);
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
			this.window_actors_known = true;
			return list;
		}
