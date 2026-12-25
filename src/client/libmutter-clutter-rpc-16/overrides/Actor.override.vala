	/**
	 * Content = actor paint delegate. RPC when the Content has a lease
	 * (e.g. {@link Meta.BackgroundContent}); client-only Content (no
	 * {@code rpc_lid}) stays attached locally for GJS identity only.
	 */
	private Content? priv_content;

	public Content? content {
		get {
			if (this.priv_content != null) {
				return this.priv_content;
			}
			var response = Gsr.Client.Rpc.call_value(
				"Clutter-Actor.get_content", this);
			if (response.retval.type() == GLib.Type.INVALID
					|| response.retval.get_object() == null) {
				return null;
			}
			return (Content) response.retval.get_object();
		}
		set {
			this.priv_content = value;
			if (value == null) {
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_content", this,
					OLLMrpc.args("o", null));
				return;
			}
			var handle = value as OLLMrpc.Live.Interface;
			if (handle != null && handle.rpc_lid != 0) {
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_content", this,
					OLLMrpc.args("o", value));
			}
		}
	}

	/**
	 * Local {@code new} calls the chain. That calls
	 * {@link rpc_construct}, which still holds the lease switch.
	 * Wire import already has {@code rpc_lid} and returns first.
	 */
	construct {
		this.signal_queue_relayout.connect(() => {
			var baseline = GLib.Type.from_name("StWidget");
			if (baseline != GLib.Type.INVALID
					&& OLLMrpc.Gi.vfunc_slot(this.get_type(), "Clutter", "Actor", "queue_relayout")
					!= OLLMrpc.Gi.vfunc_slot(baseline, "Clutter", "Actor", "queue_relayout")) {

				Gsr.Client.Rpc.vfunc_call_void(
					this, OLLMrpc.Gi.vfunc_offset("Clutter", "Actor", "queue_relayout"));
			}
		});

		if (this.rpc_lid != 0) {
			return;
		}
		clutter_actor_rpc_construct_chain(this);
	}

	/**
	 * Lease like the generator parent-walk ({@code Actor.new} denied).
	 * The chain calls this function for every class that has not
	 * overridden it. First Bin-registered ancestor;
	 * {@code St-Widget} and {@code Meta-WindowActor} →
	 * {@code this.create_with_overrides()}.
	 *
	 * {@code Meta-BackgroundActor}: leave {@code rpc_lid == 0} for the leaf
	 * Helper construct. Stock ctor needs display+monitor; null-arg
	 * {@code Meta-BackgroundActor.new} is -32602. Do not walk to
	 * {@code Clutter-Actor} (wrong peer / double mint).
	 */
	protected virtual void rpc_construct()
	{
		var t = this.get_type();
		while (t != GLib.Type.INVALID) {
			if (OLLMrpc.Bin.gtype_to_alias == null
					|| !OLLMrpc.Bin.gtype_to_alias.has_key(t)) {
				t = t.parent();
				continue;
			}
			var alias = OLLMrpc.Bin.gtype_to_alias.get(t);
			if (alias == "Clutter-Actor" && this.get_type() != typeof(Actor)) {
				this.create_with_overrides();
				this.signal_overrides(this.get_type(), new Gee.ArrayList<string>());
				this.prop_batch_open = true;
				return;
			}
			if (this.rpc_lid != 0) {
				this.signal_overrides(this.get_type(), new Gee.ArrayList<string>());
				this.prop_batch_open = true;
				return;
			}
			var response = Gsr.Client.Rpc.call_value(alias + ".new");
			this.rpc_lid =
				(response.retval.get_object() as OLLMrpc.Live.Interface).rpc_lid;
			Gsr.Client.Rpc.register_handle(this);
			this.signal_overrides(this.get_type(), new Gee.ArrayList<string>());
			this.prop_batch_open = true;
			return;
		}
		GLib.error("lease construct: no Bin-registered ancestor for %s",
			this.get_type().name());
	}

	/**
	 * Call {@link rpc_construct} on this class, or on the
	 * nearest parent class that has one. The object is
	 * always this instance.
	 */
	[CCode (cname = "clutter_actor_rpc_construct_chain")]
	public static extern void clutter_actor_rpc_construct_chain(Actor self);

	protected bool helper_attached;
	bool relayout_queued;
	/* Stock ClutterActor:visible default TRUE — the flag, not is_visible(). */
	bool actor_visible = true;
	double cached_scale_x = 1.0;
	double cached_scale_y = 1.0;
	string actor_name = "";
	bool name_known = false;
	uint32[] easing_durations = {};
	bool easing = false;
	/* Bitmask: 0=translation, 1=rx, 2=ry, 3=rz, 4=pivot, 5=pivot_z,
	 * 6=opacity. */
	uint anim_known = 0;
	float cached_tx = 0.0f;
	float cached_ty = 0.0f;
	float cached_tz = 0.0f;
	double cached_rx = 0.0;
	double cached_ry = 0.0;
	double cached_rz = 0.0;
	float cached_pivot_x = 0.0f;
	float cached_pivot_y = 0.0f;
	float cached_pivot_z = 0.0f;
	uint32 cached_opacity = 255;
	bool cached_clip_to_allocation = false;
	bool clip_to_allocation_known = false;
	TextDirection cached_text_direction = TextDirection.default;
	bool text_direction_known = false;
	/* Bitmask: 0=x, 1=y, 2=width, 3=height. */
	uint geom_known = 0;
	uint geom_idle = 0;
	float cached_x = 0.0f;
	float cached_y = 0.0f;
	float cached_width = 0.0f;
	float cached_height = 0.0f;
	private GLib.GenericArray<Actor> children_cache {
		get; default = new GLib.GenericArray<Actor>();
	}
	bool children_known = false;
	bool children_wired = false;
	weak Actor? cached_parent;

	/**
	 * Initial property sets, held until the first call that is
	 * not one of them.
	 */
	internal Gee.HashMap<string, GLib.Value?> prop_batch {
		get; set; default = new Gee.HashMap<string, GLib.Value?>();
	}

	internal bool prop_batch_open = false;

	protected void create_with_overrides()
	{
		Gsr.Client.Rpc.hook_rows =
			new Gee.ArrayList<Gsr.Client.Rpc.InvokeRow>();
		string[] always = {};
		var overridden = Gsr.Client.Rpc.VfuncRelay.overridden(
			this.get_type(), "Clutter", "Actor", "StWidget", always);
			
		string[] names = {};
		var vfunc_ids = new GLib.VariantBuilder(new GLib.VariantType("ai"));
		foreach (var name in overridden) {
			var vfunc_id = -1;
			var hook_id = this.bind_vfunc(name, out vfunc_id);
			if (hook_id == 0) {
				continue;
			}
			var called = Gsr.Client.Rpc.VfuncRelay.name_of(
				"Clutter", "Actor", vfunc_id);
			if (called == "") {
				var rows = Gsr.Client.Rpc.hook_rows;
				rows.remove_at(rows.size - 1);
				continue;
			}
			names += called;
			vfunc_ids.add("i", vfunc_id);
		}
		var response = Gsr.Client.Rpc.call_value("Gsr-Clutter-Actor.create", null,
			OLLMrpc.args("s", this.get_type().name()));
			
		this.rpc_lid = response.args.get(0).get_uint64();
		this.helper_attached = true;
		Gsr.Client.Rpc.register_handle(this);
		if (names.length == 0) {
			Gsr.Client.Rpc.hook_rows = null;
			return;
		}
		var hooks = Gsr.Client.Rpc.call_value("Gsr-Clutter-Actor.add_hooks", this,
			OLLMrpc.args("Sv", names, vfunc_ids.end()));

		var ids = hooks.args.get(0).get_variant();
		if (Gsr.Client.Rpc.handlers == null) {
			Gsr.Client.Rpc.handlers = new Gee.HashMap<int,
				Gsr.Client.Rpc.InvokeRow>();
		}
		var n = (int) ids.n_children();
		for (var i = 0; i < n; i++) {
			var id = ids.get_child_value(i).get_uint64();
			Gsr.Client.Rpc.handlers.set((int) id,
				Gsr.Client.Rpc.hook_rows.get(i));
		}
		Gsr.Client.Rpc.hook_rows = null;
	}

	/**
	 * {@code subclass} is decided by {@link St.DrawingArea}, where
	 * {@code typeof(DrawingArea)} exists. A subclass gets the
	 * drawing-area peer. The exact type gets {@code St-DrawingArea.new}.
	 */
	protected void open_drawing_area_lease(bool subclass)
	{
		if (subclass) {
			this.create_drawing_area();
			this.signal_overrides(this.get_type(), new Gee.ArrayList<string>());
			this.prop_batch_open = true;
			return;
		}
		var response = Gsr.Client.Rpc.call_value("St-DrawingArea.new");
		this.rpc_lid =
			(response.retval.get_object() as OLLMrpc.Live.Interface).rpc_lid;
		Gsr.Client.Rpc.register_handle(this);
		this.signal_overrides(this.get_type(), new Gee.ArrayList<string>());
		this.prop_batch_open = true;
	}

	/**
	 * Peer is {@link Gsr.Server.St.DrawingAreaActor}, not a plain
	 * {@code StDrawingArea}. Preferred-size vfuncs are hooked so a
	 * slider's JS height is the allocation. Repaint stays the
	 * stock allocate emission.
	 */
	void create_drawing_area()
	{
		Gsr.Client.Rpc.hook_rows = new Gee.ArrayList<Gsr.Client.Rpc.InvokeRow>();
		var overridden = Gsr.Client.Rpc.VfuncRelay.overridden(
			this.get_type(), "Clutter", "Actor", "StWidget", new string[0]);

		string[] names = {};
		var vfunc_ids = new GLib.VariantBuilder(new GLib.VariantType("ai"));
		foreach (var name in overridden) {
			if (name != "get_preferred_width" && name != "get_preferred_height") {
				continue;
			}
			var vfunc_id = -1;
			var hook_id = this.bind_vfunc(name, out vfunc_id);
			if (hook_id == 0) {
				continue;
			}
			names += name;
			vfunc_ids.add("i", vfunc_id);
		}
		var response = Gsr.Client.Rpc.call_value("Gsr-St-DrawingArea.create", null,
			OLLMrpc.args("s", this.get_type().name()));

		this.rpc_lid = response.args.get(0).get_uint64();
		Gsr.Client.Rpc.register_handle(this);
		if (names.length == 0) {
			Gsr.Client.Rpc.hook_rows = null;
			return;
		}
		var hooks = Gsr.Client.Rpc.call_value("Gsr-St-DrawingArea.add_hooks", this,
			OLLMrpc.args("Sv", names, vfunc_ids.end()));

		var ids = hooks.args.get(0).get_variant();
		if (Gsr.Client.Rpc.handlers == null) {
			Gsr.Client.Rpc.handlers = new Gee.HashMap<int, Gsr.Client.Rpc.InvokeRow>();
		}
		var n = (int) ids.n_children();
		for (var i = 0; i < n; i++) {
			var id = ids.get_child_value(i).get_uint64();
			Gsr.Client.Rpc.handlers.set((int) id, Gsr.Client.Rpc.hook_rows.get(i));
		}
		Gsr.Client.Rpc.hook_rows = null;
	}

	/**
	 * GJS {@code St.Viewport} subclass. Peer is
	 * {@link Gsr.Server.St.ViewportActor}. Only {@code allocate}
	 * is hooked. {@code helper_attached} stays false.
	 */
	protected void create_viewport()
	{
		Gsr.Client.Rpc.hook_rows = new Gee.ArrayList<Gsr.Client.Rpc.InvokeRow>();
		var overridden = Gsr.Client.Rpc.VfuncRelay.overridden(
			this.get_type(), "Clutter", "Actor", "StWidget", new string[0]);

		string[] names = {};
		var vfunc_ids = new GLib.VariantBuilder(new GLib.VariantType("ai"));
		foreach (var name in overridden) {
			if (name != "allocate") {
				continue;
			}
			var vfunc_id = -1;
			var hook_id = this.bind_vfunc(name, out vfunc_id);
			if (hook_id == 0) {
				continue;
			}
			names += name;
			vfunc_ids.add("i", vfunc_id);
		}
		var response = Gsr.Client.Rpc.call_value("Gsr-St-Viewport.create", null);

		this.rpc_lid = response.args.get(0).get_uint64();
		Gsr.Client.Rpc.register_handle(this);
		if (names.length == 0) {
			Gsr.Client.Rpc.hook_rows = null;
			return;
		}
		var hooks = Gsr.Client.Rpc.call_value("Gsr-St-Viewport.add_hooks", this,
			OLLMrpc.args("Sv", names, vfunc_ids.end()));

		var ids = hooks.args.get(0).dup_variant();
		if (Gsr.Client.Rpc.handlers == null) {
			Gsr.Client.Rpc.handlers = new Gee.HashMap<int, Gsr.Client.Rpc.InvokeRow>();
		}
		var n = (int) ids.n_children();
		for (var i = 0; i < n; i++) {
			Gsr.Client.Rpc.handlers.set((int) ids.get_child_value(i).get_uint64(), Gsr.Client.Rpc.hook_rows.get(i));
		}
		Gsr.Client.Rpc.hook_rows = null;
	}

	/**
	 * Collect each signal whose virtual this object replaced,
	 * then send them in one subscribe on the leaf type.
	 *
	 * Called from construct with this object's type. Calls itself
	 * on the parent first. A type with no alias is skipped. The
	 * leaf copies ''names'' into
	 * {@link Shell.Signals.pending_signals} and connects the
	 * first name. The clutter stub reaches that field through
	 * {@link Gsr.Client.Rpc.pending_signals}.
	 *
	 * @param t parent type to compare against this object
	 * @param names signal names gathered on the way down
	 */
	private void signal_overrides(GLib.Type t, Gee.ArrayList<string> names)
	{
		if (t == GLib.Type.INVALID) {
			return;
		}
		this.signal_overrides(t.parent(), names);
		if (t == this.get_type()) {
			if (names.size == 0) {
				return;
			}
			var pending_signals = names.to_array();
			Gsr.Client.Rpc.pending_signals = pending_signals;
			Gsr.Client.Rpc.pending_signals_size = pending_signals.length;
			Gsr.Client.Rpc.ensure_signal_subscribe(
				this, pending_signals[0]);
			return;
		}
		if (OLLMrpc.Bin.gtype_to_alias == null) {
			return;
		}
		if (!OLLMrpc.Bin.gtype_to_alias.has_key(t)) {
			return;
		}
		var alias = OLLMrpc.Bin.gtype_to_alias.get(t);
		var dot = alias.index_of("-");
		if (dot < 0) {
			return;
		}
		var ns = alias.substring(0, dot);
		var class_name = alias.substring(dot + 1);
		var leaf = this.get_type();
		foreach (var name in OLLMrpc.Gi.vfunc_names(ns, class_name)) {
			var ours = OLLMrpc.Gi.vfunc_slot(leaf, ns, class_name, name);
			var plain = OLLMrpc.Gi.vfunc_slot(t, ns, class_name, name);
			if (ours == plain) {
				continue;
			}
			var signal_name = name.replace("_", "-");
			if (GLib.Signal.lookup(signal_name, leaf) == 0) {
				continue;
			}
			if (signal_name == "repaint") {
				continue;
			}
			/* Relay already runs this vfunc. A second emit
			 * toggles PanelMenu shut on the opening click. */
			if (signal_name == "event" || signal_name == "captured-event") {
				continue;
			}
			names.add(signal_name);
		}
	}

	uint64 relay_get_preferred_width()
	{
		return Gsr.Client.Rpc.callback_bind((call) => {
			float min = 0.0f, nat = 0.0f;
			Gsr.Client.Rpc.VfuncRelay.begin(this);
			Gsr.Client.Rpc.VfuncRelay.size_hook = true;
			try {
				Gsr.Client.Rpc.vfunc_call_preferred_size(
					this, OLLMrpc.Gi.vfunc_offset("Clutter", "Actor", "get_preferred_width"),
					(float) call.args.get(1).get_double(),
					out min, out nat);
			} finally {
				Gsr.Client.Rpc.VfuncRelay.end();
			}
			double out_min = min;
			double out_nat = nat;
			if (Gsr.Client.Rpc.VfuncRelay.use_base) {
				var for_height = call.args.get(1).get_double();
				var response = Gsr.Client.Rpc.call_value(
					"Gsr-Clutter-Actor.base_preferred_width", this,
					OLLMrpc.args("d", for_height));
				out_min = response.args.get(0).get_double();
				out_nat = response.args.get(1).get_double();
			}
			/* A JS preferred-width that only scales the parent size
			 * reports 0 when that parent call returns 0. The layout
			 * manager still knows the child. DashItemContainer is that
			 * case: scale is 1, the button is ~48, the item was 0. */
			if (out_min == 0.0 && out_nat == 0.0) {
				var lm = this.priv_layout_manager;
				if (lm != null) {
					float lmin = 0.0f, lnat = 0.0f;
					lm.get_preferred_width(
						this, (float) call.args.get(1).get_double(),
						out lmin, out lnat);
					if (lmin != 0.0f || lnat != 0.0f) {
						out_min = lmin;
						out_nat = lnat;
					}
				}
			}
			return OLLMrpc.args("dd", out_min, out_nat);
		});
	}

	uint64 relay_get_preferred_height()
	{
		return Gsr.Client.Rpc.callback_bind((call) => {
			float min = 0.0f, nat = 0.0f;
			Gsr.Client.Rpc.VfuncRelay.begin(this);
			Gsr.Client.Rpc.VfuncRelay.size_hook = true;
			try {
				Gsr.Client.Rpc.vfunc_call_preferred_size(
					this, OLLMrpc.Gi.vfunc_offset("Clutter", "Actor", "get_preferred_height"),
					(float) call.args.get(1).get_double(),
					out min, out nat);
			} finally {
				Gsr.Client.Rpc.VfuncRelay.end();
			}
			double out_min = min;
			double out_nat = nat;
			if (Gsr.Client.Rpc.VfuncRelay.use_base) {
				var for_width = call.args.get(1).get_double();
				var response = Gsr.Client.Rpc.call_value(
					"Gsr-Clutter-Actor.base_preferred_height", this,
					OLLMrpc.args("d", for_width));
				out_min = response.args.get(0).get_double();
				out_nat = response.args.get(1).get_double();
			}
			if (out_min == 0.0 && out_nat == 0.0) {
				var lm = this.priv_layout_manager;
				if (lm != null) {
					float lmin = 0.0f, lnat = 0.0f;
					lm.get_preferred_height(
						this, (float) call.args.get(1).get_double(),
						out lmin, out lnat);
					if (lmin != 0.0f || lnat != 0.0f) {
						out_min = lmin;
						out_nat = lnat;
					}
				}
			}
			return OLLMrpc.args("dd", out_min, out_nat);
		});
	}

	uint64 relay_allocate()
	{
		return Gsr.Client.Rpc.callback_bind((call) => {
			this.relayout_queued = false;
			var box = ActorBox();
			box.x1 = (float) call.args.get(1).get_double();
			box.y1 = (float) call.args.get(2).get_double();
			box.x2 = (float) call.args.get(3).get_double();
			box.y2 = (float) call.args.get(4).get_double();
			Gsr.Client.Rpc.VfuncRelay.begin(this);
			try {
				Gsr.Client.Rpc.vfunc_call_void_pointer(
					this, OLLMrpc.Gi.vfunc_offset("Clutter", "Actor", "allocate"),
					(void*) &box);
			} finally {
				Gsr.Client.Rpc.VfuncRelay.end();
			}
			if (Gsr.Client.Rpc.VfuncRelay.use_base) {
				return OLLMrpc.args("b", true);
			}
			return OLLMrpc.args("b", false);
		});
	}

	/**
	 * Live.Hook args: actor lease, event type, x, y, button, keyval
	 * ({@code tidduu}). Reply: bool (EVENT_STOP = true).
	 */
	uint64 relay_event()
	{
		return Gsr.Client.Rpc.callback_bind((call) => {
			var type = (EventType) call.args.get(1).get_int();
			var x = (float) call.args.get(2).get_double();
			var y = (float) call.args.get(3).get_double();
			var button = (uint32) call.args.get(4).get_uint();
			var keyval = 0u;
			if (call.args.size > 5) {
				keyval = call.args.get(5).get_uint();
			}
			var state = 0u;
			if (type != EventType.scroll && call.args.size > 9) {
				state = call.args.get(9).get_uint();
			}
			var ev = Event.from_local(type, x, y, button, state, keyval);
			ev.read_scroll_tail(call.args, 6);
			Gsr.Client.Rpc.VfuncRelay.begin(this);
			var baseline = GLib.Type.from_name("StWidget");
			var has_override = baseline != GLib.Type.INVALID
				&& OLLMrpc.Gi.vfunc_slot(this.get_type(), "Clutter", "Actor", "event")
				!= OLLMrpc.Gi.vfunc_slot(baseline, "Clutter", "Actor", "event");
			bool stop = false;
			try {
				if (has_override) {
					stop = Gsr.Client.Rpc.vfunc_call_bool_pointer(
						this, OLLMrpc.Gi.vfunc_offset("Clutter", "Actor", "event"),
						(void*) ev);
				} else {
					Gsr.Client.Rpc.VfuncRelay.use_base = true;
				}
			} finally {
				Gsr.Client.Rpc.VfuncRelay.end();
			}
			switch (type) {
				case EventType.key_press:
					GLib.Signal.emit_by_name(this, "key-press-event", ev);
					break;
				case EventType.key_release:
					GLib.Signal.emit_by_name(this, "key-release-event", ev);
					break;
				default:
					break;
			}
			if (Gsr.Client.Rpc.VfuncRelay.use_base) {
				return OLLMrpc.args("b", false);
			}
			return OLLMrpc.args("b", stop);
		});
	}

	/**
	 * Same pack as {@link relay_event}. Emit {@code captured-event} so
	 * GJS {@code connect()} runs (PopupMenuManager); then the vfunc
	 * (BoxPointer mute).
	 */
	uint64 relay_captured_event()
	{
		return Gsr.Client.Rpc.callback_bind((call) => {
			var type = (EventType) call.args.get(1).get_int();
			var x = (float) call.args.get(2).get_double();
			var y = (float) call.args.get(3).get_double();
			var button = (uint32) call.args.get(4).get_uint();
			var keyval = 0u;
			if (call.args.size > 5) {
				keyval = call.args.get(5).get_uint();
			}
			var state = 0u;
			if (type != EventType.scroll && call.args.size > 9) {
				state = call.args.get(9).get_uint();
			}
			var ev = Event.from_local(type, x, y, button, state, keyval);
			ev.read_scroll_tail(call.args, 6);
			bool stop = this.signal_captured_event(ev);
			var baseline = GLib.Type.from_name("StWidget");
			var has_override = baseline != GLib.Type.INVALID
				&& OLLMrpc.Gi.vfunc_slot(this.get_type(), "Clutter", "Actor", "captured_event")
				!= OLLMrpc.Gi.vfunc_slot(baseline, "Clutter", "Actor", "captured_event");
			Gsr.Client.Rpc.VfuncRelay.begin(this);
			try {
				if (has_override
						&& Gsr.Client.Rpc.vfunc_call_bool_pointer(
							this, OLLMrpc.Gi.vfunc_offset("Clutter", "Actor", "captured_event"),
							(void*) ev)) {
					stop = true;
				} else if (!has_override) {
					Gsr.Client.Rpc.VfuncRelay.use_base = true;
				}
			} finally {
				Gsr.Client.Rpc.VfuncRelay.end();
			}
			return OLLMrpc.args("b", stop);
		});
	}

	/* Not virtual — extra Class slots shift every St.* GIR offset (GJS
	 * then installs vfunc_clicked on style_changed). */
	/**
	 * Preferred size asked from this actor's allocate hook.
	 * The public getter must not set {@code use_base}: that tells
	 * the allocate relay to throw the JS layout away. Run the JS
	 * size vfunc here instead. A nested public call still means
	 * "C base", and that request is dropped so allocate keeps going.
	 *
	 * {@code is_width} selects get_preferred_width; otherwise height.
	 */
	void preferred_size_during_allocate(
		bool is_width,
		float for_size,
		out float min_p,
		out float natural_p
	) {
		min_p = 0.0f;
		natural_p = 0.0f;
		var vfunc = is_width ? "get_preferred_width" : "get_preferred_height";
		var lm = this.priv_layout_manager;
		if (lm != null && lm.rpc_lid == 0) {
			if (is_width) {
				lm.get_preferred_width_vfunc(
					this, for_size, out min_p, out natural_p);
			} else {
				lm.get_preferred_height_vfunc(
					this, for_size, out min_p, out natural_p);
			}
			return;
		}
		var caps = Gsr.Client.Rpc.VfuncRelay.overridden(
			this.get_type(), "Clutter", "Actor", "StWidget", new string[0]);
		if (!caps.contains(vfunc)) {
			return;
		}
		Gsr.Client.Rpc.VfuncRelay.size_hook = true;
		try {
			Gsr.Client.Rpc.vfunc_call_preferred_size(
				this, OLLMrpc.Gi.vfunc_offset("Clutter", "Actor", vfunc),
				for_size, out min_p, out natural_p);
		} finally {
			Gsr.Client.Rpc.VfuncRelay.size_hook = false;
		}
		if (Gsr.Client.Rpc.VfuncRelay.use_base) {
			Gsr.Client.Rpc.VfuncRelay.use_base = false;
			min_p = 0.0f;
			natural_p = 0.0f;
		}
	}

	public void get_preferred_width(
		float for_height,
		out float min_width_p,
		out float natural_width_p
	) {
		if (Gsr.Client.Rpc.VfuncRelay.hook_actor == this
				&& Gsr.Client.Rpc.VfuncRelay.size_hook) {
			Gsr.Client.Rpc.VfuncRelay.use_base = true;
			min_width_p = 0.0f;
			natural_width_p = 0.0f;
			return;
		}
		if (Gsr.Client.Rpc.VfuncRelay.hook_actor == this) {
			this.preferred_size_during_allocate(
				true, for_height, out min_width_p, out natural_width_p);
			return;
		}
		var lm = this.priv_layout_manager;
		if (lm != null && lm.rpc_lid == 0) {
			lm.get_preferred_width_vfunc(
				this, for_height,
				out min_width_p, out natural_width_p);
			return;
		}
		var response = Gsr.Client.Rpc.call_value(
			"Clutter-Actor.get_preferred_width", this,
			OLLMrpc.args("f", (double) for_height));
		min_width_p = (float) response.args.get(0).get_float();
		natural_width_p = (float) response.args.get(1).get_float();
	}

	public void get_preferred_height(
		float for_width,
		out float min_height_p,
		out float natural_height_p
	) {
		if (Gsr.Client.Rpc.VfuncRelay.hook_actor == this
				&& Gsr.Client.Rpc.VfuncRelay.size_hook) {
			Gsr.Client.Rpc.VfuncRelay.use_base = true;
			min_height_p = 0.0f;
			natural_height_p = 0.0f;
			return;
		}
		if (Gsr.Client.Rpc.VfuncRelay.hook_actor == this) {
			this.preferred_size_during_allocate(
				false, for_width, out min_height_p, out natural_height_p);
			return;
		}
		var lm = this.priv_layout_manager;
		if (lm != null && lm.rpc_lid == 0) {
			lm.get_preferred_height_vfunc(
				this, for_width,
				out min_height_p, out natural_height_p);
			return;
		}
		var response = Gsr.Client.Rpc.call_value(
			"Clutter-Actor.get_preferred_height", this,
			OLLMrpc.args("f", (double) for_width));
		min_height_p = (float) response.args.get(0).get_float();
		natural_height_p = (float) response.args.get(1).get_float();
	}

	/* Not virtual — Vala would put allocate on a Class slot GJS never uses. */
	public void allocate(ActorBox box)
	{
		if (Gsr.Client.Rpc.VfuncRelay.hook_actor == this) {
			Gsr.Client.Rpc.VfuncRelay.use_base = true;
			return;
		}
		this.allocation_priv = box;
		if (this.helper_attached) {
			uint8[] helper_data = new uint8[sizeof(ActorBox)];
			*((ActorBox*) helper_data) = box;
			Gsr.Client.Rpc.call_value("Gsr-Clutter-Actor.allocate_public", this,
				OLLMrpc.args("ay", new GLib.Bytes(helper_data)));
			return;
		}
		var lm = this.priv_layout_manager;
		if (lm != null && lm.rpc_lid == 0) {
			lm.allocate_vfunc(this, box);
			return;
		}
		uint8[] data = new uint8[sizeof(ActorBox)];
		*((ActorBox*) data) = box;
		Gsr.Client.Rpc.call_value(
			"Clutter-Actor.allocate", this,
			OLLMrpc.args("ay", new GLib.Bytes(data)));
	}

	/**
	 * Stock {@code clutter_actor_event}. Compact {@link Event} is not a
	 * wire type. Pack type / capture / coords / button / keyval / state.
	 * {@code Gsr-Clutter-Actor.deliver_event} calls {@code clutter_actor_event}.
	 */
	public bool event(Event? event, bool capture)
	{
		if (event == null) {
			return false;
		}
		var response = Gsr.Client.Rpc.call_value(
			"Gsr-Clutter-Actor.deliver_event", this,
			OLLMrpc.args("ibddduu",
				(int) event.type(),
				capture,
				(double) event.x,
				(double) event.y,
				event.button,
				event.keyval,
				(uint) event.get_state()));
		return response.retval.get_boolean();
	}

	/**
	 * An implementation is not needed because the compositor draws the
	 * frame itself and never enters the JavaScript that calls this.
	 * That JavaScript paints one child now, into the context already
	 * open. The notification stack does that newest-first. The user
	 * name paints only the visible label. This call is not what puts
	 * pixels on screen.
	 */
	public void paint(PaintContext paint_context)
	{
		return;
	}

	/**
	 * An implementation is not needed because the compositor hit-tests
	 * the frame itself and never enters the JavaScript that calls this.
	 * That JavaScript hit-tests one child now, in that same order. This
	 * call is not what decides the click.
	 */
	public void pick(PickContext pick_context)
	{
		return;
	}

	/**
	 * Stock-offset Class fallthrough ({@code allocate_vfunc} etc.). GJS
	 * replaces the Class slot; these run only when no JS override.
	 */
	protected void get_preferred_width_vfunc_fallback(
		float for_height,
		out float min_width_p,
		out float natural_width_p
	) {
		if (Gsr.Client.Rpc.VfuncRelay.hook_actor == this) {
			Gsr.Client.Rpc.VfuncRelay.use_base = true;
		}
		min_width_p = 0.0f;
		natural_width_p = 0.0f;
	}

	protected void get_preferred_height_vfunc_fallback(
		float for_width,
		out float min_height_p,
		out float natural_height_p
	) {
		if (Gsr.Client.Rpc.VfuncRelay.hook_actor == this) {
			Gsr.Client.Rpc.VfuncRelay.use_base = true;
		}
		min_height_p = 0.0f;
		natural_height_p = 0.0f;
	}

	protected void allocate_vfunc_fallback(ActorBox box)
	{
		if (Gsr.Client.Rpc.VfuncRelay.hook_actor == this) {
			Gsr.Client.Rpc.VfuncRelay.use_base = true;
		}
	}

	/**
	 * Generator requires these once {@code Actor.show}/{@code hide} are
	 * denied ({@code vfunc_fallback=hand}). The Class slot is renamed
	 * {@code show_vfunc}/{@code hide_vfunc} so the GIR method can keep
	 * the stock names. GJS calls the method (cache + RPC below); there
	 * is no client-side Clutter {@code clutter_actor_show} to chain to,
	 * and calling {@link show} from here would be a second path into
	 * the same relay. Empty = no JS override, nothing local to run.
	 */
	protected void show_vfunc_fallback()
	{
	}

	protected void hide_vfunc_fallback()
	{
	}

	/**
	 * Stock {@code clutter_actor_show}/{@code hide} — relay plus local
	 * {@link visible} flag so GJS {@code actor.show()} and
	 * {@code actor.visible} share one cached state. Not virtual: extra
	 * Class slots shift St.* GIR offsets (clicked vs style_changed).
	 */
	private BindConstraint? priv_bind_constraint;

	public void show()
	{
		this.actor_visible = true;
		if (this.prop_batch_open) {
			Gsr.Client.Clutter.Batch.call_value("Clutter-Actor.show", this, "visible",
				OLLMrpc.args("b", true));
		}
		if (this.priv_bind_constraint != null) {
			this.priv_bind_constraint.copy_source_height();
		}
		Gsr.Client.Rpc.call_value("Clutter-Actor.show", this);
	}

	private bool priv_hiding = false;

	/**
	 * Stock {@code clutter_actor_hide} unmaps the actor and its
	 * children, which runs their {@code unmap} vfuncs, then runs
	 * {@code hide}. The server hide does that on the server actors.
	 * GJS vfuncs live on the client, and nothing was calling them, so
	 * {@code ControlsManager.vfunc_unmap} never reached
	 * {@code WorkspacesDisplay.vfunc_hide} and {@code _leavingOverview}
	 * stayed true.
	 */
	private void unmap_client_tree()
	{
		var children = this.get_children();
		foreach (unowned Actor child in children) {
			child.unmap_client_tree();
		}
		this.unmap();
	}

	public void hide()
	{
		if (this.priv_hiding) {
			return;
		}
		this.priv_hiding = true;
		bool was_mapped = this.mapped;
		this.actor_visible = false;
		if (this.prop_batch_open) {
			Gsr.Client.Clutter.Batch.call_value("Clutter-Actor.hide", this, "visible",
				OLLMrpc.args("b", false));
		}
		if (was_mapped) {
			this.unmap_client_tree();
		}
		this.hide_vfunc();
		Gsr.Client.Rpc.call_value("Clutter-Actor.hide", this);
		this.priv_hiding = false;
	}

	/**
	 * GJS {@code connect('destroy')} on a {@code registerClass} actor
	 * (WorkspacesView) does not run before the server actor is gone.
	 * The peer notification is held across the overview ease, so the
	 * old view stays in {@code notify::value} and
	 * {@code get_parent()} is null. Emit here, before the RPC, for
	 * those types only. A GI actor (Meta.BackgroundActor) already
	 * gets one synchronous re-emit from the peer; a second emit
	 * runs its destroy handlers again.
	 */
	private bool priv_destroying = false;

	public void destroy()
	{
		if (this.priv_destroying) {
			return;
		}
		this.priv_destroying = true;
		this.children_known = false;
		this.children_cache.length = 0;
		if (this.cached_parent != null) {
			this.cached_parent.children_known = false;
			this.cached_parent.children_cache.length = 0;
		}
		this.geom_known = 0;
		if (this.geom_idle != 0) {
			GLib.Source.remove(this.geom_idle);
			this.geom_idle = 0;
		}
		unowned string type_name = this.get_type().name();
		if (type_name.has_prefix("Gjs_")) {
			GLib.Signal.emit_by_name(this, "destroy");
		}
		Gsr.Client.Rpc.call_value("Clutter-Actor.destroy", this);
	}

	/**
	 * GIR pivot-point getter uses float OUTs — generator skips the property
	 * and we deny get/set_pivot_point (Vala would emit duplicate C symbols for
	 * the property accessors). Inline RPC for GJS construct literals.
	 * The setter owns a moved-aside C name: the stock
	 * {@code clutter_actor_set_pivot_point} symbol below is the real
	 * (double, double) method stock JS calls.
	 */
	public Graphene.Point pivot_point {
		get {
			Graphene.Point point = {};
			if ((this.anim_known & (1u << 4)) != 0) {
				point.init(this.cached_pivot_x, this.cached_pivot_y);
				return point;
			}
			var response = Gsr.Client.Rpc.call_value(
				"Clutter-Actor.get_pivot_point", this);
			this.cached_pivot_x = (float) response.args.get(0).get_float();
			this.cached_pivot_y = (float) response.args.get(1).get_float();
			if (!this.easing) {
				this.anim_known |= (1u << 4);
			}
			point.init(this.cached_pivot_x, this.cached_pivot_y);
			return point;
		}
		[CCode (cname = "gsr_clutter_actor_set_pivot_point_point")]
		set {
			this.set_pivot_point((double) value.x, (double) value.y);
		}
	}
	/**
	 * Stock {@code clutter_actor_set_pivot_point} (double, double) form.
	 * The typelib declares it (real Clutter signature) but the only C
	 * symbol was the Point property setter above, so stock callers like
	 * the app-picker launch animation crashed (or RPC'd garbage). This
	 * owns the stock C name; GJS property sets still reach the setter
	 * through the GObject property.
	 */
	[CCode (cname = "clutter_actor_set_pivot_point")]
	public void set_pivot_point(double pivot_x, double pivot_y)
	{
		var px = (float) pivot_x;
		var py = (float) pivot_y;
		if (!this.easing && (this.anim_known & (1u << 4)) != 0
				&& this.cached_pivot_x == px && this.cached_pivot_y == py) {
			return;
		}
		this.cached_pivot_x = px;
		this.cached_pivot_y = py;
		this.anim_known = this.easing
			? (this.anim_known & ~(1u << 4))
			: (this.anim_known | (1u << 4));
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_pivot_point", this,
			OLLMrpc.args("ff", pivot_x, pivot_y));
	}

	public float pivot_point_z {
		[CCode (cname = "clutter_actor_get_pivot_point_z")]
		get {
			if ((this.anim_known & (1u << 5)) != 0) {
				return this.cached_pivot_z;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_pivot_point_z", this);
			this.cached_pivot_z = (float) response.retval.get_float();
			if (!this.easing) {
				this.anim_known |= (1u << 5);
			}
			return this.cached_pivot_z;
		}
		[CCode (cname = "clutter_actor_set_pivot_point_z")]
		set {
			if (!this.easing && (this.anim_known & (1u << 5)) != 0
				&& this.cached_pivot_z == value) {
				return;
			}
			this.cached_pivot_z = value;
			this.anim_known = this.easing
				? (this.anim_known & ~(1u << 5))
				: (this.anim_known | (1u << 5));
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_pivot_point_z", this,
				OLLMrpc.args("f", (double) value));
		}
	}

	public uint32 opacity {
		[CCode (cname = "clutter_actor_get_opacity")]
		get {
			if ((this.anim_known & (1u << 6)) != 0) {
				return this.cached_opacity;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_opacity", this);
			this.cached_opacity = (uint32) response.retval.get_uchar();
			if (!this.easing) {
				this.anim_known |= (1u << 6);
			}
			return this.cached_opacity;
		}
		[CCode (cname = "clutter_actor_set_opacity")]
		set {
			if (!this.easing && (this.anim_known & (1u << 6)) != 0
				&& this.cached_opacity == value) {
				return;
			}
			this.cached_opacity = value;
			this.anim_known = this.easing
				? (this.anim_known & ~(1u << 6))
				: (this.anim_known | (1u << 6));
			Gsr.Client.Clutter.Batch.call_value("Clutter-Actor.set_opacity", this, "opacity",
				OLLMrpc.args("y", (int) value));
		}
	}

	public bool clip_to_allocation {
		[CCode (cname = "clutter_actor_get_clip_to_allocation")]
		get {
			if (this.clip_to_allocation_known) {
				return this.cached_clip_to_allocation;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_clip_to_allocation", this);
			this.cached_clip_to_allocation = (bool) response.retval.get_boolean();
			this.clip_to_allocation_known = true;
			return this.cached_clip_to_allocation;
		}
		[CCode (cname = "clutter_actor_set_clip_to_allocation")]
		set {
			if (this.clip_to_allocation_known && this.cached_clip_to_allocation == value) {
				return;
			}
			this.cached_clip_to_allocation = value;
			this.clip_to_allocation_known = true;
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_clip_to_allocation", this,
				OLLMrpc.args("b", value));
		}
	}

	public TextDirection text_direction {
		[CCode (cname = "clutter_actor_get_text_direction")]
		get {
			if (this.text_direction_known) {
				return this.cached_text_direction;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_text_direction", this);
			this.cached_text_direction = (TextDirection) response.retval.get_int();
			this.text_direction_known = true;
			return this.cached_text_direction;
		}
		[CCode (cname = "clutter_actor_set_text_direction")]
		set {
			if (this.text_direction_known && this.cached_text_direction == value) {
				return;
			}
			this.cached_text_direction = value;
			this.text_direction_known = (value != TextDirection.default);
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_text_direction", this,
				OLLMrpc.args("i", (int) value));
		}
	}

	public void save_easing_state()
	{
		var dur = this.easing_durations.length == 0
			? 250u
			: this.easing_durations[this.easing_durations.length - 1];
		this.easing_durations += dur;
		this.easing = dur > 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.save_easing_state", this);
	}

	public void set_easing_duration(uint32 msecs)
	{
		if (this.easing_durations.length > 0) {
			this.easing_durations[this.easing_durations.length - 1] = msecs;
			this.easing = msecs > 0;
		}
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_easing_duration", this,
			OLLMrpc.args("u", (uint) msecs));
	}

	public void restore_easing_state()
	{
		if (this.easing_durations.length > 0) {
			this.easing_durations.resize(this.easing_durations.length - 1);
		}
		this.easing = this.easing_durations.length > 0
			&& this.easing_durations[this.easing_durations.length - 1] > 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.restore_easing_state", this);
	}

	public void add_transition(string name, Transition transition)
	{
		this.anim_known = 0;
		this.geom_known = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.add_transition", this,
			OLLMrpc.args("so", name, transition));
	}

	public void remove_transition(string name)
	{
		this.anim_known = 0;
		this.geom_known = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.remove_transition", this,
			OLLMrpc.args("s", name));
	}

	public void remove_all_transitions()
	{
		this.anim_known = 0;
		this.geom_known = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.remove_all_transitions", this);
	}

	public float x {
		[CCode (cname = "clutter_actor_get_x")]
		get {
			if (!this.easing && (this.geom_known & (1u << 0)) != 0) {
				return this.cached_x;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_x", this);
			this.cached_x = (float) response.retval.get_float();
			if (this.easing) {
				return this.cached_x;
			}
			this.geom_known |= (1u << 0);
			if (this.geom_idle != 0) {
				return this.cached_x;
			}
			this.geom_idle = GLib.Idle.add(() => {
				this.geom_idle = 0;
				this.geom_known = 0;
				return GLib.Source.REMOVE;
			});
			return this.cached_x;
		}
		[CCode (cname = "clutter_actor_set_x")]
		set {
			this.cached_x = value;
			this.geom_known = this.easing
				? (this.geom_known & ~(1u << 0))
				: (this.geom_known | (1u << 0));
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_x", this,
				OLLMrpc.args("f", (double) value));
			if (this.easing || this.geom_idle != 0) {
				return;
			}
			this.geom_idle = GLib.Idle.add(() => {
				this.geom_idle = 0;
				this.geom_known = 0;
				return GLib.Source.REMOVE;
			});
		}
	}

	public float y {
		[CCode (cname = "clutter_actor_get_y")]
		get {
			if (!this.easing && (this.geom_known & (1u << 1)) != 0) {
				return this.cached_y;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_y", this);
			this.cached_y = (float) response.retval.get_float();
			if (this.easing) {
				return this.cached_y;
			}
			this.geom_known |= (1u << 1);
			if (this.geom_idle != 0) {
				return this.cached_y;
			}
			this.geom_idle = GLib.Idle.add(() => {
				this.geom_idle = 0;
				this.geom_known = 0;
				return GLib.Source.REMOVE;
			});
			return this.cached_y;
		}
		[CCode (cname = "clutter_actor_set_y")]
		set {
			this.cached_y = value;
			this.geom_known = this.easing
				? (this.geom_known & ~(1u << 1))
				: (this.geom_known | (1u << 1));
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_y", this,
				OLLMrpc.args("f", (double) value));
			if (this.easing || this.geom_idle != 0) {
				return;
			}
			this.geom_idle = GLib.Idle.add(() => {
				this.geom_idle = 0;
				this.geom_known = 0;
				return GLib.Source.REMOVE;
			});
		}
	}

	public float width {
		[CCode (cname = "clutter_actor_get_width")]
		get {
			if (!this.easing && (this.geom_known & (1u << 2)) != 0) {
				return this.cached_width;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_width", this);
			this.cached_width = (float) response.retval.get_float();
			if (this.easing) {
				return this.cached_width;
			}
			this.geom_known |= (1u << 2);
			if (this.geom_idle != 0) {
				return this.cached_width;
			}
			this.geom_idle = GLib.Idle.add(() => {
				this.geom_idle = 0;
				this.geom_known = 0;
				return GLib.Source.REMOVE;
			});
			return this.cached_width;
		}
		[CCode (cname = "clutter_actor_set_width")]
		set {
			this.cached_width = value;
			this.geom_known = this.easing
				? (this.geom_known & ~(1u << 2))
				: (this.geom_known | (1u << 2));
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_width", this,
				OLLMrpc.args("f", (double) value));
			if (this.easing || this.geom_idle != 0) {
				return;
			}
			this.geom_idle = GLib.Idle.add(() => {
				this.geom_idle = 0;
				this.geom_known = 0;
				return GLib.Source.REMOVE;
			});
		}
	}

	public float height {
		[CCode (cname = "clutter_actor_get_height")]
		get {
			if (!this.easing && (this.geom_known & (1u << 3)) != 0) {
				return this.cached_height;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_height", this);
			this.cached_height = (float) response.retval.get_float();
			if (this.easing) {
				return this.cached_height;
			}
			this.geom_known |= (1u << 3);
			if (this.geom_idle != 0) {
				return this.cached_height;
			}
			this.geom_idle = GLib.Idle.add(() => {
				this.geom_idle = 0;
				this.geom_known = 0;
				return GLib.Source.REMOVE;
			});
			return this.cached_height;
		}
		[CCode (cname = "clutter_actor_set_height")]
		set {
			this.cached_height = value;
			this.geom_known = this.easing
				? (this.geom_known & ~(1u << 3))
				: (this.geom_known | (1u << 3));
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_height", this,
				OLLMrpc.args("f", (double) value));
			if (this.easing || this.geom_idle != 0) {
				return;
			}
			this.geom_idle = GLib.Idle.add(() => {
				this.geom_idle = 0;
				this.geom_known = 0;
				return GLib.Source.REMOVE;
			});
		}
	}

	public void set_position(float x, float y)
	{
		this.cached_x = x;
		this.cached_y = y;
		this.geom_known = this.easing
			? (this.geom_known & ~((1u << 0) | (1u << 1)))
			: (this.geom_known | (1u << 0) | (1u << 1));
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_position", this,
			OLLMrpc.args("ff", (double) x, (double) y));
		if (this.easing || this.geom_idle != 0) {
			return;
		}
		this.geom_idle = GLib.Idle.add(() => {
			this.geom_idle = 0;
			this.geom_known = 0;
			return GLib.Source.REMOVE;
		});
	}

	public void set_size(float width, float height)
	{
		this.cached_width = width;
		this.cached_height = height;
		this.geom_known = this.easing
			? (this.geom_known & ~((1u << 2) | (1u << 3)))
			: (this.geom_known | (1u << 2) | (1u << 3));
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_size", this,
			OLLMrpc.args("ff", (double) width, (double) height));
		if (this.easing || this.geom_idle != 0) {
			return;
		}
		this.geom_idle = GLib.Idle.add(() => {
			this.geom_idle = 0;
			this.geom_known = 0;
			return GLib.Source.REMOVE;
		});
	}

	public GLib.List<Actor> get_children()
	{
		var list = new GLib.List<Actor>();
		if (this.children_known) {
			foreach (var child in this.children_cache.data) {
				list.append(child);
			}
			return list;
		}
		var cacheable = this.get_type().name() != "MetaWindowGroup";
		if (cacheable && !this.children_wired) {
			this.children_wired = true;
			Gsr.Client.Rpc.ensure_signal_subscribe(this, "child-added");
			Gsr.Client.Rpc.ensure_signal_subscribe(this, "child-removed");
			this.signal_child_added.connect(() => {
				this.children_known = false;
				this.children_cache.length = 0;
			});
			this.signal_child_removed.connect((child) => {
				this.children_known = false;
				this.children_cache.length = 0;
				child.cached_parent = null;
			});
		}
		var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_children", this);
		this.children_cache.length = 0;
		this.children_known = cacheable;
		if (!response.retval.type().is_a(typeof(Gee.ArrayList))) {
			return list;
		}
		foreach (var obj in (Gee.ArrayList<GLib.Object>) response.retval.get_object()) {
			var child = (Actor) obj;
			if (cacheable) {
				child.cached_parent = this;
				this.children_cache.add(child);
			}
			list.append(child);
		}
		return list;
	}

	public Actor? first_child {
		[CCode (cname = "clutter_actor_get_first_child")]
		get {
			if (this.children_known) {
				return this.children_cache.length > 0 ? this.children_cache.get(0) : null;
			}
			var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_first_child", this);
			if (response.retval.type() == GLib.Type.INVALID) {
				return null;
			}
			return (Actor) response.retval.get_object();
		}
	}

	public unowned Actor? get_next_sibling()
	{
		var idx = 0u;
		if (this.cached_parent != null && this.cached_parent.children_known
				&& this.cached_parent.children_cache.find(this, out idx)) {
			return idx + 1 < this.cached_parent.children_cache.length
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
		if (!this.children_known) {
			this.children_cache.length = 0;
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_child_at_index", this,
				OLLMrpc.args("oi", child, (int) index_));
			return;
		}
		var target = index_ < 0 || index_ >= this.children_cache.length
			? this.children_cache.length - 1 : (int) index_;
		if (this.children_cache.length > 0 && this.children_cache.get((uint) target) == child) {
			return;
		}
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_child_at_index", this,
			OLLMrpc.args("oi", child, (int) index_));
		if (!this.children_known) {
			return;
		}
		var cur = 0u;
		if (!this.children_cache.find(child, out cur)) {
			this.children_known = false;
			this.children_cache.length = 0;
			return;
		}
		this.children_cache.remove_index(cur);
		var ins = index_ < 0 || index_ >= this.children_cache.length
			? this.children_cache.length : (int) index_;
		this.children_cache.insert(ins, child);
	}

	public void add_child(Actor child)
	{
		this.children_known = false;
		this.children_cache.length = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.add_child", this, OLLMrpc.args("o", child));
	}

	public void insert_child_at_index(Actor child, int32 index_)
	{
		this.children_known = false;
		this.children_cache.length = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.insert_child_at_index", this,
			OLLMrpc.args("oi", child, (int) index_));
	}

	public void insert_child_above(Actor child, Actor? sibling)
	{
		this.children_known = false;
		this.children_cache.length = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.insert_child_above", this,
			OLLMrpc.args("oo", child, sibling));
	}

	public void insert_child_below(Actor child, Actor? sibling)
	{
		this.children_known = false;
		this.children_cache.length = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.insert_child_below", this,
			OLLMrpc.args("oo", child, sibling));
	}

	public void remove_child(Actor child)
	{
		this.children_known = false;
		this.children_cache.length = 0;
		child.cached_parent = null;
		Gsr.Client.Rpc.call_value("Clutter-Actor.remove_child", this, OLLMrpc.args("o", child));
	}

	public void remove_all_children()
	{
		this.children_known = false;
		this.children_cache.length = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.remove_all_children", this);
	}

	public void replace_child(Actor old_child, Actor new_child)
	{
		this.children_known = false;
		this.children_cache.length = 0;
		old_child.cached_parent = null;
		Gsr.Client.Rpc.call_value("Clutter-Actor.replace_child", this,
			OLLMrpc.args("oo", old_child, new_child));
	}

	public void set_child_above_sibling(Actor child, Actor? sibling)
	{
		this.children_known = false;
		this.children_cache.length = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_child_above_sibling", this,
			OLLMrpc.args("oo", child, sibling));
	}

	public void set_child_below_sibling(Actor child, Actor? sibling)
	{
		this.children_known = false;
		this.children_cache.length = 0;
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_child_below_sibling", this,
			OLLMrpc.args("oo", child, sibling));
	}

	/**
	 * Box for {@link allocation}. Setting it notifies {@code allocation}.
	 * Not a GIR property.
	 */
	/* valac 0.56 does not support gir_skip (Vala 0.57+). */
	// [CCode (gir_skip = true)]
	public ActorBox allocation_relay {
		get {
			return this.allocation_priv;
		}
		set {
			this.allocation_priv = value;
			this.geom_known = 0;
			this.notify_property("allocation");
		}
	}
	/* Not a GIR field. valac 0.56 does not support gir_skip (Vala 0.57+). */
	// [CCode (gir_skip = true)]
	ActorBox allocation_priv = ActorBox();

	/**
	 * The GIR property is read-only. A server {@code notify::allocation}
	 * is applied with {@code set_property}, which a getter-only property
	 * rejects, so the client box stayed empty and a slider click mapped
	 * every x to the end of a zero-width bar. The setter stores that
	 * box. It does not call {@code set_allocation}: the server already
	 * has it. {@link relay_allocation} is still the JS method.
	 */
	public ActorBox allocation {
		get {
			return this.allocation_priv;
		}
		[CCode (cname = "gsr_clutter_actor_note_allocation")]
		set {
			this.allocation_priv = value;
			this.geom_known = 0;
		}
	}

	/**
	 * Weird one. The {@code allocation} property is read-only, so there is
	 * no property setter. Shell JavaScript still calls {@code set_allocation}.
	 * That is a separate GIR method, legal only inside {@code allocate}, and
	 * its C symbol is {@code clutter_actor_set_allocation}.
	 *
	 * This method is that symbol. Vala calls {@link relay_allocation}.
	 * {@code gir_skip} only keeps the Vala name out of a generated GIR.
	 * The stock GIR already exposes {@code set_allocation}.
	 */
	[CCode (cname = "clutter_actor_set_allocation", gir_skip = true)]
	public void relay_allocation(ActorBox box)
	{
		this.allocation_priv = box;
		this.geom_known = 0;
		uint8[] data = new uint8[sizeof(ActorBox)];
		*((ActorBox*) data) = box;
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_allocation", this,
			OLLMrpc.args("ay", new GLib.Bytes(data)));
	}

	/**
	 * Stock {@code clutter_actor_queue_relayout} — generator body denied so
	 * we can coalesce. Dash {@code notify::scale-x} calls this every set;
	 * a sync RPC each time re-enters Gsr-Clutter-Actor allocate. One RPC until
	 * allocate, like stock {@code needs_relayout}. No extra GObject signal.
	 * Not virtual — see {@link get_preferred_width}.
	 */
	public void queue_relayout()
	{
		for (unowned var p = (Actor?) this; p != null; p = p.cached_parent) {
			p.geom_known = 0;
		}
		if (this.relayout_queued) {
			return;
		}
		this.relayout_queued = true;
		if (Gsr.Client.Rpc.VfuncRelay.hook_actor == this) {
			return;
		}
		Gsr.Client.Rpc.call_value("Clutter-Actor.queue_relayout", this);
	}

	/**
	 * GIR {@code ClutterActor:visible} getter/setter. Get is the cached
	 * flag; set calls {@link show}/{@link hide} (relay + cache). Not
	 * {@code is_visible()} — that walks mapped ancestors on the server.
	 */
	public bool visible {
		get {
			return this.actor_visible;
		}
		set {
			if (value == this.actor_visible) {
				return;
			}
			if (value) {
				this.show();
				return;
			}
			this.hide();
		}
	}

	/**
	 * Stock {@code clutter_actor_get_name} / {@code set_name}. First get
	 * fetches; after that layout/toString reads stay local.
	 */
	public string name {
		owned get {
			if (!this.name_known) {
				var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_name", this);
				unowned string? s = response.retval.get_string();
				this.actor_name = s != null ? s.dup() : "";
				this.name_known = true;
			}
			return this.actor_name;
		}
		set {
			this.actor_name = value ?? "";
			this.name_known = true;
			Gsr.Client.Rpc.call_value("Clutter-Actor.set_name", this,
				OLLMrpc.args("s", this.actor_name));
		}
	}

	public void get_scale(out double scale_x, out double scale_y)
	{
		scale_x = this.cached_scale_x;
		scale_y = this.cached_scale_y;
	}

	public void set_scale(double scale_x, double scale_y)
	{
		if (this.cached_scale_x == scale_x && this.cached_scale_y == scale_y) {
			return;
		}
		this.cached_scale_x = scale_x;
		this.cached_scale_y = scale_y;
		Gsr.Client.Rpc.call_value(
			"Clutter-Actor.set_scale", this,
			OLLMrpc.args("dd", scale_x, scale_y));
	}

	/**
	 * Generator gap: GIR {@code scale-x}/{@code scale-y} have no dedicated
	 * accessors (only {@code get_scale}/{@code set_scale}) — skipped. Relay
	 * like {@code opacity}/{@code scale_z}; set one axis preserves the other.
	 */
	public double scale_x {
		get {
			return this.cached_scale_x;
		}
		set {
			this.set_scale(value, this.cached_scale_y);
		}
	}

	public double scale_y {
		get {
			return this.cached_scale_y;
		}
		set {
			this.set_scale(this.cached_scale_x, value);
		}
	}

	/**
	 * Generator gap: GIR {@code translation-*} have no dedicated accessors
	 * (only {@code get_translation}/{@code set_translation}). Generated
	 * props use {@code set_property} with wire {@code sf}; OLLMrpc pins
	 * {@code GValue*} as INVALID then copy → type-id-0 CRITICAL. Relay
	 * like {@code scale_x}; set one axis preserves the others.
	 */
	public void get_translation(out float translate_x, out float translate_y, out float translate_z)
	{
		if ((this.anim_known & (1u << 0)) != 0) {
			translate_x = this.cached_tx;
			translate_y = this.cached_ty;
			translate_z = this.cached_tz;
			return;
		}
		var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_translation", this);
		this.cached_tx = (float) response.args.get(0).get_float();
		this.cached_ty = (float) response.args.get(1).get_float();
		this.cached_tz = (float) response.args.get(2).get_float();
		if (!this.easing) {
			this.anim_known |= (1u << 0);
		}
		translate_x = this.cached_tx;
		translate_y = this.cached_ty;
		translate_z = this.cached_tz;
	}

	public void set_translation(float translate_x, float translate_y, float translate_z)
	{
		if (!this.easing && (this.anim_known & (1u << 0)) != 0
			&& this.cached_tx == translate_x
			&& this.cached_ty == translate_y
			&& this.cached_tz == translate_z) {
			return;
		}
		this.cached_tx = translate_x;
		this.cached_ty = translate_y;
		this.cached_tz = translate_z;
		this.anim_known = this.easing
			? (this.anim_known & ~(1u << 0))
			: (this.anim_known | (1u << 0));
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_translation", this,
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
				if ((this.anim_known & (1u << 1)) != 0) {
					return this.cached_rx;
				}
				break;

			case RotateAxis.y_axis:
				if ((this.anim_known & (1u << 2)) != 0) {
					return this.cached_ry;
				}
				break;

			case RotateAxis.z_axis:
				if ((this.anim_known & (1u << 3)) != 0) {
					return this.cached_rz;
				}
				break;
		}
		var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_rotation_angle", this,
			OLLMrpc.args("i", (int) axis));
		var angle = (double) response.retval.get_double();
		switch (axis) {
			case RotateAxis.x_axis:
				this.cached_rx = angle;
				if (!this.easing) {
					this.anim_known |= (1u << 1);
				}
				break;

			case RotateAxis.y_axis:
				this.cached_ry = angle;
				if (!this.easing) {
					this.anim_known |= (1u << 2);
				}
				break;

			case RotateAxis.z_axis:
				this.cached_rz = angle;
				if (!this.easing) {
					this.anim_known |= (1u << 3);
				}
				break;
		}
		return angle;
	}

	public void set_rotation_angle(RotateAxis axis, double angle)
	{
		switch (axis) {
			case RotateAxis.x_axis:
				if (!this.easing && (this.anim_known & (1u << 1)) != 0
					&& this.cached_rx == angle) {
					return;
				}
				this.cached_rx = angle;
				this.anim_known = this.easing
					? (this.anim_known & ~(1u << 1))
					: (this.anim_known | (1u << 1));
				break;

			case RotateAxis.y_axis:
				if (!this.easing && (this.anim_known & (1u << 2)) != 0
					&& this.cached_ry == angle) {
					return;
				}
				this.cached_ry = angle;
				this.anim_known = this.easing
					? (this.anim_known & ~(1u << 2))
					: (this.anim_known | (1u << 2));
				break;

			case RotateAxis.z_axis:
				if (!this.easing && (this.anim_known & (1u << 3)) != 0
					&& this.cached_rz == angle) {
					return;
				}
				this.cached_rz = angle;
				this.anim_known = this.easing
					? (this.anim_known & ~(1u << 3))
					: (this.anim_known | (1u << 3));
				break;
		}
		Gsr.Client.Rpc.call_value("Clutter-Actor.set_rotation_angle", this,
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

	/**
	 * GIR: write-only, not construct. Keep non-construct so GObject applies
	 * the setter after lease-on-construct ({@code rpc_lid}) — a construct
	 * flag runs {@code add_constraint} too early on {@code St.Widget}.
	 */
	public Constraint? constraints {
		set {
			if (value != null) {
				this.add_constraint(value);
				if (value is BindConstraint) {
					this.priv_bind_constraint = (BindConstraint) value;
				}
			}
		}
	}

	/**
	 * GIR write-only {@code effect} (no setter symbol) — same timing as
	 * {@link constraints}. GJS: {@code new St.Viewport({ effect: … })}.
	 */
	public Effect? effect {
		set {
			if (value != null) {
				this.add_effect(value);
			}
		}
	}

	/**
	 * GIR write-only {@code actions} — same as {@link constraints}.
	 * GJS: {@code new St.Widget({ actions: clickAction })}.
	 */
	public Action? actions {
		set {
			if (value != null) {
				this.add_action(value);
			}
		}
	}

	/**
	 * GJS {@link LayoutManager} subclasses (WorkspaceLayout, …) are
	 * client-owned — no {@code rpc_lid}. Keep the compositor’s stock
	 * manager; GJS layout runs via {@code *_vfunc} on the client.
	 */
	private LayoutManager? priv_layout_manager;

	public LayoutManager? layout_manager {
		get {
			return this.priv_layout_manager;
		}
		set {
			var previous = this.priv_layout_manager;
			this.priv_layout_manager = value;
			if (value == null) {
				if (previous != null && previous.rpc_lid == 0) {
					previous.set_container(null);
				}
				/*
				 * GJS often writes layout_manager=null on construct while
				 * priv is still unset. RPCing that clears the compositor’s
				 * default manager (St.Bin → BinLayout) and yields
				 * CLUTTER_IS_LAYOUT_MANAGER on allocate. No prior client
				 * manager → nothing to clear on the wire.
				 */
				if (previous == null) {
					return;
				}
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_layout_manager",
					this,
					OLLMrpc.args("o", null));
				return;
			}
			if (value.rpc_lid != 0) {
				Gsr.Client.Rpc.call_value(
					"Clutter-Actor.set_layout_manager",
					this,
					OLLMrpc.args("o", value));
			} else {
				if (previous != null && previous != value && previous.rpc_lid == 0) {
					previous.set_container(null);
				}
				value.set_container(this);
				Gsr.Client.Rpc.call_value("Clutter-Actor.set_layout_manager",
					this, OLLMrpc.args("o", value.create_server_manager()));
			}
		}
	}

	/**
	 * Stock {@code clutter_actor_get_transition}.
	 *
	 * Server returns the live Transition (implicit animation from easing +
	 * set). {@code ui/environment.js} {@code Actor.ease()} connects
	 * {@code stopped} for {@code onComplete}; without
	 * {@link Gsr.Client.Rpc.ensure_signal_subscribe}, that
	 * signal never reaches the client and MessageTray never arms
	 * {@code NOTIFICATION_TIMEOUT}.
	 */
	public Transition? get_transition(string name)
	{
		var response = Gsr.Client.Rpc.call_value(
			"Clutter-Actor.get_transition", this,
			OLLMrpc.args("s", name));
		if (response.retval.type() == GLib.Type.INVALID
				|| response.retval.get_object() == null) {
			return null;
		}
		var transition = (Transition) response.retval.get_object();
		Gsr.Client.Rpc.ensure_signal_subscribe(
			transition, "stopped");
		return transition;
	}

	/**
	 * Stock {@code clutter_actor_get_effect}.
	 *
	 * The GIR also has a write-only {@code effect} property. Denying that
	 * property reserves its conventional accessor symbol, so the generated
	 * method is intentionally replaced here.
	 */
	public Effect? get_effect(string name)
	{
		var response = Gsr.Client.Rpc.call_value("Clutter-Actor.get_effect", this,
			OLLMrpc.args("s", name));
		if (response.retval.type() == GLib.Type.INVALID
				|| response.retval.get_object() == null) {
			return null;
		}
		return (Effect) response.retval.get_object();
	}

	/**
	 * Actor.override owns {@code accessible}. Stand-in
	 * {@code Atk.GObjectAccessible} until a server Atk peer exists.
	 * BarLevel's {@link St.GenericAccessible} has no {@code rpc_lid}.
	 * Role / name / state stay RPC.
	 *
	 * Lazy-mint so GJS {@code get_accessible()} is never null (quickSettings
	 * {@code add_relationship}, etc.). Explicit set (GenericAccessible) wins.
	 */
	private Atk.Object? priv_accessible;

	public Atk.Object? accessible {
		get {
			if (this.priv_accessible == null) {
				this.priv_accessible = Atk.GObjectAccessible.for_object(this);
			}
			return this.priv_accessible;
		}
		set {
			this.priv_accessible = value;
		}
	}
