#!/bin/sh
# desktop-drive.sh -- build web_demo with the desktop window host (-Ddesktop=wgz, fetches the pinned wgz; --fork cannot load wgz, see desktop-host.md)
# and tools/win32_drive.zig for x86_64-windows-gnu, then run the driver's --web-demo scenario through WSL interop
# (tracker 01M8XMCPN, desktop-host.md). The driver starts `web_demo --mode window`, posts mouse and character
# messages to its window (never SendInput), captures it with PrintWindow, and ends it with a posted WM_CLOSE.
# The window appears on the desktop for a few seconds. Not a gate leg: it needs a Windows desktop session.
#
#   scripts/desktop-drive.sh [OUT_DIR]      OUT_DIR defaults to .zig-cache/desktop-drive-out (PNGs)
set -eu
ZIG=${ZIG:-zig}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
OUT=${1:-$ROOT/.zig-cache/desktop-drive-out}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
PFX=$ROOT/.zig-cache/desktop-drive-prefix

"$ZIG" build -Dtarget=x86_64-windows-gnu -Ddesktop=wgz -p "$PFX"
"$ZIG" build win32-drive -p "$PFX"
exec "$PFX/win32-drive/win32-drive.exe" --out "$(wslpath -w "$OUT")" --web-demo "$(wslpath -w "$PFX/bin/prism-web_demo.exe")"
