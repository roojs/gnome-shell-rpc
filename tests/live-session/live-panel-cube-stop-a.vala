/**
 * Live-session cube engineering harness. Does not prove Stop A.
 *
 *   ./build/tests/live-session/live-panel-cube-stop-a --preflight
 *   ./build/tests/live-session/live-panel-cube-stop-a --seat-bar
 *   ./build/tests/live-session/live-panel-cube-stop-a --engineering-hdrag
 *
 * See tests/live-session/README.md
 */

private const string TAG = "live-panel-cube-stop-a";
private const string CUBE_UUID = "desktop-cube@schneegans.github.com";

private static OLLMrpc.Client.SocketSession? ws_client;

private static void usage()
{
	stderr.printf(
		"%s: usage (see tests/live-session/README.md)\n"
		+ "  --preflight          extension, ydotool, workspaces\n"
		+ "  --seat-bar           preflight + seat overview + seat panel\n"
		+ "  --seat-overview      ydotool horizontal drag in overview (Super open)\n"
		+ "  --seat-panel         ydotool panel drag only\n"
		+ "  --engineering-hdrag  compositor pointer_hdrag (NOT manual retest)\n"
		+ "    with: --desktop-only | --overview-only | --panel-only\n"
		+ "    or: --ydotool-overview (seat, same as --seat-overview)\n"
		+ "  --ws-only | --key-test\n",
		TAG);
}

private static int workspace_index()
{
	try {
		var resp = ws_client.call_poll(new OLLMrpc.Request() {
			method = "Meta-Display.get_active_workspace_index",
		});
		if (resp.retval.type() == GLib.Type.INT) {
			return resp.retval.get_int();
		}
		stderr.printf("%s: miss workspace-index type\n", TAG);
		return -1;
	} catch (GLib.Error e) {
		stderr.printf("%s: miss workspace-index %s\n", TAG, e.message);
		return -1;
	}
}

private static string ydotool_env()
{
	var socket = GLib.Environment.get_variable("YDOTOOL_SOCKET");
	if (socket == null) {
		socket = "/tmp/ydotool.sock";
	}
	var wl = GLib.Environment.get_variable("WAYLAND_DISPLAY");
	if (wl == null || wl == "") {
		wl = "wayland-0";
	}
	var runtime = GLib.Environment.get_variable("XDG_RUNTIME_DIR");
	if (runtime == null || runtime == "") {
		runtime = "/run/user/%u".printf((uint) Posix.getuid());
	}
	return "env YDOTOOL_SOCKET=" + GLib.Shell.quote(socket)
		+ " WAYLAND_DISPLAY=" + GLib.Shell.quote(wl)
		+ " XDG_RUNTIME_DIR=" + GLib.Shell.quote(runtime);
}

/** ydotool click prints "code y"; stuck uinput often keeps the same y. */
private static int ydotool_click_reported_y(int move_x, int move_y)
{
	var sh = ydotool_env()
		+ " ydotool mousemove --absolute %d %d && ydotool click 0xC0".printf(
			move_x, move_y);
	try {
		int st;
		string o, e;
		Process.spawn_command_line_sync(sh, out o, out e, out st);
		if (st != 0) {
			return -1;
		}
		var parts = o.strip().split(" ");
		if (parts.length >= 2) {
			return int.parse(parts[1]);
		}
	} catch (GLib.Error err) {
		return -1;
	}
	return -1;
}

private static bool ydotool_seat_motion_ok()
{
	if (GLib.Environment.get_variable("GSR_SKIP_YDOTOOL_MOTION_PROBE") != null) {
		return true;
	}
	var y_lo = ydotool_click_reported_y(800, 80);
	var y_hi = ydotool_click_reported_y(800, 520);
	if (y_lo < 0 || y_hi < 0) {
		stderr.printf("%s: preflight-warn ydotool motion probe failed\n", TAG);
		return true;
	}
	if (y_lo == y_hi) {
		stderr.printf(
			"%s: preflight-miss ydotool pointer y stuck at %d "
			+ "(use live-seat-cube-bar-host.sh + virsh tablet on host)\n",
			TAG, y_lo);
		return false;
	}
	return true;
}

private static string read_overview_active()
{
	var sh = "busctl --user get-property org.gnome.Shell /org/gnome/Shell "
		+ "org.gnome.Shell OverviewActive";
	try {
		int st;
		string o, e;
		Process.spawn_command_line_sync(sh, out o, out e, out st);
		return st == 0 ? o.strip() : "";
	} catch (GLib.Error err) {
		return "";
	}
}

private static int ydotool_cmd(string sh)
{
	/* ydotool click writes "code y" to stdout; keep harness quiet. */
	var st = Posix.system(sh + " >/dev/null");
	if (st != 0) {
		stderr.printf("%s: miss ydotool cmd exit=%d\n", TAG, st);
	}
	return st;
}

