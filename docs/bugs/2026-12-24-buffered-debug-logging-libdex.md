# Buffered `--debug` logging via `libdex-1`

**User goal:** keep `--debug` visibility during hot RPC loops (such as Desktop Cube drags in [`2026-12-24-desktop-cube-motion-and-caching.md`](2026-12-24-desktop-cube-motion-and-caching.md)) without stalling the main thread on per-line synchronous `stderr` and disk `flush()` writes.

**Status:** IMPLEMENTED (`✔️`, awaiting user confirmation to close) — applied 2026-12-24.

## Problem

- `OLLMrpc.Client.SocketSession` (`debug = true` in `src/client/rpc/namespace.vala`), `invoke ENTER/REPLY`, and server `recv id=...` (`src/server/rpc/Connection.vala`) all route through `Gsr.ApplicationInterface.debug_log()` (`src/ApplicationInterface.vala`).
- When `Gsr.debug_on` is `true`, every log line (~3–4 lines per RPC → ~600–800 lines per pointer `MOTION` event) currently executes synchronously on the main thread:
  - Allocates `new GLib.DateTime.now_local().format("%H:%M:%S.%f")`.
  - Calls `GLib.stderr.printf(...)` (blocking on pipe / terminal / journald).
  - Calls `debug_log_file.puts(...)` and `debug_log_file.flush()` (unbuffered per-line `write()` syscall).

## Design

- 🔷 ✔️ Move debug logging out of `ApplicationInterface` into its own class and file: `Gsr.Debug` in `src/Debug.vala` (including `Gsr.debug_on` and `Gsr.debug_critical_enabled`).
- 🔷 ✔️ Remove `debug_log()`, `debug_log_file`, `debug_log_in_progress`, `debug_on`, and `debug_critical_enabled` from `src/ApplicationInterface.vala`; update all 8 callers to invoke `Gsr.Debug.log(...)` directly.
- 🔷 ✔️ Use `libdex-1` (`libdex-dev` 0.10.0, ships `/usr/share/vala/vapi/libdex-1.vapi`) with one `Dex.ThreadPoolScheduler` fiber dripping a single `GLib.StringBuilder` buffer every 100 ms to `stderr` and `~/.cache/gnome-shell-rpc/<app_id>.debug.log`.
- 🔷 ✔️ Boot `Dex.init()` at startup in `src/server/Main.vala` and `src/client/Application.vala` so `libdex` is initialized on the main thread from process start.
- 🔷 ✔️ Flush on clean exit via `Posix.atexit` (non-capturing lambda) and synchronously inside `Debug.write()` on `LEVEL_CRITICAL` / `LEVEL_ERROR`.
- ℹ️ Verified `libdex-1` notes from the reverted prototype:
  - `dex_init()` is guarded by `g_once_init_enter` (thread-safe and idempotent).
  - `Dex.Timeout.msec(100).await()` rejects with `Dex.Error.TIMED_OUT` when the timer fires, so the fiber loop continues on `Dex.Error.TIMED_OUT` and breaks on any other error.
  - `GLib.error()` passes `LEVEL_ERROR | FLAG_FATAL`; `level.to_string()` returns `null` unless masked with `(level & GLib.LogLevelFlags.LEVEL_MASK)`.

## Proposed changes

### 1. `src/Debug.vala` — new buffered debug log writer class

**Why:** Owns the entire debug logging path (`debug_on`, `debug_critical_enabled`, quiet critical/error output, single `GLib.StringBuilder` buffer, `Dex.ThreadPoolScheduler` drip fiber, and exit/fatal flushing) with one singleton instance (`Debug.instance`) instead of scattered namespace statics.

