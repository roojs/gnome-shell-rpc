		/**
		 * Client-owned transitions for workspaces adjustment. Other scalar
		 * props RPC via generated get/set. {@code value} is owned here:
		 * stock {@code st_adjustment_set_value} returns when
		 * {@code priv->value} already matches, so it does not notify.
		 * libocrpc applies that notify with {@code set_property}. Lease
		 * minted here ({@code Adjustment.new} denied — GIR ctor needs actor
		 * + six doubles, lease construct would call {@code .new} with no
		 * args).
		 *
		 * Stock implements {@link Clutter.Animatable} (typelib from distro
		 * GIR); generator emits it via {@code Adjustment.implements=…}.
		 * Animatable defaults match clutter’s GObject property path; only
		 * {@code get_actor} is St-specific. {@code add_transition} must
		 * {@code animatable} + {@code start} like
		 * {@code st_adjustment_add_transition}.
		 */
		private Gee.HashMap<string, Clutter.Transition> transitions {
			get; default = new Gee.HashMap<string, Clutter.Transition>();
		}

		private double priv_value;
		private bool priv_value_known = false;
		private bool setting_value;
		private bool notified_in_set;

		[CCode (notify = false)]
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
				var same = this.priv_value == value
					|| (this.priv_value != this.priv_value && value != value);
				if (this.priv_value_known && this.transitions.size == 0 && same) {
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
					GLib.warning("failed to set value: %s", e.message);
					return;
				}
				this.setting_value = false;
				/* Only trust cached priv_value when notify::value
				 * delivered the clamped server truth; unsubscribed
				 * adjustments fetch once on next get_value(). */
				this.priv_value_known = this.notified_in_set && this.transitions.size == 0;
				if (this.notified_in_set || !same) {
					this.notify_property("value");
				}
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
			this.notified_in_set = false;
			this.setting_value = true;
			try {
				Gsr.Client.Rpc.call_value("St-Adjustment.clamp_page", this,
					OLLMrpc.args("dd", lower, upper));
			} catch (GLib.Error e) {
				this.setting_value = false;
				GLib.warning("failed to clamp page: %s", e.message);
				return;
			}
			this.setting_value = false;
			if (this.notified_in_set) {
				this.priv_value_known = this.transitions.size == 0;
				this.notify_property("value");
			}
		}

		public void set_values(
			double value, double lower, double upper,
			double step_increment, double page_increment, double page_size
		) {
			this.priv_value_known = false;
			this.notified_in_set = false;
			this.setting_value = true;
			try {
				Gsr.Client.Rpc.call_value("St-Adjustment.set_values", this,
					OLLMrpc.args("dddddd", value, lower, upper,
						step_increment, page_increment, page_size));
			} catch (GLib.Error e) {
				this.setting_value = false;
				GLib.warning("failed to set values: %s", e.message);
				return;
			}
			this.setting_value = false;
			if (this.notified_in_set) {
				this.priv_value_known = this.transitions.size == 0;
				this.notify_property("value");
			}
		}

		construct {
			if (this.rpc_lid != 0) {
				return;
			}
			var response = Gsr.Client.Rpc.call_value(
				"St-Adjustment.new",
				null,
				OLLMrpc.args("odddddd",
					null, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0));
			this.rpc_lid =
				(response.retval.get_object() as OLLMrpc.Live.Interface).rpc_lid;
		}

		public Adjustment()
		{
			Object();
		}

		public GLib.ParamSpec? find_property(string property_name)
		{
			return ((GLib.Object) this).get_class().find_property(property_name);
		}

		public void get_initial_state(string property_name, GLib.Value value)
		{
			GLib.Value tmp = value;
			this.get_property(property_name, ref tmp);
			value = tmp;
		}

		public void set_final_state(string property_name, GLib.Value value)
		{
			this.set_property(property_name, value);
		}

		public bool interpolate_value(
			string property_name,
			Clutter.Interval interval,
			double progress,
			out GLib.Value value
		) {
			return interval.compute_value(progress, out value);
		}

		public Clutter.Actor? get_actor()
		{
			return this.actor;
		}

		/**
		 * {@code peek_initial_value} reads the client mirror. Clutter
		 * fills the server interval inside {@code start}, which does not
		 * update that mirror. Snapshot the property before {@code start}.
		 */
		void mirror_transition_initial(Clutter.Transition transition)
		{
			var prop_transition = transition as Clutter.PropertyTransition;
			if (prop_transition == null) {
				return;
			}
			var prop = prop_transition.property_name;
			if (prop == "") {
				return;
			}
			var pspec = this.find_property(prop);
			if (pspec == null) {
				return;
			}
			var interval = transition.interval;
			if (interval == null) {
				return;
			}
			var current = GLib.Value(pspec.value_type);
			this.get_property(pspec.name, ref current);
			interval.mirror_value(true, current);
		}

		public void add_transition(string name, Clutter.Transition transition)
		{
			if (this.transitions.has_key(name)) {
				GLib.warning(
					"A transition with name '%s' already exists for adjustment",
					name);
				return;
			}
			transition.animatable = this;
			this.mirror_transition_initial(transition);
			this.priv_value_known = false;
			this.transitions.set(name, transition);
			ulong stopped_id = 0;
			stopped_id = transition.signal_stopped.connect((t, finished) => {
				if (transition.remove_on_complete) {
					this.transitions.unset(name);
				}
				if (stopped_id != 0) {
					transition.disconnect(stopped_id);
					stopped_id = 0;
				}
			});
			transition.start();
		}

		[CCode (cname = "st_adjustment_get_transition")]
		public Clutter.Transition? get_transition(string name)
		{
			return this.transitions.get(name);
		}

		public void remove_transition(string name)
		{
			Clutter.Transition? t = this.transitions.get(name);
			if (t != null) {
				t.stop();
			}
			this.transitions.unset(name);
		}
