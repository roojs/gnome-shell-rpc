#!/bin/sh
# After meson install, gsr-client must resolve libocrpc symbols at runtime
# without a build-tree LD_LIBRARY_PATH (reboot/login regression).
set -eu

GSR_RPC_LIB="${GSR_RPC_LIB:-/usr/lib/x86_64-linux-gnu/libgsr-rpc-16.so}"
LIBOCRPC="${LIBOCRPC:-/usr/lib/x86_64-linux-gnu/libocrpc.so}"
GSR_CLIENT="${GSR_CLIENT:-/usr/bin/gsr-client}"

if ! test -f "$GSR_RPC_LIB"; then
	echo "FAIL gsr-installed-ocrpc-gate: missing $GSR_RPC_LIB" >&2
	exit 2
fi
if ! test -f "$LIBOCRPC"; then
	echo "FAIL gsr-installed-ocrpc-gate: missing $LIBOCRPC" >&2
	exit 2
fi

# libgsr-rpc-16 links these from libocrpc; a stale system .so breaks login.
need_symbols='oll_mrpc_client_new'
for sym in $need_symbols; do
	if ! nm -D "$LIBOCRPC" 2>/dev/null | grep -q " T ${sym}\$"; then
		echo "FAIL gsr-installed-ocrpc-gate: $LIBOCRPC missing $sym" >&2
		exit 1
	fi
done

# Dynamic loader check — must not fail before main.
env -u LD_LIBRARY_PATH "$GSR_CLIENT" --help >/dev/null

echo "PASS gsr-installed-ocrpc-gate"
exit 0