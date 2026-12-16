/**
 * Gate: deferred transform property sets queue on the client and flush as one
 * {@code Gsr-Clutter-Actor.add_properties} per actor, not N
 * {@code Clutter-Actor.set_property} calls.
 *
 *   meson compile -C build transform-property-batch-gate
 *   timeout 10 ./build/tests/call-sync-repro/transform-property-batch-gate
 */

class TransformBatchCounter : GLib.Object, OLLMrpc.MockDispatch
{
	public static int set_property_n;
	public static int add_properties_n;
	public static int transform_method_n;

	public bool dispatch(OLLMrpc.Request request)
	{
		switch (request.method) {
			case "Gsr-Clutter-Actor.create":
				var peer = new GLib.Object();
				request.reply(new OLLMrpc.Response() {
					id = request.id,
					args = OLLMrpc.args("t",
						(uint64) request.connection.export(peer)),
				});
				return true;
			case "Gsr-Clutter-Actor.add_hooks":
				request.reply(new OLLMrpc.Response() {
					id = request.id,
					args = OLLMrpc.args("at", new uint64[] {}),
				});
				return true;
			case "Gsr-Clutter-Actor.add_signals":
				request.reply(new OLLMrpc.Response() { id = request.id });
				return true;
			case "Clutter-Actor.get_name":
				request.reply(new OLLMrpc.Response() {
					id = request.id,
					retval = OLLMrpc.val("s", ""),
				});
				return true;
			case "Clutter-Actor.set_property":
				TransformBatchCounter.set_property_n++;
				request.reply(new OLLMrpc.Response() { id = request.id });
				return true;
			case "Gsr-Clutter-Actor.add_properties":
				TransformBatchCounter.add_properties_n++;
				request.reply(new OLLMrpc.Response() { id = request.id });
				return true;
			case "Clutter-Actor.set_rotation_angle":
			case "Clutter-Actor.set_translation":
			case "Clutter-Actor.set_scale":
				TransformBatchCounter.transform_method_n++;
				request.reply(new OLLMrpc.Response() { id = request.id });
				return true;
			default:
				break;
		}
		return false;
	}
}

class TransformBatchGate : GLib.Object
{
	public static void rpc_register()
	{
		OLLMrpc.Request.add_class(
			"TransformBatchGate", typeof(TransformBatchGate),
			"get_counts", "",
			"reset_counts", "",
			null);
		OLLMrpc.Request.register_live(
			"TransformBatchGate", new TransformBatchGate());
	}

	public void get_counts(OLLMrpc.Request request)
	{
		request.reply(new OLLMrpc.Response() {
			id = request.id,
			args = OLLMrpc.args("iii",
				TransformBatchCounter.set_property_n,
				TransformBatchCounter.add_properties_n,
				TransformBatchCounter.transform_method_n),
		});
	}

	public void reset_counts(OLLMrpc.Request request)
	{
		TransformBatchCounter.set_property_n = 0;
		TransformBatchCounter.add_properties_n = 0;
		TransformBatchCounter.transform_method_n = 0;
		request.reply(new OLLMrpc.Response() { id = request.id });
	}
}

[CCode (cname = "gsr_client_clutter_batch_flush_all_deferred")]
private extern void batch_flush_all_deferred_c() throws GLib.Error;

static void register_clutter_gi()
{
	foreach (var ver in new string[] { "18", "16" }) {
		try {
			OLLMrpc.Gi.register("Clutter", ver);
			return;
		} catch (GLib.Error e) {
		}
	}
	GLib.error("Gi.register Clutter failed");
}

static void boot_rpc(bool server)
{
	OLLMrpc.rpc_register(true);
	Gsr.Shared.rpc_register();
	if (server) {
		Gsr.Server.Daemon.rpc_register();
		OLLMrpc.Request.register(
			"RPC-Daemon", new Gsr.Server.Daemon());
		register_clutter_gi();
		TransformBatchGate.rpc_register();
		OLLMrpc.Request.register_mock(new TransformBatchCounter());
	} else {
		Gsr.Client.Rpc.register();
	}
}

static int run_server(string sock)
{
	boot_rpc(true);
	var listen = new Gsr.Server.Rpc.Listen(sock) {
		live_handles = true,
	};
	if (!listen.start()) {
		return 2;
	}
	new GLib.MainLoop().run();
	return 0;
}

static string self_exe(string argv0)
{
	try {
		return GLib.FileUtils.read_link("/proc/self/exe");
	} catch (GLib.FileError e) {
		return argv0;
	}
}

