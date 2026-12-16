#!/bin/sh
# Require libocrpc with split client API (OLLMrpc.Client.SocketSession).
set -eu

VAPI="${VAPI:-/usr/share/vala/vapi/ocrpc.vapi}"

if [ ! -f "$VAPI" ]; then
	printf '%s\n' "libocrpc-dev: missing $VAPI" >&2
	printf '%s\n' 'Install from roojs — see docs/build.md (apt install libocrpc-dev).' >&2
	exit 1
fi

if ! grep -q 'public class SocketSession : OLLMrpc.Client.SocketSessionBase' "$VAPI"; then
	printf '%s\n' 'libocrpc-dev is too old (need OLLMrpc.Client.SocketSession in ocrpc.vapi, libocrpc-dev >= 1.4.25).' >&2
	if command -v dpkg-query >/dev/null 2>&1; then
		printf '%s\n' "Installed: $(dpkg-query -W -f='${Package} ${Version}\n' libocrpc-dev 2>/dev/null || echo 'libocrpc-dev not installed')" >&2
	fi
	printf '%s\n' 'Upgrade: sudo apt update && sudo apt install libocrpc-dev libocrpc1' >&2
	printf '%s\n' 'Then: rm -rf build && meson setup build' >&2
	exit 1
fi

exit 0