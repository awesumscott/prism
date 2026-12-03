#!/bin/sh
# gate.sh -- prism's gate: the host unit tests (cabi-check included), the x86_64-windows-gnu cross-build, the
# wasm32-freestanding library check, the browser host build (web_demo for both wasm targets + the prism_web
# compile-fail probes), the browser host's page half (the Node harness over both built wasm tags; needs `node`)
# and the doc citation check, each leg a PASS/FAIL line; exit 0 only when every leg passes.
# Caches are Zig's defaults unless ZIG_LOCAL_CACHE_DIR / ZIG_GLOBAL_CACHE_DIR are set by the caller.
set -u
ZIG=${ZIG:-zig}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT" || exit 2
LOGDIR=$(mktemp -d "$ROOT/.zig-cache/gate.XXXXXX" 2>/dev/null || { mkdir -p "$ROOT/.zig-cache" && mktemp -d "$ROOT/.zig-cache/gate.XXXXXX"; }) || exit 2
trap 'rm -rf "$LOGDIR"' EXIT
fail=0
pass=0

"$ZIG" build test --summary all >"$LOGDIR/host.log" 2>&1
rc=$?
# 0.17 prints "N/N tests passed" in its summary line only when at least one test run was not cached; a fully cached
# run prints just "Build Summary: S/S steps succeeded". Exit 0 is the verdict; a printed count must be nonzero and N/N.
count=$(grep -Eo '[0-9]+/[0-9]+ tests passed' "$LOGDIR/host.log" | tail -n 1)
if [ "$rc" -eq 0 ] && grep -Eq '^Build Summary: [0-9]+/[0-9]+ steps succeeded' "$LOGDIR/host.log" \
    && { [ -z "$count" ] || { [ "${count%%/*}" = "$(echo "$count" | sed -E 's|[0-9]+/([0-9]+) .*|\1|')" ] && [ "${count%%/*}" -gt 0 ]; }; }; then
    echo "PASS gate host: ${count:-all test runs cached (0.17 prints the test count only on an uncached run)} (zig build test, cabi-check included)"
    pass=$((pass + 1))
else
    echo "FAIL gate host: zig build test exit $rc"
    cat "$LOGDIR/host.log"
    fail=1
fi

"$ZIG" build -Dtarget=x86_64-windows-gnu >"$LOGDIR/cross.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "PASS gate cross: x86_64-windows-gnu cross-build clean"
    pass=$((pass + 1))
else
    echo "FAIL gate cross: x86_64-windows-gnu cross-build exit $rc"
    cat "$LOGDIR/cross.log"
    fail=$((fail + 1))
fi

"$ZIG" build check-wasm32 >"$LOGDIR/wasm32.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "PASS gate wasm32: library module cross-compiles for wasm32-freestanding"
    pass=$((pass + 1))
else
    echo "FAIL gate wasm32: zig build check-wasm32 exit $rc"
    cat "$LOGDIR/wasm32.log"
    fail=$((fail + 1))
fi

"$ZIG" build check-web >"$LOGDIR/web.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "PASS gate web: web_demo builds for wasm32-freestanding and wasm32-wasi (reactor); prism_web refusals hold"
    pass=$((pass + 1))
else
    echo "FAIL gate web: zig build check-web exit $rc"
    cat "$LOGDIR/web.log"
    fail=$((fail + 1))
fi

"$ZIG" build web-test >"$LOGDIR/webtest.log" 2>&1
rc=$?
# Zero assertions must not read as green: require a TAP plan of at least one and no `not ok`.
if [ "$rc" -eq 0 ] && grep -Eq '^1\.\.[1-9][0-9]*$' "$LOGDIR/webtest.log" && ! grep -Eq '^not ok' "$LOGDIR/webtest.log"; then
    echo "PASS gate web-test: Node harness on both built wasm tags, $(grep -Ec '^ok ' "$LOGDIR/webtest.log") ok ($(grep -Ec '# SKIP' "$LOGDIR/webtest.log") skipped: needs a browser), plan $(grep -E '^1\.\.' "$LOGDIR/webtest.log" | tail -n 1)"
    pass=$((pass + 1))
else
    echo "FAIL gate web-test: zig build web-test exit $rc (or no TAP plan line / a not ok)"
    cat "$LOGDIR/webtest.log"
    fail=$((fail + 1))
fi

sh "$ROOT/scripts/doc-cite-check.sh" >"$LOGDIR/cite.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "PASS gate cite: every doc cite resolves (bare names; Enix docs named as Enix's)"
    pass=$((pass + 1))
else
    echo "FAIL gate cite: scripts/doc-cite-check.sh exit $rc"
    cat "$LOGDIR/cite.log"
    fail=$((fail + 1))
fi

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
