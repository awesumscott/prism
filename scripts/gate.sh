#!/bin/sh
# gate.sh -- prism's gate: the host unit tests (cabi-check included), the x86_64-windows-gnu cross-build, the
# wasm32-freestanding library check, the browser host build (web_demo for both wasm targets + the prism_web
# compile-fail probes), the browser host's page half (the Node harness over both built wasm tags; needs `node`), the desktop host's wgz adapters
# (`zig build test -Ddesktop=wgz` and its x86_64-windows-gnu cross-build; SKIP when ../wgz does not exist), prism fetched by URL and built as its consumers do,
# the doc citation check and a zig fmt --check over the formatted tree, each leg a PASS/FAIL line; exit 0 only when every leg passes.
# Caches are Zig's defaults unless ZIG_LOCAL_CACHE_DIR / ZIG_GLOBAL_CACHE_DIR are set by the caller.
set -u
ZIG=${ZIG:-zig}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT" || exit 2
LOGDIR=$(mktemp -d "$ROOT/.zig-cache/gate.XXXXXX" 2>/dev/null || { mkdir -p "$ROOT/.zig-cache" && mktemp -d "$ROOT/.zig-cache/gate.XXXXXX"; }) || exit 2
trap 'rm -rf "$LOGDIR"' EXIT
fail=0
pass=0

"$ZIG" build test -Dtest-rerun --summary all >"$LOGDIR/host.log" 2>&1
rc=$?
# 0.17 caches a passed test run and leaves a cached run out of the summary's count, so a partly cached run would
# print a partial "N/N". -Dtest-rerun re-executes every test binary (recompiling nothing), so the count is the whole
# suite every time: require it, nonzero, all passed.
count=$(grep -Eo '[0-9]+/[0-9]+ tests passed' "$LOGDIR/host.log" | tail -n 1)
passed=${count%%/*}
total=$(echo "$count" | sed -E 's|[0-9]+/([0-9]+) .*|\1|')
if [ "$rc" -eq 0 ] && [ -n "$count" ] && [ "$passed" = "$total" ] && [ "$passed" -gt 0 ]; then
    echo "PASS gate host: $count (zig build test, cabi-check included)"
    pass=$((pass + 1))
else
    echo "FAIL gate host: zig build test exit $rc, count ${count:-none}"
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

# The desktop host's wgz adapters (desktop_wgz.zig, docs/desktop-host.md) build only under -Ddesktop=wgz, which needs
# the sibling ../wgz checkout (the path the lazy deps/wgz shim names, resolved from this checkout). No
# checkout is not a failure: the leg SKIPs and the default build is unaffected.
if [ -d "$ROOT/../wgz" ]; then
    "$ZIG" build test -Ddesktop=wgz -Dtest-rerun --summary all >"$LOGDIR/desktop.log" 2>&1
    rc=$?
    count=$(grep -Eo '[0-9]+/[0-9]+ tests passed' "$LOGDIR/desktop.log" | tail -n 1)
    passed=${count%%/*}
    total=$(echo "$count" | sed -E 's|[0-9]+/([0-9]+) .*|\1|')
    # The same option cross-built for Windows: the shell, the entry and desktop-verify's exe compile where the window is
    # (not run: they need a desktop).
    "$ZIG" build -Dtarget=x86_64-windows-gnu -Ddesktop=wgz -p "$LOGDIR/desktop-win" >"$LOGDIR/desktop-cross.log" 2>&1 &&
        "$ZIG" build desktop-verify-build -Ddesktop=wgz -p "$LOGDIR/desktop-win" >>"$LOGDIR/desktop-cross.log" 2>&1
    xrc=$?
    if [ "$rc" -eq 0 ] && [ "$xrc" -eq 0 ] && [ -n "$count" ] && [ "$passed" = "$total" ] && [ "$passed" -gt 0 ]; then
        echo "PASS gate desktop: $count (zig build test -Ddesktop=wgz, the wgz adapters and shell included; x86_64-windows-gnu cross-build with the host clean)"
        pass=$((pass + 1))
    else
        echo "FAIL gate desktop: zig build test -Ddesktop=wgz exit $rc, count ${count:-none}, windows cross-build exit $xrc"
        cat "$LOGDIR/desktop.log" "$LOGDIR/desktop-cross.log"
        fail=$((fail + 1))
    fi
else
    echo "SKIP gate desktop: no ../wgz checkout beside this one (zig build test -Ddesktop=wgz not run)"
fi

# prism as Enix and trk-gui get it: fetched by URL (a path dependency leaving the package fails that fetch, lazy or not)
# and built in both consumer shapes (scripts/package-check.sh).
ZIG="$ZIG" sh "$ROOT/scripts/package-check.sh" >"$LOGDIR/package.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "PASS gate package: fetched by URL, configured, and built as trk-gui and Enix consume it; a standalone clone configures"
    pass=$((pass + 1))
else
    echo "FAIL gate package: scripts/package-check.sh exit $rc"
    cat "$LOGDIR/package.log"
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

"$ZIG" fmt --check src build.zig deps examples tools probes >"$LOGDIR/fmt.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "PASS gate fmt: zig fmt --check clean over src, build.zig, deps, examples, tools, probes"
    pass=$((pass + 1))
else
    echo "FAIL gate fmt: zig fmt --check exit $rc; unformatted files (run zig fmt on them):"
    cat "$LOGDIR/fmt.log"
    fail=$((fail + 1))
fi

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
