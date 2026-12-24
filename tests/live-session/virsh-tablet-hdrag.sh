#!/usr/bin/env bash
# QEMU absolute tablet drag (engineering seat proxy for the VM console path).
# Host-side only: injects via libvirt into the running domain (USB HID tablet).
#
#   ./tests/live-session/virsh-tablet-hdrag.sh <x0> <y0> <x1> <y1> [logical_w] [logical_h]
#
# Coordinates match the guest's logical desktop (e.g. 1920x1080 at mutter scale).
set -euo pipefail

DOM="${GSR_VIRSH_DOMAIN:-ubuntu26.04}"
URI="${GSR_VIRSH_URI:-qemu:///system}"

if [[ $# -lt 4 ]]; then
	echo "virsh-tablet-hdrag: usage x0 y0 x1 y1 [logical_w logical_h]" >&2
	exit 2
fi

x0=$1
y0=$2
x1=$3
y1=$4
LW=${5:-1920}
LH=${6:-1080}
MAX=32767

to_abs() {
	local x=$1 y=$2
	echo "$(( x * MAX / LW )) $(( y * MAX / LH ))"
}

read -r ax0 ay0 < <(to_abs "$x0" "$y0")
read -r ax1 ay1 < <(to_abs "$x1" "$y1")

qmp_events() {
	local ax=$1 ay=$2 down=${3:-}
	local evs=""
	evs+="{\"type\":\"abs\",\"data\":{\"axis\":\"x\",\"value\":$ax}},"
	evs+="{\"type\":\"abs\",\"data\":{\"axis\":\"y\",\"value\":$ay}}"
	if [[ -n "$down" ]]; then
		evs+=",{\"type\":\"btn\",\"data\":{\"down\":$down,\"button\":\"left\"}}"
	fi
	printf '%s' "$evs"
}

send_chunk() {
	local json
	json=$(printf '{"execute":"input-send-event","arguments":{"events":[%s]}}' "$1")
	virsh -c "$URI" qemu-monitor-command "$DOM" "$json" >/dev/null
}

TAG=virsh-tablet-hdrag
if ! virsh -c "$URI" domstate "$DOM" 2>/dev/null | grep -q running; then
	echo "$TAG: miss domain $DOM not running" >&2
	exit 1
fi

send_chunk "$(qmp_events "$ax0" "$ay0" true)"
sleep 0.12
step=$(( x0 > x1 ? -40 : 40 ))
for (( x = x0 + step; step > 0 ? x <= x1 : x >= x1; x += step )); do
	read -r ax ay < <(to_abs "$x" "$y0")
	send_chunk "$(qmp_events "$ax" "$ay")"
	sleep 0.06
done
read -r ax ay < <(to_abs "$x1" "$y1")
send_chunk "$(qmp_events "$ax" "$ay")"
sleep 0.08
send_chunk "$(qmp_events "$ax1" "$ay1" false)"