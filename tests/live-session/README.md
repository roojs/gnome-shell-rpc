# Live-session cube harness (engineering only)

Nothing here is **Stop A** ([`docs/bugs/2026-11-14-desktop-cube-swipe-drag.md`](../../docs/bugs/2026-11-14-desktop-cube-swipe-drag.md)). Stop A is Alan’s graphical login, his pan input, and his confirmation that the cube tracks.

## What each path exercises

| Input | Tool | Reaches shell `DragGesture` / swipeTracker | Proves cube `ry` motion | Use |
| ----- | ---- | ------------------------------------------- | ----------------------- | --- |
| **Seat** | `ydotool` → compositor Wayland seat | Intended (same as touchpad-as-mouse) | Only if overview stays open and ws changes | **Seat bar** — closest automated proxy for Alan |
| **Compositor virtual** | `Gsr-Clutter-Actor.pointer_hdrag` on `gsr-server` | Different delivery path | No (scanout often flat; one RPC burst) | RPC/workspace plumbing only |
| **Nested smoke** | `desktop-cube-swipe/ui/init.js` via `gsr-smoke` | Client `create_virtual_device` in GJS | Yes (`ry=` samples in log) | Batch/RPC regression; not live session |

Do **not** ask Alan to retest after compositor `pointer_hdrag` reports `ok` or workspace index changes alone.

## Seat bar (run before suggesting a manual retest)

On the VM (`wayland-0`, logged-in `gsr` session):

```bash
export YDOTOOL_SOCKET=/tmp/ydotool.sock   # ydotoold owned by session user
export MUTTER_RPC_SOCKET="${XDG_RUNTIME_DIR}/mutter-rpc.sock"
export WAYLAND_DISPLAY=wayland-0

# 1) Nested RPC/cube smoke (host or VM build tree)
GSR_NESTED_TIMEOUT=180 GI_META_SMOKE=desktop-cube-swipe/ui/init \
  ./scripts/agent-nested-smoke-prove.sh

# 2a) On the VM guest: ydotool seat drags (fails if pointer Y is stuck — common over SSH)
./tests/live-session/live-seat-cube-bar.sh

# 2b) From the dev host: QEMU USB tablet + SSH checks (same console path as Dec 6 tablet drag)
chmod +x tests/live-session/virsh-tablet-hdrag.sh tests/live-session/live-seat-cube-bar-host.sh
./tests/live-session/live-seat-cube-bar-host.sh
```

`live-seat-cube-bar.sh` fails loudly on: missing ydotoold, cube extension off, stale session, **`ydotool pointer y stuck`** (preflight probe), seat overview drag closing overview, seat drag with no workspace change, or (when run from the host) zero scanout diff mid-drag.

`live-seat-cube-bar-host.sh` uses **virsh `input-send-event`** on the QEMU HID tablet (host only, domain running).

## `live-panel-cube-stop-a` flags

| Flag | Meaning |
| ---- | ------- |
| *(no flags)* | Preflight only; exit `2` with usage (does not run drags) |
| `--preflight` | Extension, ydotool socket, workspaces, `OverviewActive` |
| `--seat-bar` | Preflight + `--seat-overview` + `--seat-panel` |
| `--seat-overview` | Super-open overview, `ydotool` horizontal drag (seat path) |
| `--seat-panel` | `ydotool` panel drag only |
| `--engineering-hdrag` | Compositor `pointer_hdrag` (overview/desktop/panel) — **not** a manual retest signal |
| `--desktop-only` / `--overview-only` | With `--engineering-hdrag` only |
| `--ydotool-overview` | Seat overview drag (subset of `--seat-overview`) |
| `--ws-only` | Print workspace index (read-only) |

Stdout lines:

- `seat-ok …` — seat path met its criteria (still not Stop A)
- `engineering-ok …` — compositor hdrag changed workspace (never Stop A)
- `preflight-ok` / `preflight-miss …` / `seat-miss …`

## ydotool on the VM

```bash
ydotoold --socket-path=/tmp/ydotool.sock --socket-own="$(id -u)":"$(id -g)" --socket-perm=0660 &
```

Press/release use `click 0x40` / `click 0x80` (not `0xC0`).

`pointer_hdrag` delivers the whole drag in one server RPC turn (no sleep inside
mutter — that would block the compositor). Mid-drag animation on screen needs
real seat input over time or client-side GJS virtual pointer (nested smoke), not
a frozen burst hdrag.