#### Add (`src/Debug.vala`)
```vala
namespace Gsr
{
	/**
	 * Enable debug output (show all log messages).
	 * Set to true to see all log messages, false to only see critical warnings.
	 */
	public static bool debug_on = false;

	/**
	 * Enable treating critical warnings as errors (abort on critical warnings).
	 * Set to true to cause the program to abort on critical warnings.
	 */
	public static bool debug_critical_enabled = false;

	/**
	 * Buffered debug log writer backed by a {@link Dex.ThreadPoolScheduler}
	 * fiber so logging never stalls the main thread on per-line disk or
	 * stderr flushes.
	 *
	 * == Example ==
	 *
	 * {{{
	 * GLib.Log.set_default_handler((dom, lvl, msg) => {
	 *     Gsr.Debug.log("org.gnome.ShellRpc", dom, lvl, msg);
	 * });
	 * }}}
	 */
	public class Debug : GLib.Object
	{
		private static Debug? instance = null;

		private GLib.FileStream? file = null;
		private GLib.StringBuilder buf = new GLib.StringBuilder.sized(16384);
		private GLib.Mutex buf_mutex;
		private GLib.Mutex io_mutex;
		private int64 tz_offset_us;
		private bool in_progress = false;

		/**
		 * Route a GLib log record through quiet stderr output (critical or
		 * error only) or the buffered {@link Debug} singleton when
		 * {@link Gsr.debug_on} is set.
		 *
		 * @param app_id application identifier used for the cache log filename
		 * @param in_domain log domain, or null
		 * @param level GLib log level flags
		 * @param message log message text
		 */
		public static void log(
			string app_id,
			string? in_domain,
			GLib.LogLevelFlags level,
			string message
		) {
			var is_critical = (level & GLib.LogLevelFlags.LEVEL_CRITICAL) != 0;
			var is_error = (level & GLib.LogLevelFlags.LEVEL_ERROR) != 0;
			if (!debug_on && !is_critical && !is_error) {
				return;
			}

			var domain = in_domain == null ? "" : in_domain;

			if (!debug_on) {
				var ts = (new GLib.DateTime.now_local()).format("%H:%M:%S.%f");
				var level_name = (level & GLib.LogLevelFlags.LEVEL_MASK).to_string();
				GLib.stderr.printf("%s: %s : %s : %s\n", ts, level_name, domain, message);
				if (is_error) {
					GLib.stderr.flush();
				}
				if (is_critical && debug_critical_enabled) {
					GLib.error("Critical warning: [" + domain + "] " + message);
				}
				return;
			}

			if (Debug.instance == null) {
				new Debug(app_id);
				Posix.atexit(() => {
					Debug.instance.flush();
				});
			}

			Debug.instance.write(domain, level, message);

			if (is_critical && debug_critical_enabled) {
				GLib.error("Critical warning: [" + domain + "] " + message);
			}
		}

		/**
		 * Open the per-application debug log under
		 * ''~/.cache/gnome-shell-rpc/'' and spawn the background
		 * {@link Dex.ThreadPoolScheduler} drip fiber.
		 *
		 * @param app_id application identifier used for the log filename
		 */
		public Debug(string app_id)
		{
			this.in_progress = true;
			Debug.instance = this;
			this.tz_offset_us = (new GLib.DateTime.now_local()).get_utc_offset();
			var log_dir = GLib.Path.build_filename(
				GLib.Environment.get_home_dir(), ".cache", "gnome-shell-rpc");
			if (!GLib.FileUtils.test(log_dir, GLib.FileTest.IS_DIR)) {
				GLib.DirUtils.create_with_parents(log_dir, 0755);
			}
			this.file = GLib.FileStream.open(
				GLib.Path.build_filename(log_dir, app_id + ".debug.log"), "w");
			if (this.file == null) {
				GLib.stderr.printf("ERROR: FAILED TO OPEN DEBUG LOG FILE: Unable to open file stream\n");
			}
			Dex.init();
			Dex.ThreadPoolScheduler.get_default().spawn(0, () => {
				while (true) {
					try {
						new Dex.Timeout.msec(100).await();
					} catch (GLib.Error e) {
						if (!(e is Dex.Error.TIMED_OUT)) {
							break;
						}
					}
					this.flush();
				}
				return null;
			}).disown();
			this.in_progress = false;
		}

		/**
		 * Format and append one log entry to the in-memory buffer, flushing
		 * immediately on critical or fatal levels.
		 *
		 * @param domain log domain (empty string when unset)
		 * @param level GLib log level flags
		 * @param message log message text
		 */
		public void write(string domain, GLib.LogLevelFlags level, string message)
		{
			if (this.in_progress) {
				return;
			}
			var is_critical = (level & GLib.LogLevelFlags.LEVEL_CRITICAL) != 0;
			var is_error = (level & GLib.LogLevelFlags.LEVEL_ERROR) != 0;
			var now_us = GLib.get_real_time() + this.tz_offset_us;
			var raw_sec = (now_us / 1000000) % 86400;
			var sec_of_day = raw_sec < 0 ? raw_sec + 86400 : raw_sec;
			var raw_usec = now_us % 1000000;
			var usec = raw_usec < 0 ? raw_usec + 1000000 : raw_usec;
			var level_name = (level & GLib.LogLevelFlags.LEVEL_MASK).to_string();

			this.buf_mutex.lock();
			if (is_critical || is_error || this.buf.len < 16 * 1024 * 1024) {
				this.buf.append_printf("%02d:%02d:%02d.%06d: %s : %s : %s\n",
					(int) (sec_of_day / 3600), (int) ((sec_of_day % 3600) / 60),
					(int) (sec_of_day % 60), (int) usec, level_name, domain, message);
			}
			this.buf_mutex.unlock();

			if (is_critical || is_error) {
				this.flush();
			}
		}

		/**
		 * Swap the pending buffer out and write it to stderr and the log file.
		 */
		public void flush()
		{
			this.buf_mutex.lock();
			if (this.buf.len == 0) {
				this.buf_mutex.unlock();
				return;
			}
			var chunk = (owned) this.buf;
			this.buf = new GLib.StringBuilder.sized(16384);
			this.buf_mutex.unlock();

			this.io_mutex.lock();
			GLib.stderr.puts(chunk.str);
			GLib.stderr.flush();
			if (this.file != null) {
				this.file.puts(chunk.str);
				this.file.flush();
			}
			this.io_mutex.unlock();
		}
	}
}
```

