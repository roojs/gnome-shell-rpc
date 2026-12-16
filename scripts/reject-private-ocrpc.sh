#!/bin/sh
# Meson configure guard: packaged libocrpc only. Never OLLMchat build trees.
set -eu

msg() {
	printf '%s\n' "$*" >&2
}

if [ -n "${OCRPC_LIBDIR:-}" ] || [ -n "${GI_RPC_SMOKE_OCRPC_LIBDIR:-}" ]; then
	msg 'STOP: private libocrpc env is forbidden (OCRPC_LIBDIR / GI_RPC_SMOKE_OCRPC_LIBDIR).'
	msg 'Use libocrpc-dev / libocrpc1 from the roojs distro packages — see docs/build.md.'
	msg 'Do not build OLLMchat to satisfy gnome-shell-rpc. Ask the user if packages are missing.'
	exit 1
fi

case "${LD_LIBRARY_PATH:-}" in
	*OLLMchat*|*/build/libocrpc*)
		msg 'STOP: LD_LIBRARY_PATH includes an OLLMchat or private libocrpc build directory.'
		msg 'Unset it and link gsr against the system library only — see docs/build.md.'
		exit 1
		;;
esac

exit 0