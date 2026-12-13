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
# Run 2 (input, term_windows.zig readByte): a long tick budget, then five Tab bytes (focus starts on Save; the fifth
#   lands on the table, which draws no focus cue of its own), the Menu key, Enter and Esc. ConPTY turns a bare ESC[29~
#   into F16, not VK_APPS, and once it has read a win32-input-mode sequence it no longer flushes a bare ESC, so the Menu
#   key, Enter and Esc go in as win32-input-mode records (ESC[Vk;Sc;Uc;Kd;Cs;Rc_, the mode ConPTY asks for with
#   ESC[?9001h). The Menu key must open the row menu ("Copy ID", through term_windows.zig's winContextKeySeq), Enter
#   must run it (the row's ID in the status line and as OSC 52), and Esc must then quit inside the timeout.
# Every process started is killed on every exit path by conpty-run's kill-on-close job object (no machine-wide taskkill: another
# run's prism-sample.exe or conpty-run.exe is none of this script's business).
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
grep -aq "ERR_IO" "$vt" "$OUT/output.log" && bad "PRISM_ERR_IO seen" || ok "no PRISM_ERR_IO"

echo "== run 2: input through term_windows.zig =="
# one key as a win32-input-mode press and release, in hex: w32key VK SCAN CHAR CTRLSTATE
w32key() {
    printf '\033[%s;%s;%s;1;%s;1_\033[%s;%s;%s;0;%s;1_' "$1" "$2" "$3" "$4" "$1" "$2" "$3" "$4" | od -An -tx1 | tr -d ' \n'
}
MENU=$(w32key 93 93 0 0)
ENTER=$(w32key 13 28 13 0)
ESCK=$(w32key 27 1 27 0)
run input 30000 --in-hex "09,09,09,09,09,$MENU,$ENTER,$ESCK" --in-delay-ms 2500 --in-gap-ms 400 -- --exit-after-ticks 100000
code=$?
vt=$OUT/input.vt
[ "$code" -eq 0 ] && ok "input: exit code 0 (Esc quit the loop before the timeout)" || bad "input: exit code $code (0 expected; 124 = the keys never quit it)"
grep -aq "Copy ID" "$vt" && ok "input: five Tabs reached the table and the Menu key opened its row menu (Copy ID)" ||
    bad "input: no Copy ID row menu (the Tabs did not reach the table, or the Menu key did not reach winContextKeySeq)"
# the terminal's clipboard is OSC 52 (the host cannot confirm it, so the sample words the status "sent <id> to the
# clipboard", not "copied"; a native clipboard says "copied <id>"). The ID comes out of the OSC 52 payload itself, and the
# status line must name that same ID.
b64=$(grep -aoE "${ESC}\]52;c;[A-Za-z0-9+/=]+" "$vt" | head -1 | sed 's/.*;c;//')
id=$(printf %s "$b64" | base64 -d 2>/dev/null)
if [ -n "$id" ] && [ "$id" = 01M8XMBKFP ]; then
    ok "input: the row's ID went out as OSC 52 ($id)"
else
    bad "input: no OSC 52 write of the first row's ID (payload '${id:-none}')"
fi
# the renderer only repaints changed cells (the "status: " prefix is already on screen), so the stream carries just the
# changed tail "sent <id> to the clipboard"; match that, after stripping CSI sequences
if [ -n "$id" ] && sed "s/${ESC}\[[0-9;?]*[A-Za-z]//g" "$vt" | grep -aqE "(sent $id to the clipboard|copied $id)"; then
    ok "input: Enter ran Copy ID (status line names $id)"
else
    bad "input: Copy ID did not run (no 'sent|copied <id>' status line)"
fi

echo "== conpty-check: $fails failed =="
[ "$fails" -eq 0 ]