### 2. `src/ApplicationInterface.vala` — remove `debug_log()` and debug globals

**Why:** Logging now lives entirely in `Gsr.Debug`; `ApplicationInterface` only keeps CLI help helpers (`check_help_arg`, `get_help_text`).

#### Remove (`src/ApplicationInterface.vala`)
```vala
namespace Gsr
{
	// Static storage for debug logging
	private static GLib.FileStream? debug_log_file = null;
	private static bool debug_log_in_progress = false;

	/**
	 * Enable debug output (show all log messages).
	 * Set to true to see all log messages, false to only see critical warnings.
	 */
	public static bool debug_on = false;

	/**
	 * Enable treating critical warnings as errors (abort on critical warnings).
	 * Set to true to cause the program to abort on critical warnings.
	 */
	public static bool debug_critical_enabled = false;

	/**
	 * Shared surface for gnome-shell-rpc applications.
	 *
	 * Apps implement this interface, parse {@code --debug} via
	 * {@link GLib.OptionEntry}, set {@link Gsr.debug_on}, and install
	 * a log handler that calls {@link debug_log}.
	 *
	 * == Example ==
	 *
	 * {{{
	 * public class Application : GLib.Application, ApplicationInterface
	 * {
	 *     private static bool opt_debug = false;
	 *
	 *     protected override int command_line(GLib.ApplicationCommandLine cl)
	 *     {
	 *         // … OptionContext.parse …
	 *         Gsr.debug_on = opt_debug;
	 *         GLib.Log.set_default_handler((dom, lvl, msg) => {
	 *             ApplicationInterface.debug_log(
	 *                 this.get_application_id(), dom, lvl, msg);
	 *         });
	 *         return 0;
	 *     }
	 * }
	 * }}}
	 */
```

#### Replace with (`src/ApplicationInterface.vala`)
```vala
namespace Gsr
{
	/**
	 * Shared CLI help helpers for gnome-shell-rpc applications.
	 *
	 * Apps implement this interface for {@link check_help_arg} and
	 * {@link get_help_text}, and route GLib logging through
	 * {@link Gsr.Debug.log}.
	 *
	 * == Example ==
	 *
	 * {{{
	 * public class Application : GLib.Application, ApplicationInterface
	 * {
	 *     protected override int command_line(GLib.ApplicationCommandLine cl)
	 *     {
	 *         if (this.check_help_arg(cl.get_arguments())) {
	 *             return 0;
	 *         }
	 *         return 0;
	 *     }
	 * }
	 * }}}
	 */
```

