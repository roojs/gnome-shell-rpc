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
	public interface ApplicationInterface : GLib.Object
	{
		/**
		 * Checks if help flag (--help or -h) is present in command-line arguments.
		 *
		 * @param args Command-line arguments array
		 * @return true if help flag is found, false otherwise
		 */
		public bool check_help_arg(string[] args)
		{
			foreach (var arg in args) {
				if (arg == "--help" || arg == "-h") {
					return true;
				}
			}
			return false;
		}

		/**
		 * Returns custom help text for this application.
		 * If 'help' property is set, outputs it (with {ARG} replaced) followed by
		 * auto-generated options from GLib's OptionContext.
		 *
		 * @param help_text Custom help text (may contain {ARG} placeholder)
		 * @param program_name The program name (args[0]) to use in help text
		 * @param opt_context OptionContext to extract options from
		 * @return Custom help text string, or null if help_text is empty
		 */
		public string? get_help_text(
			string help_text,
			string program_name,
			GLib.OptionContext opt_context
		) {
			if (help_text == "") {
				return null;
			}

			// Extract only the options section (skip usage line)
			// Find the first section header (e.g., "Help Options:" or "Application Options:")
			var lines = opt_context.get_help(false, null).split("\n");
			string options_text = "";
			bool found_options = false;
			foreach (string line in lines) {
				if (!found_options && line.has_suffix("Options:")) {
					found_options = true;
				}
				if (found_options) {
					options_text += "\n" + line;
				}
			}

			// Output custom help (without options) + auto-generated options
			return help_text.replace("{ARG}", program_name) + "\n" + options_text;
		}
	}
}
