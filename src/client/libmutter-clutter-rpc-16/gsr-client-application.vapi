[CCode (cheader_filename = "gsr-client-application.h", cprefix = "GsrClient", lower_case_cprefix = "gsr_client_")]
namespace Gsr.Client {
	[Compact]
	[CCode (cname = "GsrClientApplication", free_function = "")]
	public class Application {
		[CCode (cname = "gsr_client_application_replace_alt_f2")]
		public static void replace_alt_f2();
	}
}
