namespace Gsr.Client.Rpc
{
	/**
	 * Client RPC session tracking the current main-loop turn for
	 * turn-scoped stub caches.
	 */
	public class Session : OLLMrpc.Client.SocketSession
	{
		public uint64 turn = 1;
		private uint turn_idle = 0;

		public Session(string socket_path)
		{
			base("", "", socket_path);
		}

		construct {
			this.invoke.connect((call) => {
				this.turn++;
			});
			this.notification.connect((notif) => {
				switch (notif.method) {
					case "notify::allocation":
					case "notify::width":
					case "notify::height":
					case "notify::x":
					case "notify::y":
						this.turn++;
						return;

					default:
						break;
				}
				if (!notif.method.has_prefix("notify::")) {
					this.turn++;
				}
			});
		}

		public override OLLMrpc.Response call_poll(OLLMrpc.Request request) throws GLib.Error
		{
			if (this.turn_idle != 0) {
				return base.call_poll(request);
			}
			this.turn_idle = GLib.Idle.add(() => {
				this.turn_idle = 0;
				this.turn++;
				return GLib.Source.REMOVE;
			});
			return base.call_poll(request);
		}
	}
}
