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