int main(string[] args)
{
	if (args.length >= 3 && args[1] == "server") {
		return run_server(args[2]);
	}

	const int N_SETS = 30;
	var sock = "/tmp/gsr-transform-batch-gate-%d.sock".printf(
		(int) (GLib.get_monotonic_time() & 0x7fffffff));
	GLib.FileUtils.unlink(sock);

	GLib.Subprocess? server = null;
	try {
		string[] server_argv = {
			self_exe(args[0]),
			"server",
			sock,
		};
		server = new GLib.Subprocess.newv(
			server_argv,
			GLib.SubprocessFlags.NONE);
	} catch (GLib.Error e) {
		GLib.stderr.printf(
			"FAIL transform-property-batch-gate: spawn %s\n", e.message);
		return 2;
	}

	var deadline = GLib.get_monotonic_time() + 2 * GLib.TimeSpan.SECOND;
	while (!GLib.FileUtils.test(sock, GLib.FileTest.EXISTS)
			&& GLib.get_monotonic_time() < deadline) {
		GLib.Thread.usleep(10000);
	}
	if (!GLib.FileUtils.test(sock, GLib.FileTest.EXISTS)) {
		server.force_exit();
		GLib.stderr.printf(
			"FAIL transform-property-batch-gate: socket missing\n");
		return 2;
	}

	GLib.Environment.set_variable("MUTTER_RPC_SOCKET", sock, true);
	boot_rpc(false);

	global::Clutter.Actor actor;
	try {
		Gsr.Client.Clutter.Batch.set_enabled(false);
		actor = new global::Clutter.Actor();
		Gsr.Client.Rpc.call_value("Clutter-Actor.get_name", actor);
	} catch (GLib.Error e) {
		server.force_exit();
		GLib.FileUtils.unlink(sock);
		GLib.stderr.printf(
			"FAIL transform-property-batch-gate: client %s\n", e.message);
		return 2;
	}

	int[] expect_set = { N_SETS, 0, 0, 0 };
	int[] expect_add = { 0, 0, 0, 0 };
	int[] expect_transform = { 0, 1, 1, 1 };
	string[] phase_name = {
		"startup-flag-off-property",
		"runtime-flag-on-property-flush",
		"runtime-set_rotation_angle-c-flush",
		"runtime-set_translation-c-flush",
	};

	for (var phase = 0; phase < phase_name.length; phase++) {
		try {
			Gsr.Client.Rpc.call_value("TransformBatchGate.reset_counts");
		} catch (GLib.Error e) {
			server.force_exit();
			GLib.FileUtils.unlink(sock);
			GLib.stderr.printf(
				"FAIL transform-property-batch-gate: reset %s\n", e.message);
			return 2;
		}

		try {
			switch (phase) {
				case 0:
					Gsr.Client.Clutter.Batch.set_enabled(false);
					for (var i = 0; i < N_SETS; i++) {
						actor.rotation_angle_y = (double) i;
					}
					break;
				case 1:
					Gsr.Client.Clutter.Batch.set_enabled(true);
					for (var i = 0; i < N_SETS; i++) {
						actor.rotation_angle_y = (double) i;
					}
					Gsr.Client.Clutter.Batch.flush_all_deferred();
					break;
				case 2:
					Gsr.Client.Clutter.Batch.set_enabled(true);
					for (var i = 0; i < N_SETS; i++) {
						actor.set_rotation_angle(
							global::Clutter.RotateAxis.y_axis,
							(double) i);
					}
					batch_flush_all_deferred_c();
					break;
				case 3:
					Gsr.Client.Clutter.Batch.set_enabled(true);
					for (var i = 0; i < N_SETS; i++) {
						actor.set_translation(
							(float) i, (float) i, (float) i);
					}
					batch_flush_all_deferred_c();
					break;
			}
		} catch (GLib.Error e) {
			server.force_exit();
			GLib.FileUtils.unlink(sock);
			GLib.stderr.printf(
				"FAIL transform-property-batch-gate: phase %s %s\n",
				phase_name[phase], e.message);
			return 2;
		}

		int set_property_n = -1;
		int add_properties_n = -1;
		int transform_method_n = -1;
		try {
			var counts = Gsr.Client.Rpc.call_value(
				"TransformBatchGate.get_counts");
			set_property_n = counts.args.get(0).get_int();
			add_properties_n = counts.args.get(1).get_int();
			transform_method_n = counts.args.get(2).get_int();
		} catch (GLib.Error e) {
			server.force_exit();
			GLib.FileUtils.unlink(sock);
			GLib.stderr.printf(
				"FAIL transform-property-batch-gate: counts %s\n", e.message);
			return 2;
		}

		if (set_property_n != expect_set[phase]
				|| add_properties_n != expect_add[phase]
				|| transform_method_n != expect_transform[phase]) {
			server.force_exit();
			GLib.FileUtils.unlink(sock);
			GLib.stderr.printf(
				"FAIL transform-property-batch-gate: phase %s"
				+ " set_property=%d want %d add_properties=%d want %d"
				+ " transform_method=%d want %d\n",
				phase_name[phase],
				set_property_n, expect_set[phase],
				add_properties_n, expect_add[phase],
				transform_method_n, expect_transform[phase]);
			return 1;
		}
	}

	server.force_exit();
	GLib.FileUtils.unlink(sock);

	GLib.stderr.printf(
		"PASS transform-property-batch-gate:"
		+ " startup %d set_property; deferred flush via set_property"
		+ " (property / set_rotation_angle / set_translation)\n",
		N_SETS);
	return 0;
}