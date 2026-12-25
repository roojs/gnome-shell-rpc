		Gee.HashMap<int, Workspace>? workspaces_by_index;
		int cached_n_workspaces = -1;
		int cached_layout_rows = -1;
		int cached_layout_columns = -1;

		public int32 n_workspaces {
			[CCode (cname = "meta_workspace_manager_get_n_workspaces")]
			get {
				if (this.cached_n_workspaces >= 0) {
					return this.cached_n_workspaces;
				}
				var response = Gsr.Client.Rpc.call_value(
					"Meta-WorkspaceManager.get_n_workspaces", this);
				this.cached_n_workspaces = response.retval.get_int();
				return this.cached_n_workspaces;
			}
			/* Stock JS grows WorkspaceTracker._workspaces from
			 * notify::n-workspaces. A read-only property rejects that
			 * update, so remove_workspace is handed undefined. */
			set {
				this.cached_n_workspaces = value;
				this.workspaces_by_index = null;
				this.cached_layout_rows = -1;
				this.cached_layout_columns = -1;
			}
		}

		public int32 layout_rows {
			[CCode (cname = "meta_workspace_manager_get_layout_rows")]
			get {
				if (this.cached_layout_rows >= 0) {
					return this.cached_layout_rows;
				}
				var response = Gsr.Client.Rpc.call_value(
					"Meta-WorkspaceManager.get_layout_rows", this);
				this.cached_layout_rows = response.retval.get_int();
				return this.cached_layout_rows;
			}
			set {
				this.cached_layout_rows = value;
			}
		}

		public int32 layout_columns {
			[CCode (cname = "meta_workspace_manager_get_layout_columns")]
			get {
				if (this.cached_layout_columns >= 0) {
					return this.cached_layout_columns;
				}
				var response = Gsr.Client.Rpc.call_value(
						"Meta-WorkspaceManager.get_layout_columns", this);
				this.cached_layout_columns = response.retval.get_int();
				return this.cached_layout_columns;
			}
			set {
				this.cached_layout_columns = value;
			}
		}

		public void override_workspace_layout(
			DisplayCorner starting_corner,
			bool vertical_layout,
			int32 n_rows,
			int32 n_columns
		) {
			this.cached_layout_rows = -1;
			this.cached_layout_columns = -1;
			Gsr.Client.Rpc.call_value(
				"Meta-WorkspaceManager.override_workspace_layout", this,
				OLLMrpc.args("ibii", (int) starting_corner, vertical_layout,
					(int) n_rows, (int) n_columns));
		}

		public Workspace? get_workspace_by_index(int32 index)
		{
			if (this.workspaces_by_index == null) {
				this.workspaces_by_index =
					new Gee.HashMap<int, Workspace>();
			}
			if (this.workspaces_by_index.has_key((int) index)) {
				return this.workspaces_by_index.get((int) index);
			}
			var response = Gsr.Client.Rpc.call_value(
				"Meta-WorkspaceManager.get_workspace_by_index", this,
				OLLMrpc.args("i", (int) index));
			if (response.retval.type() == GLib.Type.INVALID) {
				return null;
			}
			var ws = (Workspace) response.retval.get_object();
			this.workspaces_by_index.set((int) index, ws);
			return ws;
		}