private static bool compositor_hdrag(double x0, double y0, double x1, double y1)
{
	try {
		ws_client.call_poll(new OLLMrpc.Request() {
			method = "Gsr-Clutter-Actor.pointer_hdrag",
			args = OLLMrpc.args("ddddi", x0, y0, x1, y1, 14),
		});
		return true;
	} catch (GLib.Error e) {
		stderr.printf("%s: miss pointer_hdrag %s\n", TAG, e.message);
		return false;
	}
}

private static int run_ydotool_hdrag(int x0, int x1, int y)
{
	var env = ydotool_env();
	var sh = "%s ydotool mousemove --absolute %d %d && sleep 0.1 && ".printf(
		env, x0, y);
	sh += "%s ydotool click 0x40 || exit $?; ".printf(env);
	var release = env + " ydotool click 0x80";
	sh += "trap %s EXIT; sleep 0.1 && ".printf(GLib.Shell.quote(release));
	var step = x0 > x1 ? -40 : 40;
	for (int x = x0 + step; step > 0 ? x <= x1 : x >= x1; x += step) {
		sh += "%s ydotool mousemove --absolute %d %d && sleep 0.06 && ".printf(
			env, x, y);
	}
	sh += "trap - EXIT && " + release;
	return ydotool_cmd(sh);
}

private static bool ydotool_hdrag_changes_ws(
	int before,
	int x0,
	int y0,
	int x1,
	int y1,
	out int after
)
{
	if (run_ydotool_hdrag(x0, x1, y0) != 0) {
		after = -1;
		return false;
	}
	for (int i = 0; i < 20; i++) {
		GLib.Thread.usleep(150 * 1000);
		after = workspace_index();
		if (after >= 0 && after != before) {
			return true;
		}
	}
	after = workspace_index();
	return after >= 0 && after != before;
}

private static bool drag_changes_ws(
	int before,
	double x0,
	double y0,
	double x1,
	double y1,
	out int after
)
{
	if (!compositor_hdrag(x0, y0, x1, y1)) {
		after = -1;
		return false;
	}
	for (int i = 0; i < 20; i++) {
		GLib.Thread.usleep(150 * 1000);
		after = workspace_index();
		if (after >= 0 && after != before) {
			return true;
		}
	}
	after = workspace_index();
	return after >= 0 && after != before;
}

private static int run_super_page_up()
{
	var env = ydotool_env();
	var sh = "%s ydotool key 125:1 104:1 104:0 125:0".printf(env);
	return ydotool_cmd(sh);
}

private static int run_super_overview_toggle()
{
	var env = ydotool_env();
	var sh = "%s ydotool key 125:1 125:0".printf(env);
	return ydotool_cmd(sh);
}

private static bool cube_extension_enabled()
{
	try {
		var settings = new GLib.Settings("org.gnome.shell");
		var exts = settings.get_strv("enabled-extensions");
		foreach (unowned string ext in exts) {
			if (ext == CUBE_UUID) {
				return true;
			}
		}
	} catch (GLib.Error err) {
		stderr.printf("%s: preflight-warn enabled-extensions %s\n", TAG, err.message);
	}
	return false;
}

private static bool ydotool_socket_ready()
{
	var sock = GLib.Environment.get_variable("YDOTOOL_SOCKET");
	if (sock == null) {
		sock = "/tmp/ydotool.sock";
	}
	return GLib.FileUtils.test(sock, GLib.FileTest.EXISTS);
}

private static bool run_preflight()
{
	if (!cube_extension_enabled()) {
		stderr.printf("%s: preflight-miss extension %s not in enabled-extensions\n",
			TAG, CUBE_UUID);
		return false;
	}
	if (!ydotool_socket_ready()) {
		stderr.printf(
			"%s: preflight-miss ydotool socket (start ydotoold; see README)\n",
			TAG);
		return false;
	}
	if (!ydotool_seat_motion_ok()) {
		return false;
	}
	var idx = workspace_index();
	if (idx < 0) {
		stderr.printf("%s: preflight-miss workspace-index\n", TAG);
		return false;
	}
	int n_ws = -1;
	try {
		var nw = ws_client.call_poll(new OLLMrpc.Request() {
			method = "Meta-Display.get_n_workspaces",
		});
		if (nw.retval.type() == GLib.Type.INT) {
			n_ws = nw.retval.get_int();
		}
	} catch (GLib.Error e) {
		stderr.printf("%s: preflight-warn n_workspaces %s\n", TAG, e.message);
	}
	if (n_ws >= 0 && n_ws < 4) {
		stderr.printf("%s: preflight-miss need n_workspaces>=4 (got %d)\n", TAG, n_ws);
		return false;
	}
	stderr.printf("%s: preflight-ok active=%d n_workspaces=%d overview=%s\n",
		TAG, idx, n_ws, read_overview_active());
	return true;
}

