#!/bin/sh
# conpty-check.sh -- run the C# sample's `--mode terminal` on a real Windows pseudo console (tracker 01M8XMDMP of
# 01M8QEP4M). Cross-builds prism_c.dll and tools/conpty_run.zig, publishes Prism.Sample self-contained for win-x64
# (the way bindings/csharp/win-validate.sh does), then runs prism-sample.exe under conpty-run.exe through WSL interop
# and asserts on the VT stream ConPTY hands back. Not a gate leg: it needs Windows and the .NET SDK.
#
#   scripts/conpty-check.sh [OUT_DIR]       OUT_DIR defaults to .zig-cache/conpty-check-out (the captured streams)
#
# Run 1 (output): --exit-after-ticks 20 --print-rows: alt-screen enter before leave (ESC[?1049h ... ESC[?1049l),
#   the printed rows, exit 0 -- the PRISM_ERR_IO a console-less interop launch gets must not happen.
# Run 2 (input, term_windows.zig readByte): a long tick budget, then four Tabs, Down, the Menu key (VK_APPS) and a lone
#   Esc written into the pseudo console. Tab must move focus (Context menu is repainted), and the sample can only exit 0 inside the timeout if
#   Esc reached the console record reader and quit the loop. (Down/Menu are sent but not asserted: the Menu key only acts on a focused table row, and Tab never lands on the table here.)
# Every process started is killed on every exit path (conpty-run's job object, then taskkill.exe for stragglers).
set -u
ZIG=${ZIG:-zig}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
OUT=${1:-$ROOT/.zig-cache/conpty-check-out}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
PFX=$ROOT/.zig-cache/conpty-prefix
PUB=$ROOT/.zig-cache/conpty-publish
DOTNET=${DOTNET:-$HOME/.dotnet/dotnet}
ESC=$(printf '\033')
fails=0

cleanup() {
    for exe in prism-sample.exe conpty-run.exe; do taskkill.exe /F /IM "$exe" >/dev/null 2>&1; done
}
trap cleanup EXIT INT TERM

ok() { echo "PASS $*"; }
bad() { echo "FAIL $*"; fails=$((fails + 1)); }

echo "== building prism_c.dll and conpty-run.exe =="
"$ZIG" build cabi -Dtarget=x86_64-windows-gnu -Doptimize=safe -p "$PFX" || exit 2
"$ZIG" build conpty-run -p "$PFX" || exit 2
echo "== publishing Prism.Sample (win-x64, self-contained) =="
"$DOTNET" publish bindings/csharp/Prism.Sample -c Release -r win-x64 --self-contained \
    -p:PublishSingleFile=true -o "$PUB" >"$OUT/publish.log" 2>&1 || { cat "$OUT/publish.log"; exit 2; }
cp "$PFX/bin/prism_c.dll" "$PUB/prism_c.dll"

RUNNER=$(wslpath -w "$PFX/conpty-run/conpty-run.exe")
SAMPLE=$(wslpath -w "$PUB/prism-sample.exe")

# run NAME TIMEOUT_MS [conpty-run input flags] -- sample flags...
run() {
    name=$1 tmo=$2
    shift 2
    flags=
    while [ $# -gt 0 ] && [ "$1" != -- ]; do flags="$flags $1"; shift; done
    shift
    rm -f "$OUT/$name.vt"
    # shellcheck disable=SC2086
    timeout $((tmo / 1000 + 20)) "$PFX/conpty-run/conpty-run.exe" --out "$(wslpath -w "$OUT/$name.vt")" \
        --timeout-ms "$tmo" $flags -- "$SAMPLE" --mode terminal "$@" >"$OUT/$name.log" 2>&1
    code=$?
    cleanup
    cat "$OUT/$name.log"
    return $code
}

echo "== run 1: output =="
run output 30000 -- --exit-after-ticks 20 --print-rows
code=$?
vt=$OUT/output.vt
[ "$code" -eq 0 ] && ok "exit code 0" || bad "exit code $code (0 expected)"
enter=$(grep -abo "${ESC}\[?1049h" "$vt" | head -1 | cut -d: -f1)
leave=$(grep -abo "${ESC}\[?1049l" "$vt" | tail -1 | cut -d: -f1)
if [ -n "$enter" ] && [ -n "$leave" ] && [ "$enter" -lt "$leave" ]; then
    ok "alt-screen enter (byte $enter) comes before leave (byte $leave)"
else
    bad "alt-screen enter/leave not in order (enter=${enter:-none} leave=${leave:-none})"
fi
# the rows --print-rows printed come out of the headless seam before Run, so they sit ahead of the alt-screen enter
if head -c "${enter:-0}" "$vt" | grep -aq "status: idle" && head -c "${enter:-0}" "$vt" | grep -aq "alpha" && grep -aq "Running in terminal mode" "$vt"; then
    ok "printed rows present before the alt screen opens (status: idle, alpha) and the terminal-mode banner"
else
    bad "printed rows missing from the stream"
fi
grep -aq "PRISM_ERR_IO\|ERR_IO" "$vt" "$OUT/output.log" && bad "PRISM_ERR_IO seen" || ok "no PRISM_ERR_IO"

echo "== run 2: input through term_windows.zig =="
# 09 = Tab (x4: focus walks to "Context menu", which repaints its label), 1b5b42 = Down, 1b5b32397e = Menu key (VK_APPS), 1b = Esc
run input 30000 --in-hex 09,09,09,09,1b5b42,1b5b32397e,1b --in-delay-ms 2500 --in-gap-ms 400 -- --exit-after-ticks 100000
code=$?
[ "$code" -eq 0 ] && ok "input: exit code 0 (Esc quit the loop before the timeout)" || bad "input: exit code $code (0 expected; 124 = the keys never quit it)"
grep -aq "${ESC}\[[0-9]*;[0-9]*HContext menu" "$OUT/input.vt" && ok "input: four Tabs moved focus to Context menu (its label was repainted)" || bad "input: no focus repaint of Context menu, the Tab keys did not reach the sample"

echo "== conpty-check: $fails failed =="
[ "$fails" -eq 0 ]
