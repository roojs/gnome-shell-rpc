#!/usr/bin/env bash
# Run the live seat bar from the **host**: QEMU tablet pointer + SSH checks on the VM.
# Use when guest `ydotool mousemove --absolute` does not move Y (SSH/uinput quirk).
#
#   ./tests/live-session/live-seat-cube-bar-host.sh
#
# Env: GSR_VIRSH_DOMAIN, GSR_VIRSH_URI, GSR_VM_SSH (default alan@192.168.122.115)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TAG=live-seat-cube-bar-host
VM="${GSR_VM_SSH:-alan@192.168.122.115}"
REMOTE_ROOT="${GSR_VM_REPO:-/home/alan/gitlive/gnome-shell-rpc}"
HARNESS="${GSR_LIVE_CUBE_HARNESS:-$REMOTE_ROOT/build/tests/live-session/live-panel-cube-stop-a}"
TABLET="$ROOT/tests/live-session/virsh-tablet-hdrag.sh"

fail() {
	echo "$TAG: seat-miss $*" >&2
	exit 1
}

ssh_vm() {
	ssh -o BatchMode=yes "$VM" \
		"export WAYLAND_DISPLAY=\${WAYLAND_DISPLAY:-wayland-0} \
		XDG_RUNTIME_DIR=\${XDG_RUNTIME_DIR:-/run/user/1000} \
		MUTTER_RPC_SOCKET=\${MUTTER_RPC_SOCKET:-/run/user/1000/mutter-rpc.sock} \
		YDOTOOL_SOCKET=\${YDOTOOL_SOCKET:-/tmp/ydotool.sock} \
		DBUS_SESSION_BUS_ADDRESS=\${DBUS_SESSION_BUS_ADDRESS:-unix:path=/run/user/1000/bus}; $*"
}

echo "$TAG: preflight (VM)"
if ! ssh_vm "\"$HARNESS\" --preflight"; then
	fail "preflight"
fi

open_overview() {
	ssh_vm 'ov=$(busctl --user get-property org.gnome.Shell /org/gnome/Shell org.gnome.Shell OverviewActive 2>/dev/null || true);
	if echo "$ov" | grep -q true; then
		env YDOTOOL_SOCKET=${YDOTOOL_SOCKET:-/tmp/ydotool.sock} ydotool key 125:1 125:0;
		sleep 1.5;
	fi;
	env YDOTOOL_SOCKET=${YDOTOOL_SOCKET:-/tmp/ydotool.sock} ydotool key 125:1 125:0;
	sleep 2;
	busctl --user get-property org.gnome.Shell /org/gnome/Shell org.gnome.Shell OverviewActive'
}

ws_index() {
	ssh_vm "\"$HARNESS\" --ws-only"
}

echo "$TAG: seat overview (virsh tablet)"
ov=$(open_overview)
echo "$TAG: OverviewActive=$ov"
if ! echo "$ov" | grep -q 'true'; then
	fail "overview-not-open"
fi
before=$(ws_index)
for geom in "800 400 240 400" "240 400 800 400"; do
	set -- $geom
	"$TABLET" "$1" "$2" "$3" "$4"
	sleep 2.5
	after=$(ws_index)
	ov2=$(ssh_vm 'busctl --user get-property org.gnome.Shell /org/gnome/Shell org.gnome.Shell OverviewActive')
	echo "$TAG: overview try geom=$geom OverviewActive=$ov2 before=$before after=$after"
	if echo "$ov2" | grep -q 'true' && [[ "$before" != "$after" ]]; then
		break
	fi
done
if [[ "$before" == "$after" ]]; then
	fail "overview-workspace-unchanged before=$before after=$after"
fi
echo "$TAG: seat-ok overview before=$before after=$after (not Stop A)"

echo "$TAG: seat desktop drag (virsh tablet, NORMAL mode)"
ssh_vm 'for i in 1 2 3 4 5; do
	ov=$(busctl --user get-property org.gnome.Shell /org/gnome/Shell org.gnome.Shell OverviewActive 2>/dev/null || true);
	echo "$ov" | grep -q "false" && break;
	env YDOTOOL_SOCKET=${YDOTOOL_SOCKET:-/tmp/ydotool.sock} ydotool key 125:1 125:0;
	sleep 1.2;
done'
sleep 1
before=$(ws_index)
after=$before
for geom in "240 400 800 400" "800 400 240 400"; do
	set -- $geom
	"$TABLET" "$1" "$2" "$3" "$4"
	sleep 2.5
	after=$(ws_index)
	echo "$TAG: desktop try geom=$geom before=$before after=$after"
	[[ "$before" != "$after" ]] && break
done
if [[ "$before" == "$after" ]]; then
	fail "desktop-workspace-unchanged before=$before after=$after"
fi
echo "$TAG: seat-ok desktop-y400 before=$before after=$after (not Stop A)"
echo "$TAG: seat-bar-ok (not Stop A — Alan still confirms on login pan)"