private static bool run_seat_overview(out string path, out int before, out int after)
{
	before = workspace_index();
	if (before < 0) {
		return false;
	}
	/* Startup overview: dismiss stale open, then Super-open once (see cube bug). */
	if (read_overview_active().index_of("true") >= 0) {
		run_super_overview_toggle();
		GLib.Thread.usleep(1500 * 1000);
	}
	if (read_overview_active().index_of("true") < 0) {
		run_super_overview_toggle();
		GLib.Thread.usleep(2000 * 1000);
	}
	if (read_overview_active() != "b true") {
		stderr.printf("%s: seat-miss overview-not-open\n", TAG);
		return false;
	}
	before = workspace_index();
	path = "";
	if (ydotool_hdrag_changes_ws(before, 800, 400, 240, 400, out after)) {
		path = "overview-ydotool";
	} else if (ydotool_hdrag_changes_ws(before, 240, 400, 800, 400, out after)) {
		path = "overview-ydotool-reverse";
	}
	var overview_after = read_overview_active();
	stderr.printf("%s: overview-active after-seat-drag %s\n", TAG, overview_after);
	if (overview_after != "b true") {
		stderr.printf("%s: seat-miss overview-closed-during-drag before=%d after=%d\n",
			TAG, before, after);
		return false;
	}
	if (path.length == 0 || after == before) {
		stderr.printf("%s: seat-miss workspace-unchanged before=%d after=%d\n",
			TAG, before, after);
		return false;
	}
	return true;
}

private static bool run_seat_panel(out string path, out int before, out int after)
{
	before = workspace_index();
	if (before < 0) {
		return false;
	}
	path = "";
	if (ydotool_hdrag_changes_ws(before, 1200, 10, 730, 10, out after)) {
		path = "panel-ydotool";
	} else if (ydotool_hdrag_changes_ws(before, 730, 10, 1200, 10, out after)) {
		path = "panel-ydotool-reverse";
	}
	if (path.length == 0 || after == before) {
		stderr.printf("%s: seat-miss panel workspace-unchanged before=%d after=%d\n",
			TAG, before, after);
		return false;
	}
	return true;
}

