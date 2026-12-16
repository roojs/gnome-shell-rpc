/**
 * Engineering probe on a live gsr-client session. A workspace change
 * here does not replace checking the rotation on the VM console.
 *
 *   YDOTOOL_SOCKET=/tmp/ydotool.sock \
 *   MUTTER_RPC_SOCKET=$XDG_RUNTIME_DIR/mutter-rpc.sock \
 *   WAYLAND_DISPLAY=wayland-0 \
 *   ./build/tests/live-session/live-panel-cube-stop-a
 */

private const string TAG = "live-panel-cube-stop-a";

private static OLLMrpc.Client.SocketSession? ws_client;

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
	return "env YDOTOOL_SOCKET=" + GLib.Shell.quote(socket);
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
	var st = Posix.system(sh);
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
	/* Button flags: 0x40 is down only, 0x80 is up only.
	 * 0xC0 is a complete click even with the old ":1"/":0" suffix. */
	var sh = "%s ydotool mousemove -a -x %d -y %d && sleep 0.1 && ".printf(
		env, x0, y);
	sh += "%s ydotool click 0x40 || exit $?; ".printf(env);
	var release = env + " ydotool click 0x80";
	sh += "trap %s EXIT; sleep 0.1 && ".printf(GLib.Shell.quote(release));
	var step = x0 > x1 ? -40 : 40;
	for (int x = x0 + step; step > 0 ? x <= x1 : x >= x1; x += step) {
		sh += "%s ydotool mousemove -a -x %d -y %d && sleep 0.06 && ".printf(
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

private static bool drag_changes_ws(int before, double x0, double y0, double x1, double y1, out int after)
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
	/* KEY_SUPER 125, KEY_PAGEUP 104 on the VM layout. */
	var sh = "%s ydotool key 125:1 104:1 104:0 125:0".printf(env);
	return ydotool_cmd(sh);
}

private static int run_super_overview_toggle()
{
	var env = ydotool_env();
	var sh = "%s ydotool key 125:1 125:0".printf(env);
	return ydotool_cmd(sh);
}

public int main(string[] args)
{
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
	if (args.length >= 2 && args[1] == "--ws-only") {
		var index = workspace_index();
		if (index < 0) {
			return 1;
		}
		stdout.printf("%d\n", index);
		return 0;
	}

	Posix.system("gsettings set org.gnome.mutter dynamic-workspaces false");
	Posix.system("gsettings set org.gnome.desktop.wm.preferences num-workspaces 4");
	GLib.Thread.usleep(500 * 1000);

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
	stderr.printf("%s: n_workspaces=%d active=%d\n", TAG, n_ws, before);

	if (args.length >= 2 && args[1] == "--key-test") {
		run_super_page_up();
		GLib.Thread.usleep(1500 * 1000);
		var kafter = workspace_index();
		stdout.printf("%s: key before=%d after=%d\n", TAG, before, kafter);
		return (kafter >= 0 && kafter != before) ? 0 : 1;
	}

	int after = before;
	string path = "";
	bool panel_only = false;
	bool overview_only = false;
	bool desktop_only = false;
	bool ydotool_overview = false;
	for (int i = 1; i < args.length; i++) {
		if (args[i] == "--panel-only") {
			panel_only = true;
		} else if (args[i] == "--overview-only") {
			overview_only = true;
		} else if (args[i] == "--desktop-only") {
			desktop_only = true;
		} else if (args[i] == "--ydotool-overview") {
			ydotool_overview = true;
			overview_only = true;
		}
	}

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
		var sh = "busctl --user get-property org.gnome.Shell /org/gnome/Shell "
			+ "org.gnome.Shell OverviewActive 2>/dev/null";
		int ov_status = 0;
		string ov_out = "";
		string ov_err = "";
		try {
			Process.spawn_command_line_sync(
				sh, out ov_out, out ov_err, out ov_status);
		} catch (GLib.Error e) {
			stderr.printf("%s: warn overview-active %s\n", TAG, e.message);
		}
		stderr.printf("%s: overview-active before-open %s\n", TAG, ov_out.strip());
		if (ov_out.index_of("true") >= 0 && !ydotool_overview) {
			/* Startup overview breaks compositor hdrag until toggled; seat path keeps it. */
			ydotool_cmd(ydotool_env() + " ydotool key 125:1 125:0");
			GLib.Thread.usleep(1500 * 1000);
			ov_out = "";
			try {
				Process.spawn_command_line_sync(
					sh, out ov_out, out ov_err, out ov_status);
			} catch (GLib.Error e) {
				/* already logged */
			}
			stderr.printf("%s: overview-active after-desk %s\n", TAG, ov_out.strip());
		}
		if (ydotool_overview) {
			if (ov_out.index_of("true") < 0) {
				run_super_overview_toggle();
				GLib.Thread.usleep(2000 * 1000);
			}
		} else {
			Posix.system(
				"busctl --user set-property org.gnome.Shell /org/gnome/Shell "
				+ "org.gnome.Shell OverviewActive b true 2>/dev/null");
			GLib.Thread.usleep(2500 * 1000);
		}
		ov_out = "";
		try {
			Process.spawn_command_line_sync(
				sh, out ov_out, out ov_err, out ov_status);
		} catch (GLib.Error e) {
			/* already logged */
		}
		stderr.printf("%s: overview-active after-open %s\n", TAG, ov_out.strip());
		if (ydotool_overview && ov_out.strip() != "b true") {
			stderr.printf("%s: miss overview-not-open\n", TAG);
			return 1;
		}
		before = workspace_index();
		if (before < 0) {
			return 1;
		}
	}
	if (!panel_only && !desktop_only) {
		if (ydotool_overview) {
			if (ydotool_hdrag_changes_ws(before, 800, 400, 240, 400, out after)) {
				path = "overview-ydotool";
			} else if (read_overview_active() == "b true"
					&& ydotool_hdrag_changes_ws(before, 240, 400, 800, 400, out after)) {
				path = "overview-ydotool-reverse";
			}
			var overview_after = read_overview_active();
			stderr.printf("%s: overview-active after-ydotool %s\n", TAG, overview_after);
			if (overview_after != "b true") {
				stderr.printf("%s: miss overview-closed before=%d after=%d\n", TAG, before, after);
				return 1;
			}
		} else if (drag_changes_ws(before, 800, 400, 240, 400, out after)) {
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
		} else if (drag_changes_ws(before, 1200, 10, 400, 10, out after)) {
			path = "panel-short";
		}
	}

	if (path.length == 0 || after == before) {
		stderr.printf("%s: miss workspace-unchanged before=%d after=%d\n",
			TAG, before, after);
		return 1;
	}

	stdout.printf("%s: ok path=%s before=%d after=%d\n", TAG, path, before, after);
	return 0;
}