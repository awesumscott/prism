#!/bin/sh
# gate.sh -- prism's gate: the host unit tests (cabi-check included), the x86_64-windows-gnu cross-build, the
# wasm32-freestanding library check (the type-returning generics instantiated), the browser host build (web_demo for both wasm
# targets + one web_bench variant + the prism_web compile-fail probes), the browser host's page half (the Node harness over both built wasm tags; needs `node`), the desktop host's wgz adapters
# (`zig build test -Ddesktop=wgz`, its x86_64-windows-gnu cross-build, and on Linux the shell run headless under Xvfb; SKIP when ../wgz does not exist, which the leg passes as --fork=../wgz so it tests the live checkout), prism fetched by URL and built as its consumers do,
# the headless examples run (a leg of their own), the C# xunit suite (SKIP without dotnet), the doc citation check and a zig fmt --check
# over the formatted tree, each leg a PASS/FAIL line; exit 0 only when every leg passes. The package leg also compiles Enix's
# freestanding entry (run_app.zig's runRoot/runApp for x86-freestanding), and the cross leg also the win32-verify test binary
# and the Windows tools.
# Caches are Zig's defaults unless ZIG_LOCAL_CACHE_DIR / ZIG_GLOBAL_CACHE_DIR are set by the caller.
set -u
ZIG=${ZIG:-zig}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT" || exit 2
LOGDIR=$(mktemp -d "$ROOT/.zig-cache/gate.XXXXXX" 2>/dev/null || { mkdir -p "$ROOT/.zig-cache" && mktemp -d "$ROOT/.zig-cache/gate.XXXXXX"; }) || exit 2
trap 'rm -rf "$LOGDIR"' EXIT
fail=0
pass=0
# Every build resolves wgz (prism's root build takes the input-only `wgz_input` for its host tests on every host; the desktop leg
# takes all of wgz), so every zig build line here runs against the live ../wgz checkout when it exists, not the build.zig.zon pin
# (`zig build --fork`, Zig 0.17), and all legs test the same wgz; unquoted so it vanishes when empty. The package leg is the
# exception: it builds prism as a consumer fetches it, by URL.
FORK=
[ -d "$ROOT/../wgz" ] && FORK="--fork=$ROOT/../wgz"

"$ZIG" build $FORK test -Dtest-rerun --summary all >"$LOGDIR/host.log" 2>&1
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

