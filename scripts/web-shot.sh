#!/bin/sh
# web-shot.sh -- real-browser check of the browser host (examples/web/ + zig-out/web/): serves the page on
# localhost, screenshots it in headless Chromium/Chrome (swiftshader, no GPU or display), and asserts from the
# PNG's pixels. Orchestrator-run, NOT a gate leg: it needs a browser binary.
#   positive: the screenshot is the requested size and holds the demo Image's picture -- a 160x120 window of
#             strongly chromatic pixels (the densest such window; the Slider's fill is chromatic too, so not
#             the bounding box of all chroma), centred. (The picture is a plasma animated from Tick.now, so no
#             single colour is stable; the UI around it is mostly grey and the page background is near-black, so
#             chroma is the picture's signature.)
#   negative: the same page with no .wasm to fetch screenshots WITHOUT that block, so a blank page cannot pass.
# Needs `zig build web` first. Browser: $CHROME, else the Playwright Chromium in ~/.cache/ms-playwright, else
# google-chrome / chromium on PATH. Runs on plain Linux; on WSL it needs no Windows interop.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=${WEB_SHOT_W:-800}
H=${WEB_SHOT_H:-600}
[ -f "$ROOT/zig-out/web/web_demo_freestanding.wasm" ] || { echo "FAIL web-shot: no zig-out/web (run: zig build web)"; exit 2; }

CHROME=${CHROME:-}
if [ -z "$CHROME" ]; then
    for c in "$HOME"/.cache/ms-playwright/chromium-*/chrome-linux*/chrome; do [ -x "$c" ] && CHROME=$c; done
fi
[ -n "$CHROME" ] || CHROME=$(command -v google-chrome || command -v chromium || command -v chromium-browser || true)
[ -n "$CHROME" ] || { echo "FAIL web-shot: no Chromium/Chrome (set CHROME=)"; exit 2; }