public int main(string[] args)
{
	OLLMrpc.rpc_register();
	OLLMrpc.Daemon.rpc_register();

	var socket_path = GLib.Environment.get_variable("MUTTER_RPC_SOCKET");
	if (socket_path == null || socket_path.length == 0) {
		var runtime = GLib.Environment.get_variable("XDG_RUNTIME_DIR");
		if (runtime != null && runtime.length > 0) {
			socket_path = GLib.Path.build_filename(runtime, "mutter-rpc.sock");
		} else {
			socket_path = "/tmp/mutter-rpc.sock";
		}
	}

	var client = new OLLMrpc.Client.SocketSession("", "", socket_path) {
		live_handles = true,
		debug = false,
	};

	var loop = new GLib.MainLoop();
	bool connected = false;
	string connect_err = "";
	client.connect.begin(new OLLMrpc.Request() {
		method = "RPC-Daemon.hello",
		args = OLLMrpc.args("is", 1, TAG),
	}, null, (obj, res) => {
		try {
			connected = client.connect.end(res);
			if (!connected) {
				connect_err = client.connect_error;
			}
		} catch (GLib.Error e) {
			connect_err = e.message;
		}
		loop.quit();
	});
	loop.run();
	if (!connected) {
		stderr.printf("%s: miss connect %s\n", TAG, connect_err);
		return 1;
	}

	ws_client = client;

	bool preflight_only = false;
	bool seat_bar = false;
	bool seat_overview = false;
	bool seat_panel = false;
	bool engineering_hdrag = false;
	bool panel_only = false;
	bool overview_only = false;
	bool desktop_only = false;
	bool ydotool_overview = false;

	if (args.length < 2) {
		usage();
		preflight_only = true;
	} else {
		for (int i = 1; i < args.length; i++) {
			switch (args[i]) {
				case "--preflight":
					preflight_only = true;
					break;
				case "--seat-bar":
					seat_bar = true;
					break;
				case "--seat-overview":
				case "--ydotool-overview":
					seat_overview = true;
					break;
				case "--seat-panel":
					seat_panel = true;
					break;
				case "--engineering-hdrag":
					engineering_hdrag = true;
					break;
				case "--panel-only":
					panel_only = true;
					break;
				case "--overview-only":
					overview_only = true;
					break;
				case "--desktop-only":
					desktop_only = true;
					break;
				case "--ws-only":
					var index = workspace_index();
					if (index < 0) {
						return 1;
					}
					stdout.printf("%d\n", index);
					return 0;
				case "--key-test":
					var kbefore = workspace_index();
					run_super_page_up();
					GLib.Thread.usleep(1500 * 1000);
					var kafter = workspace_index();
					stdout.printf("%s: key before=%d after=%d\n", TAG, kbefore, kafter);
					return (kafter >= 0 && kafter != kbefore) ? 0 : 1;
				default:
					stderr.printf("%s: unknown arg %s\n", TAG, args[i]);
					usage();
					return 2;
			}
		}
	}

	Posix.system("gsettings set org.gnome.mutter dynamic-workspaces false");
	Posix.system("gsettings set org.gnome.desktop.wm.preferences num-workspaces 4");
	GLib.Thread.usleep(300 * 1000);

	if (!run_preflight()) {
		return 1;
	}
	if (preflight_only && !seat_bar && !seat_overview && !seat_panel
			&& !engineering_hdrag) {
		stdout.printf("%s: preflight-ok\n", TAG);
		return args.length < 2 ? 2 : 0;
	}

	if (seat_bar || seat_overview) {
		string spath;
		int b, a;
		if (!run_seat_overview(out spath, out b, out a)) {
			return 1;
		}
		stdout.printf("%s: seat-ok path=%s before=%d after=%d (not Stop A)\n",
			TAG, spath, b, a);
		if (seat_overview && !seat_bar) {
			return 0;
		}
	}

	if (seat_bar || seat_panel) {
		string spath;
		int b, a;
		if (!run_seat_panel(out spath, out b, out a)) {
			return 1;
		}
		stdout.printf("%s: seat-ok path=%s before=%d after=%d (not Stop A)\n",
			TAG, spath, b, a);
		if (seat_panel && !seat_bar) {
			return 0;
		}
	}

	if (seat_bar) {
		stdout.printf("%s: seat-bar-ok (not Stop A)\n", TAG);
		return 0;
	}

	if (!engineering_hdrag) {
		stderr.printf(
			"%s: miss no drag mode (use --seat-* or --engineering-hdrag)\n",
			TAG);
		return 2;
	}

	int n_ws = -1;
	try {
		var nw = client.call_poll(new OLLMrpc.Request() {
			method = "Meta-Display.get_n_workspaces",
		});
		if (nw.retval.type() == GLib.Type.INT) {
			n_ws = nw.retval.get_int();
		}
	} catch (GLib.Error e) {
		stderr.printf("%s: warn n_workspaces %s\n", TAG, e.message);
	}
	var before = workspace_index();
	if (before < 0) {
		return 1;
	}
	stderr.printf("%s: engineering-hdrag n_workspaces=%d active=%d\n", TAG, n_ws, before);

	int after = before;
	string path = "";

	if (desktop_only) {
		var ov = read_overview_active();
		if (ov == "b true") {
			run_super_overview_toggle();
			GLib.Thread.usleep(1500 * 1000);
		}
		if (drag_changes_ws(before, 240, 400, 800, 400, out after)) {
			path = "desktop";
		} else if (drag_changes_ws(before, 800, 400, 240, 400, out after)) {
			path = "desktop-reverse";
		}
	}

	if (!panel_only && !desktop_only) {
		var ov_out = read_overview_active();
		stderr.printf("%s: overview-active before-open %s\n", TAG, ov_out);
		if (ov_out.index_of("true") >= 0) {
			ydotool_cmd(ydotool_env() + " ydotool key 125:1 125:0");
			GLib.Thread.usleep(1500 * 1000);
		}
		if (!ydotool_overview) {
			Posix.system(
				"busctl --user set-property org.gnome.Shell /org/gnome/Shell "
				+ "org.gnome.Shell OverviewActive b true 2>/dev/null");
			GLib.Thread.usleep(2500 * 1000);
		} else {
			run_super_overview_toggle();
			GLib.Thread.usleep(2000 * 1000);
		}
		stderr.printf("%s: overview-active after-open %s\n", TAG, read_overview_active());
		before = workspace_index();
		if (before < 0) {
			return 1;
		}
	}
	if (!panel_only && !desktop_only) {
		if (drag_changes_ws(before, 800, 400, 240, 400, out after)) {
			path = "overview";
		} else if (drag_changes_ws(before, 240, 400, 800, 400, out after)) {
			path = "overview-reverse";
		}
	}
	if (path.length == 0 && !overview_only && !desktop_only) {
		if (drag_changes_ws(before, 1200, 10, 730, 10, out after)) {
			path = "panel";
		} else if (drag_changes_ws(before, 730, 10, 1200, 10, out after)) {
			path = "panel-reverse";
		}
	}

	if (path.length == 0 || after == before) {
		stderr.printf("%s: miss workspace-unchanged before=%d after=%d\n",
			TAG, before, after);
		return 1;
	}

	stdout.printf(
		"%s: engineering-ok path=%s before=%d after=%d (NOT Stop A; compositor hdrag)\n",
		TAG, path, before, after);
	return 0;
}