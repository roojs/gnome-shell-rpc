		/**
		 * Client-owned themes keyed by ThemeContext lease.
		 *
		 * {@code get_for_stage} re-decodes a live handle into a **new** proxy
		 * each time ({@code parse_object} does not reuse {@code proxies}), so
		 * a per-instance field would reset to null after {@code loadTheme()}.
		 */
		private static Gee.HashMap<int, Theme>? themes_by_lid;
		private static Gee.HashMap<int, ThemeContext>? contexts_by_stage;
		private int cached_scale_factor = -1;

		public static ThemeContext get_for_stage(Clutter.Stage stage)
		{
			var stage_lid = (int) ((OLLMrpc.Live.Interface) stage).rpc_lid;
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
					contexts_by_stage = new Gee.HashMap<int, ThemeContext>();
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
				var response = Gsr.Client.Rpc.call_value("St-ThemeContext.get_scale_factor", this);
				this.cached_scale_factor = response.retval.get_int();
				return this.cached_scale_factor;
			}
			[CCode (cname = "st_theme_context_set_scale_factor")]
			set {
				if (this.cached_scale_factor == value) {
					return;
				}
				this.cached_scale_factor = value;
				Gsr.Client.Rpc.call_value("St-ThemeContext.set_scale_factor", this,
					OLLMrpc.args("i", (int) value));
			}
		}

		/**
		 * Client-owned {@link Theme} for {@code loadTheme()} — not on RPC wire.
		 */
		public Theme? get_theme()
		{
			if (this.rpc_lid == 0 || themes_by_lid == null) {
				return null;
			}
			return themes_by_lid.get((int) this.rpc_lid);
		}

		public void set_theme(Theme theme)
		{
			if (this.rpc_lid == 0) {
				GLib.warning("St.ThemeContext.set_theme: no rpc_lid");
				return;
			}
			if (themes_by_lid == null) {
				themes_by_lid = new Gee.HashMap<int, Theme>();
			}
			themes_by_lid.set((int) this.rpc_lid, theme);
			string application_uri;
			string theme_uri;
			string default_uri;
			theme.construct_uris(out application_uri, out theme_uri, out default_uri);
			Gsr.Client.Rpc.call_value("Gsr-St-ThemeContext.set_theme", this,
				OLLMrpc.args("sssas",
					application_uri, theme_uri,
					default_uri, theme.stylesheet_uris()));
			this.signal_changed();
		}