#### Remove (`src/ApplicationInterface.vala`)
```vala
		/**
		 * Debug logging. Stderr gets debug output only when
		 * {@link Gsr.debug_on} is set, plus critical warnings.
		 * The cache file ~/.cache/gnome-shell-rpc/{app_id}.debug.log is
		 * opened only when debug is on.
		 *
		 * @param app_id The application ID to use for the log file name
		 * @param in_domain The log domain (can be null)
		 * @param level The log level
		 * @param message The log message
		 */
		protected static void debug_log(
			string app_id,
			string? in_domain,
			GLib.LogLevelFlags level,
			string message
		) {
			// Prevent recursive logging if an error occurs during logging
			if (debug_log_in_progress) {
				return;
			}

			var is_critical = (level & GLib.LogLevelFlags.LEVEL_CRITICAL) != 0;
			if (!debug_on && !is_critical) {
				return;
			}

			// Generate timestamp only for messages that will be logged.
			var timestamp = (new GLib.DateTime.now_local()).format("%H:%M:%S.%f");
			bool should_output = debug_on || is_critical;

			if (should_output) {
				// Write to stderr for immediate console output.
				// A fatal log aborts when this handler returns, and abort
				// does not flush stdio, so the error line is flushed here.
				GLib.stderr.printf(
					timestamp + ": " + level.to_string() + " : "
						+ (in_domain == null ? "" : in_domain) + " : "
						+ message + "\n"
				);
				if ((level & GLib.LogLevelFlags.LEVEL_ERROR) != 0) {
					GLib.stderr.flush();
				}
			}

			// Handle critical errors if debug_critical is enabled
			if (is_critical && debug_critical_enabled) {
				GLib.error(
					"Critical warning: [" + (in_domain ?? "") + "] " + message
				);
			}
			if (!debug_on) {
				return;
			}
			debug_log_in_progress = true;

			// Open log file lazily on first use (using FileStream to avoid GIO initialization deadlock)
			if (debug_log_file == null) {
				var log_dir = GLib.Path.build_filename(
					GLib.Environment.get_home_dir(),
					".cache",
					"gnome-shell-rpc"
				);
				var log_file_path = GLib.Path.build_filename(
					log_dir,
					app_id + ".debug.log"
				);

				if (!GLib.FileUtils.test(log_dir, GLib.FileTest.IS_DIR)) {
					GLib.DirUtils.create_with_parents(log_dir, 0755);
				}

				// Open file in write mode (truncates existing file) using FileStream (doesn't require GIO initialization)
				debug_log_file = GLib.FileStream.open(log_file_path, "w");
				if (debug_log_file == null) {
					GLib.stderr.printf(
						"ERROR: FAILED TO OPEN DEBUG LOG FILE: Unable to open file stream\n"
					);
					debug_log_in_progress = false;
					return;
				}
			}

			// Write to log file
			try {
				if (debug_log_file != null) {
					debug_log_file.puts(
						timestamp + ": " + level.to_string() + " : "
							+ message + "\n"
					);
					debug_log_file.flush();
				}
			} catch (GLib.Error e) {
				GLib.stderr.printf(
					"ERROR: FAILED TO WRITE TO DEBUG LOG FILE: " + e.message + "\n"
				);
			}
			debug_log_in_progress = false;
		}
```

### 3. Update the 8 callers and boot `Dex.init()` at startup

**Why:** Switch all 8 log handlers from `ApplicationInterface.debug_log(...)` to `Gsr.Debug.log(...)`, and call `Dex.init()` at process start in `gsr-server` and `gsr-client`/`gsr-smoke`.

#### Remove (`src/server/Main.vala`)
```vala
			GLib.stderr.printf("started\n");
			GLib.stderr.flush();

			CompositorApp.opt_debug = false;
			CompositorApp.opt_debug_critical = false;

			GLib.Log.set_default_handler((dom, lvl, msg) => {
				ApplicationInterface.debug_log(
					"mutter-rpc", dom, lvl, msg
				);
			});
```

#### Replace with (`src/server/Main.vala`)
```vala
			GLib.stderr.printf("started\n");
			GLib.stderr.flush();

			Dex.init();

			CompositorApp.opt_debug = false;
			CompositorApp.opt_debug_critical = false;

			GLib.Log.set_default_handler((dom, lvl, msg) => {
				Gsr.Debug.log("mutter-rpc", dom, lvl, msg);
			});
```

#### Remove (`src/client/Application.vala`)
```vala
			GLib.Log.set_default_handler((dom, lvl, msg) => {
				Gsr.ApplicationInterface.debug_log(
					this.get_application_id(), dom, lvl, msg
				);
			});
```

#### Replace with (`src/client/Application.vala`)
```vala
			Dex.init();

			GLib.Log.set_default_handler((dom, lvl, msg) => {
				Gsr.Debug.log(this.get_application_id(), dom, lvl, msg);
			});
```

