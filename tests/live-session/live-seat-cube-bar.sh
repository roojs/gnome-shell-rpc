#!/usr/bin/env bash
# Live VM seat-path bar for Desktop Cube. Fails before manual retest is worthwhile.
# See tests/live-session/README.md
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TAG=live-seat-cube-bar
HARNESS="${GSR_LIVE_CUBE_HARNESS:-$ROOT/build/tests/live-session/live-panel-cube-stop-a}"

if [[ ! -x "$HARNESS" ]]; then
	echo "$TAG: miss harness not built: $HARNESS" >&2
	echo "  meson compile -C build tests/live-session/live-panel-cube-stop-a" >&2
	exit 2
fi

export MUTTER_RPC_SOCKET="${MUTTER_RPC_SOCKET:-${XDG_RUNTIME_DIR:-}/mutter-rpc.sock}"
export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
export YDOTOOL_SOCKET="${YDOTOOL_SOCKET:-/tmp/ydotool.sock}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/bus}"

fail() {
	echo "$TAG: seat-miss $*" >&2
	exit 1
}

echo "$TAG: preflight"
pref_out="$("$HARNESS" --preflight 2>&1)" || pre_st=$?
if [[ "${pre_st:-0}" != 0 ]]; then
	echo "$pref_out"
	if echo "$pref_out" | grep -q 'ydotool pointer y stuck'; then
		echo "$TAG: hint run ./tests/live-session/live-seat-cube-bar-host.sh from the dev host (QEMU tablet)" >&2
	fi
	fail "preflight"
fi
echo "$pref_out"

echo "$TAG: seat overview (ydotool)"
if ! "$HARNESS" --seat-overview; then
	fail "seat-overview"
fi

echo "$TAG: seat panel (ydotool)"
if ! "$HARNESS" --seat-panel; then
	fail "seat-panel"
fi

DOM="${GSR_VIRSH_DOMAIN:-ubuntu26.04}"
if command -v virsh >/dev/null 2>&1 \
	&& virsh -c qemu:///system domstate "$DOM" 2>/dev/null | grep -q running; then
	TMP="${TMPDIR:-/tmp}/gsr-seat-frame-$$"
	mkdir -p "$TMP"
	trap 'rm -rf "$TMP"' EXIT
	echo "$TAG: scanout motion probe (host virsh during seat overview drag)"
	(
		sleep 0.5
		"$HARNESS" --seat-overview >/dev/null 2>&1 || true
	) &
	HID=$!
	MAX_DIFF=0
	for i in $(seq 1 25); do
		sleep 0.15
		OUT="$TMP/f$i.ppm"
		if virsh -c qemu:///system screenshot "$DOM" "$OUT" 2>/dev/null; then
			if [[ -f "$TMP/f1.ppm" && -f "$OUT" ]] && command -v compare >/dev/null 2>&1; then
				DIFF="$(compare -metric AE "$TMP/f1.ppm" "$OUT" null: 2>&1 || true)"
				# compare prints count to stderr; take integer part
				N="${DIFF%%.*}"
				if [[ "$N" =~ ^[0-9]+$ ]] && (( N > MAX_DIFF )); then
					MAX_DIFF=$N
				fi
			fi
		fi
	done
	wait "$HID" || true
	if command -v compare >/dev/null 2>&1 && (( MAX_DIFF < 500 )); then
		fail "scanout mid-drag pixels changed=$MAX_DIFF (need visible motion; SPICE/console may differ)"
	fi
	echo "$TAG: scanout max-diff=$MAX_DIFF (engineering hint only)"
fi

echo "$TAG: seat-bar-ok (not Stop A — Alan still confirms on login pan)"