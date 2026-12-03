#!/bin/sh
# win32-drive.sh -- build the win32 gallery, its no-manifest twin and tools/win32_drive.zig for x86_64-windows-gnu,
# then run the driver through WSL interop (tracker 01M8XMDMH). The driver launches the gallery exes (and trk-gui
# --mode native), posts messages to their windows, reads the event log back, asserts checklist items 17 and 19 and
# saves a PrintWindow PNG per page. Launched windows appear on the desktop for a few seconds. Not a gate leg.
#
#   scripts/win32-drive.sh [OUT_DIR]        OUT_DIR defaults to .zig-cache/win32-drive-out (PNGs + the logs)
#   TRK_GUI=/path/trk-gui.exe               default <main prism checkout>/../trk/gui/zig-out/bin/trk-gui.exe; item 19 SKIPs when absent
#   TRK_TREE=main|<path>                    the store trk-gui browses (default: main)
set -eu
ZIG=${ZIG:-zig}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
OUT=${1:-$ROOT/.zig-cache/win32-drive-out}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
PFX=$ROOT/.zig-cache/win32-drive-prefix

"$ZIG" build -Dtarget=x86_64-windows-gnu -p "$PFX"
"$ZIG" build win32-drive -p "$PFX"

if [ -z "${TRK_GUI:-}" ]; then # the trk checkout sits beside the main prism checkout (a worktree is deeper)
    MAIN=$(cd "$(git rev-parse --git-common-dir)/.." && pwd)
    TRK_GUI=$MAIN/../trk/gui/zig-out/bin/trk-gui.exe
fi
set -- --out "$(wslpath -w "$OUT")" \
    --gallery "$(wslpath -w "$PFX/bin/prism-win32_gallery.exe")" \
    --nomanifest "$(wslpath -w "$PFX/bin/prism-win32_gallery_nomanifest.exe")"
if [ -f "$TRK_GUI" ]; then
    set -- "$@" --trk-gui "$(wslpath -w "$TRK_GUI")" --trk-args "--mode native --tree ${TRK_TREE:-main}" --trk-cwd "$(wslpath -w "$ROOT")"
else
    echo "note: no trk-gui at $TRK_GUI (item 19 will SKIP; build it in the trk repo or set TRK_GUI)"
fi
exec "$PFX/win32-drive/win32-drive.exe" "$@"