# The default install set, plus what that set leaves out and nothing else compiles: build-win32-verify (win32.zig's own
# test blocks, as a Windows test binary), win32-drive and conpty-run (the Windows tools). Compiled, not run: they need Windows.
"$ZIG" build $FORK install build-win32-verify win32-drive conpty-run -Dtarget=x86_64-windows-gnu -p "$LOGDIR/win" >"$LOGDIR/cross.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "PASS gate cross: x86_64-windows-gnu cross-build clean (the install set, win32-verify's test binary, win32-drive, conpty-run)"
    pass=$((pass + 1))
else
    echo "FAIL gate cross: x86_64-windows-gnu cross-build exit $rc"
    cat "$LOGDIR/cross.log"
    fail=$((fail + 1))
fi

"$ZIG" build $FORK check-wasm32 >"$LOGDIR/wasm32.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "PASS gate wasm32: library module cross-compiles for wasm32-freestanding"
    pass=$((pass + 1))
else
    echo "FAIL gate wasm32: zig build check-wasm32 exit $rc"
    cat "$LOGDIR/wasm32.log"
    fail=$((fail + 1))
fi

"$ZIG" build $FORK check-web >"$LOGDIR/web.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "PASS gate web: web_demo builds for wasm32-freestanding and wasm32-wasi (reactor); prism_web refusals hold"
    pass=$((pass + 1))
else
    echo "FAIL gate web: zig build check-web exit $rc"
    cat "$LOGDIR/web.log"
    fail=$((fail + 1))
fi

"$ZIG" build $FORK web-test >"$LOGDIR/webtest.log" 2>&1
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

"$ZIG" build $FORK run-headless-examples >"$LOGDIR/examples.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "PASS gate examples: the headless examples (projections, a11y_reader, cell_gallery, fb_gallery, runapp_demo --mode semantic) built and ran, exit 0"
    pass=$((pass + 1))
else
    echo "FAIL gate examples: zig build run-headless-examples exit $rc"
    cat "$LOGDIR/examples.log"
    fail=$((fail + 1))
fi

# The C# binding: libprism_c.so built, then the xunit suite run against it. No dotnet (bindings/csharp/test.sh looks in $DOTNET, on
# PATH, then ~/.dotnet/dotnet) is a SKIP, exit 77 there, not a failure.
ZIG="$ZIG" bash "$ROOT/bindings/csharp/test.sh" >"$LOGDIR/csharp.log" 2>&1
rc=$?
if [ "$rc" -eq 77 ]; then
    echo "SKIP gate csharp: no dotnet (set DOTNET, put dotnet on PATH, or install ~/.dotnet/dotnet; bindings/csharp/test.sh not run)"
elif [ "$rc" -eq 0 ] && grep -Eq 'Passed!.*Failed: +0, +Passed: +[1-9]' "$LOGDIR/csharp.log"; then
    echo "PASS gate csharp: $(grep -E 'Passed!' "$LOGDIR/csharp.log" | tail -n 1 | sed -E 's/^Passed! +- *//; s/ - Prism.Tests.*//') (bindings/csharp/test.sh: libprism_c.so built, the xunit suite run against it)"
    pass=$((pass + 1))
else
    echo "FAIL gate csharp: bindings/csharp/test.sh exit $rc (or no passing xunit summary)"
    cat "$LOGDIR/csharp.log"
    fail=$((fail + 1))
fi

# The desktop host's wgz adapters (desktop_wgz.zig, desktop-host.md) build only under -Ddesktop=wgz, which needs
# the live ../wgz checkout beside this one, which `--fork` substitutes for the URL dependency (a build.zig.zon pin is what
# consumers get; the gate tests the checkout the owner develops). No checkout is not a failure: the leg SKIPs and the default
# build is unaffected.
if [ -d "$ROOT/../wgz" ]; then
    "$ZIG" build $FORK test -Ddesktop=wgz -Dtest-rerun --summary all >"$LOGDIR/desktop.log" 2>&1
    rc=$?
    count=$(grep -Eo '[0-9]+/[0-9]+ tests passed' "$LOGDIR/desktop.log" | tail -n 1)
    passed=${count%%/*}
    total=$(echo "$count" | sed -E 's|[0-9]+/([0-9]+) .*|\1|')
    # The same option cross-built for Windows: the shell, the entry and desktop-verify's exe compile where the window is
    # (not run: they need a desktop).
    "$ZIG" build $FORK -Dtarget=x86_64-windows-gnu -Ddesktop=wgz -p "$LOGDIR/desktop-win" >"$LOGDIR/desktop-cross.log" 2>&1 &&
        "$ZIG" build $FORK desktop-verify-build -Ddesktop=wgz -p "$LOGDIR/desktop-win" >>"$LOGDIR/desktop-cross.log" 2>&1
    xrc=$?
    # The Linux shell, run: desktop-verify-x11 starts an Xvfb of its own, points Vulkan at lavapipe unless the caller named a
    # driver, drives the window with XTEST and reads it back with GetImage (desktop-host.md). It needs a Linux host, Xvfb
    # (on PATH, or WGZ_XVFB) and a Vulkan driver (lavapipe's ICD file, or VK_ICD_FILENAMES / VK_DRIVER_FILES); without them it is
    # a SKIP line, not a failure.
    vrc=0
    has_lvp_icd() {
        for f in /usr/share/vulkan/icd.d/lvp_icd*.json /etc/vulkan/icd.d/lvp_icd*.json; do
            [ -f "$f" ] && return 0
        done
        return 1
    }
    # True when a failed run's log carries the shell's "no GPU surface" warning (desktop_shell_wgz.zig): the host has
    # no presentable adapter, which is the host's gap, not a regression.
    no_gpu() {
        grep -q 'desktop shell: no GPU surface' "$1"
    }
    xvfb=${WGZ_XVFB:-Xvfb}
    if [ "$(uname -s)" != Linux ]; then
        echo "SKIP gate desktop-x11: not a Linux host (zig build desktop-verify-x11 -Ddesktop=wgz not run)"
    elif ! command -v "$xvfb" >/dev/null 2>&1; then
        echo "SKIP gate desktop-x11: no Xvfb on PATH or in WGZ_XVFB (zig build desktop-verify-x11 -Ddesktop=wgz not run)"
    elif [ -z "${VK_ICD_FILENAMES:-}${VK_DRIVER_FILES:-}" ] && ! has_lvp_icd; then
        echo "SKIP gate desktop-x11: no Vulkan driver (no lavapipe lvp_icd*.json in /usr/share/vulkan/icd.d or /etc/vulkan/icd.d, no VK_ICD_FILENAMES or VK_DRIVER_FILES; zig build desktop-verify-x11 -Ddesktop=wgz not run)"
    else
        "$ZIG" build $FORK desktop-verify-x11 -Ddesktop=wgz >"$LOGDIR/desktop-x11.log" 2>&1
        vrc=$?
        if [ "$vrc" -eq 0 ] && grep -q 'desktop-verify: PASS' "$LOGDIR/desktop-x11.log"; then
            echo "PASS gate desktop-x11: the wgz shell under Xvfb (XTEST in, GetImage out): $(grep 'desktop-verify: PASS' "$LOGDIR/desktop-x11.log" | tail -n 1 | sed 's/^desktop-verify: //')"
        elif no_gpu "$LOGDIR/desktop-x11.log"; then
            # Only the shell's own "no GPU surface" warning (a missing libxcb / Vulkan loader / presentable adapter at runtime)
            # is a SKIP; any other failure of this run stays a FAIL.
            echo "SKIP gate desktop-x11: no presentable GPU surface at runtime ($(grep -m1 'no GPU surface' "$LOGDIR/desktop-x11.log" | sed 's/^.*desktop shell: //')); the shell run was not verified"
            vrc=0
        else
            [ "$vrc" -eq 0 ] && vrc=1
        fi
    fi
    # wgpu-native stays an opt-in (desktop-host.md item 11): compiled and tested here so it cannot rot; no second Xvfb run.
    "$ZIG" build $FORK test -Ddesktop=wgz -Dgpu-impl=wgpu_native -Dtest-rerun --summary all >"$LOGDIR/desktop-wn.log" 2>&1
    nrc=$?
    ncount=$(grep -Eo '[0-9]+/[0-9]+ tests passed' "$LOGDIR/desktop-wn.log" | tail -n 1)
    npassed=${ncount%%/*}
    ntotal=$(echo "$ncount" | sed -E 's|[0-9]+/([0-9]+) .*|\1|')
    "$ZIG" build $FORK -Dtarget=x86_64-windows-gnu -Ddesktop=wgz -Dgpu-impl=wgpu_native -p "$LOGDIR/desktop-win-wn" >"$LOGDIR/desktop-cross-wn.log" 2>&1 &&
        "$ZIG" build $FORK desktop-verify-build -Ddesktop=wgz -Dgpu-impl=wgpu_native -p "$LOGDIR/desktop-win-wn" >>"$LOGDIR/desktop-cross-wn.log" 2>&1
    nxrc=$?
    if [ "$nrc" -ne 0 ] || [ "$nxrc" -ne 0 ] || [ -z "$ncount" ] || [ "$npassed" != "$ntotal" ] || [ "$npassed" -le 0 ]; then
        echo "gate desktop wgpu_native: test exit $nrc, count ${ncount:-none}, windows cross-build exit $nxrc"
        cat "$LOGDIR/desktop-wn.log" "$LOGDIR/desktop-cross-wn.log"
    fi
    if [ "$rc" -eq 0 ] && [ "$xrc" -eq 0 ] && [ "$vrc" -eq 0 ] && [ -n "$count" ] && [ "$passed" = "$total" ] && [ "$passed" -gt 0 ] &&
        [ "$nrc" -eq 0 ] && [ "$nxrc" -eq 0 ] && [ -n "$ncount" ] && [ "$npassed" = "$ntotal" ] && [ "$npassed" -gt 0 ]; then
        echo "PASS gate desktop: $count (zig build test -Ddesktop=wgz on the port, the wgz adapters and shell included; x86_64-windows-gnu cross-build with the host clean; the Linux shell run under Xvfb unless a SKIP line says otherwise; the wgpu_native opt-in also tested ($ncount) and cross-built)"
        pass=$((pass + 1))
    else
        echo "FAIL gate desktop: zig build test -Ddesktop=wgz exit $rc, count ${count:-none}, windows cross-build exit $xrc, desktop-verify-x11 exit $vrc (port); wgpu_native test exit $nrc, windows exit $nxrc"
        cat "$LOGDIR/desktop.log" "$LOGDIR/desktop-cross.log"
        [ -f "$LOGDIR/desktop-x11.log" ] && cat "$LOGDIR/desktop-x11.log"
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