#### Remove (remaining 6 apps: `src/generator/Application.vala`, `tests/ollm-demo-client/Application.vala`, `tests/gjs-embed/Application.vala`, `tests/gi-rpc-echo/Application.vala`, `tests/fake-shell/Application.vala`, and `tests/gi-rpc-mock/Application.vala` with `Application.APP_ID`)
```vala
			GLib.Log.set_default_handler((dom, lvl, msg) => {
				Gsr.ApplicationInterface.debug_log(
					this.get_application_id(), dom, lvl, msg
				);
			});
```

#### Replace with (remaining 6 apps)
```vala
			GLib.Log.set_default_handler((dom, lvl, msg) => {
				Gsr.Debug.log(this.get_application_id(), dom, lvl, msg);
			});
```
*(In `tests/gi-rpc-mock/Application.vala`, pass `Application.APP_ID` instead of `this.get_application_id()`.)*

### 4. Build & packaging — compile `src/Debug.vala` and link `libdex-1`

**Why:** Every executable that uses `Gsr.Debug` needs `src/Debug.vala`, `libdex-1`, and `--pkg=posix`.

#### Remove (`meson.build`)
```meson
ocrpc_rpath = ''

vapigen = find_program('vapigen', required: true)
```

#### Replace with (`meson.build`)
```meson
ocrpc_rpath = ''

libdex_dep = dependency('libdex-1')
libdex_vala_args = ['--pkg=libdex-1', '--pkg=posix']

vapigen = find_program('vapigen', required: true)
```

#### Add (each of the 8 target `meson.build` files)
- In `src/client/meson.build` (`gsr-client`, `gsr-smoke`), `src/server/meson.build` (`gsr-server`), `src/generator/meson.build` (`gi-stub-gen`), `tests/gi-rpc-echo/meson.build` (`gi-rpc-echo`), `tests/gi-rpc-mock/meson.build` (`gi-rpc-mock`), `tests/fake-shell/meson.build` (`fake-shell`), `tests/ollm-demo-client/meson.build` (`rpc-client`), and `tests/gjs-embed/meson.build` (`gjs-embed`):
  - Add `meson.project_source_root() / 'src' / 'Debug.vala'` right next to `ApplicationInterface.vala`.
  - Append `libdex_dep` to `dependencies` and `libdex_vala_args` to `vala_args`.

#### Add (`debian/control` & `packaging/rpm/gnome-shell-rpc.spec`)
- `debian/control`: add `libdex-dev,` under `Build-Depends:`.
- `packaging/rpm/gnome-shell-rpc.spec`: add `BuildRequires: pkgconfig(libdex-1)`.

## Verification plan (after approval)

- 🔷 ✔️ `meson setup build --reconfigure && ninja -C build` clean across all targets (238/238 OK).
- 🔷 ✔️ Verify short-lived `--debug` (`gi-stub-gen --debug`) flushes to both stderr and `~/.cache/gnome-shell-rpc/org.gnome.ShellRpc.GiStubGen.debug.log` via `Posix.atexit`.
- 🔷 ✔️ Verify live `--debug` daemon (`gi-rpc-mock --debug`) drips lines to `~/.cache/gnome-shell-rpc/org.gnome.ShellRpc.GiRpcMock.debug.log` and stderr while running (before exit).
- 🔷 ✔️ Run `meson test -C build --no-rebuild` with no new failures (59 OK including standalone `subscription-boxed-lease-return`, 29 expected fail, same 4 pre-existing env/gate fails).

## LLM efforts

- 2026-12-24. Installed `libdex-dev` on host (ships `libdex-1.vapi`) and prototyped a `Dex.ThreadPoolScheduler` 100 ms drip fiber in `src/ApplicationInterface.vala`. Verified live background dripping on `gi-rpc-mock --debug` and exit flush on `gi-stub-gen --debug`, then reverted all 14 files back to clean post-Phase-1 state (`ninja -C build` 230/230 OK). Revised proposal to move all debug logging into `Gsr.Debug` (`src/Debug.vala`), remove `debug_log()` and debug globals from `src/ApplicationInterface.vala`, and point all 8 callers directly to `Gsr.Debug.log(...)`.
- 2026-12-24. Applied approved `Gsr.Debug` proposal (`src/Debug.vala`, thinned `src/ApplicationInterface.vala`, 8 callers, `Dex.init()` in `Main.vala`/`Application.vala`, Meson/packaging). `meson setup build --reconfigure && ninja -C build` 238/238 OK; short-lived `gi-stub-gen --debug` exit flush OK; live `gi-rpc-mock --debug` background drip OK; `meson test` baseline unchanged.