TMP=$(mktemp -d)
PIDS=""
cleanup() { [ -n "$PIDS" ] && kill $PIDS 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT INT TERM HUP

# Two served roots: the real one (zig-out linked in) and one with an empty zig-out/web (the .wasm 404s).
mkdir -p "$TMP/good" "$TMP/bad/zig-out/web"
for r in good bad; do ln -s "$ROOT/src" "$TMP/$r/src"; ln -s "$ROOT/examples" "$TMP/$r/examples"; done
ln -s "$ROOT/zig-out" "$TMP/good/zig-out"

serve() { # root -> sets PORT (not run in a subshell: PIDS must reach the trap)
    PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
    python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$TMP/$1" >/dev/null 2>&1 &
    PIDS="$PIDS $!"
    i=0
    until curl -fs -o /dev/null "http://127.0.0.1:$PORT/examples/web/index.html"; do
        i=$((i + 1)); [ "$i" -gt 50 ] && { echo "FAIL web-shot: server for $1 did not start"; return 1; }
        sleep 0.1
    done
}
shot() { # port out.png
    timeout 90 "$CHROME" --headless=new --no-sandbox --disable-gpu --use-angle=swiftshader --hide-scrollbars --disable-background-networking --disable-sync --no-first-run \
        --window-size="$W,$H" --virtual-time-budget=${WEB_SHOT_BUDGET:-15000} \
        --screenshot="$2" "http://127.0.0.1:$1/examples/web/" >"$TMP/chrome.$1.log" 2>&1
    [ -s "$2" ] || { echo "FAIL web-shot: browser produced no screenshot"; cat "$TMP/chrome.$1.log"; return 1; }
}

# check.py <png> <picture|blank> W H: prints the measurements, exits 0 when the expectation holds
cat >"$TMP/check.py" <<'PY'
import sys, zlib, struct
path, expect, W, H = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
d = open(path, "rb").read()
assert d[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
pos, idat, ihdr = 8, b"", None
while pos < len(d):
    n, t = struct.unpack(">I4s", d[pos:pos + 8]); body = d[pos + 8:pos + 8 + n]; pos += 12 + n
    if t == b"IHDR": ihdr = struct.unpack(">IIBBBBB", body)
    elif t == b"IDAT": idat += body
w, h, depth, ctype, _, _, interlace = ihdr
bpp = {2: 3, 6: 4}[ctype]
assert depth == 8 and interlace == 0, "unsupported PNG"
raw, stride, rows, prev = zlib.decompress(idat), w * bpp, [], bytearray(w * bpp)
for y in range(h):
    f = raw[y * (stride + 1)]; cur = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
    for i in range(stride):
        a = cur[i - bpp] if i >= bpp else 0; b = prev[i]; c = prev[i - bpp] if i >= bpp else 0
        if f == 1: cur[i] = (cur[i] + a) & 255
        elif f == 2: cur[i] = (cur[i] + b) & 255
        elif f == 3: cur[i] = (cur[i] + (a + b) // 2) & 255
        elif f == 4:
            p = a + b - c; pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
            cur[i] = (cur[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
    rows.append(cur); prev = cur
# The UI around the picture has chromatic parts too (the Slider's fill), so the picture is the 160x120 window
# holding the most chromatic pixels, found on a summed-area table, not the bounding box of all of them.
n, sat = 0, [[0] * (w + 1) for _ in range(h + 1)]
for y in range(h):
    r, run, row, above = rows[y], 0, sat[y + 1], sat[y]
    for x in range(w):
        px = r[x * bpp:x * bpp + 3]
        c = 1 if max(px) - min(px) > 48 else 0
        n += c; run += c; row[x + 1] = above[x + 1] + run
PW, PH = 160, 120
best, bx, by = 0, -1, -1
for y in range(0, h - PH + 1):
    top, bot = sat[y], sat[y + PH]
    for x in range(0, w - PW + 1):
        c = bot[x + PW] - bot[x] - top[x + PW] + top[x]
        if c > best: best, bx, by = c, x, y
cx = bx + PW / 2 if n else -1
print(f"  {path.rsplit('/', 1)[-1]}: {w}x{h}, {n} chromatic px, best {PW}x{PH} window holds {best} at x={bx} y={by}, centred at x={cx}")
size_ok = (w, h) == (W, H)
# the 160x120 picture is drawn at 1:1 (the grey UI and #101014 page have chroma <= 48); allow slack either way
pic = best >= PW * PH // 2 and abs(cx - W / 2) <= 20
ok = size_ok and (pic if expect == "picture" else n == 0)
sys.exit(0 if ok else 1)
PY

fail=0
serve good || exit 1
gp=$PORT
serve bad || exit 1
bp=$PORT
# A loaded machine can leave the wasm fetch unfinished when the virtual-time budget runs out: the positive
# gets three shots (the negative gets one, since a retry there could only hide a false positive).
ok=0
for try in 1 2 3; do
    shot "$gp" "$TMP/good.png" || exit 1
    python3 -I "$TMP/check.py" "$TMP/good.png" picture "$W" "$H" && { ok=1; break; }
done
# The negative runs after the positive, so the browser is warm: a cold first shot that came out blank must not
# be able to pass it.
shot "$bp" "$TMP/bad.png" || exit 1
if [ "$ok" -eq 1 ]; then
    echo "PASS web-shot positive: ${W}x${H}, the demo picture is on screen"
else
    echo "FAIL web-shot positive: the demo picture is missing or the wrong size"; fail=1
fi
if python3 -I "$TMP/check.py" "$TMP/bad.png" blank "$W" "$H"; then
    echo "PASS web-shot negative: with no .wasm the screenshot has no picture"
else
    echo "FAIL web-shot negative: a page with no .wasm still shows chromatic pixels"; fail=1
fi
[ "$fail" -eq 0 ] && echo "PASS web-shot ($CHROME)"
exit "$fail"
