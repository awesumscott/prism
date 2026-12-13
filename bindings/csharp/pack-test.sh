#!/usr/bin/env bash
# Verifies the NuGet package by INSPECTING and then CONSUMING it — never by asserting that a file exists.
#
#   1. ./pack.sh builds both natives and packs.
#   2. The nupkg's entry list must contain (at least) the paths NativeMethods.ProbePaths walks:
#      runtimes/linux-x64/native/libprism_c.so and runtimes/win-x64/native/prism_c.dll, plus
#      lib/<tfm>/Prism.dll. Read out of the zip's central directory, so a file packed to the wrong
#      folder fails here rather than at a consumer's first P/Invoke.
#   3. Prism.PackConsumer restores that nupkg from a local feed (every other source cleared), builds
#      with NO RuntimeIdentifier — the consumption mode that does not flatten the native beside the
#      assembly — and RUNS, proving the native resolved from runtimes/<rid>/native and works.
#
# What this cannot verify here: the win-x64 half is inspected, never executed. Windows-side execution of
# the packaged dll is win-validate.sh's job (it publishes and runs prism-sample.exe under WSL), and that
# path consumes the dll directly, not through the package. See README.md "NuGet package".
#
# Run BARE (no pipe to tail/grep) so the real exit code of each step survives.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRISM_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
FEED_DIR="${SCRIPT_DIR}/Prism.PackConsumer/.local-feed"
OUT_DIR="${PRISM_DIR}/zig-out-pack/nupkg"

# PRISM_C_LIB would short-circuit the resolver's path probing and make the whole test vacuous —
# test.sh exports it, so a shell that ran test.sh first would otherwise poison this.
unset PRISM_C_LIB

"${SCRIPT_DIR}/pack.sh" "${OUT_DIR}"

NUPKG="$(ls "${OUT_DIR}"/*.nupkg)"
echo "== inspecting ${NUPKG} =="
python3 - "${NUPKG}" <<'PY'
import sys, zipfile
names = set(zipfile.ZipFile(sys.argv[1]).namelist())
required = [
    "runtimes/linux-x64/native/libprism_c.so",
    "runtimes/win-x64/native/prism_c.dll",
]
missing = [p for p in required if p not in names]
libs = [n for n in names if n.startswith("lib/") and n.endswith("/Prism.dll")]
if not libs:
    missing.append("lib/<tfm>/Prism.dll")
if missing:
    print("FAIL: the package is missing:", ", ".join(missing))
    print("      it contains:", "\n      ".join(sorted(names)))
    sys.exit(1)
for p in required + libs:
    print("  ok", p)
PY

echo "== restoring + running Prism.PackConsumer against ${NUPKG} =="
# The consumer's nuget.config points globalPackagesFolder at .packages beside it; emptied here so the restore
# extracts THIS nupkg (a same-version leftover would otherwise be consumed in its place).
rm -rf "${FEED_DIR}" "${SCRIPT_DIR}/Prism.PackConsumer/.packages"
mkdir -p "${FEED_DIR}"
cp "${NUPKG}" "${FEED_DIR}/"
# The package version IS the ABI version (Prism.csproj derives it from include/prism_c.h), so pin the
# consumer to the exact nupkg just built rather than letting a float pick up a leftover.
VERSION="$(basename "${NUPKG}" .nupkg)"
VERSION="${VERSION#Enix.Prism.}"
# A stale obj/ would keep a previous restore's package graph; the local feed is the only source, so a
# leftover lock file is the one way this could pass without re-resolving.
rm -rf "${SCRIPT_DIR}/Prism.PackConsumer/obj" "${SCRIPT_DIR}/Prism.PackConsumer/bin"
~/.dotnet/dotnet run --project "${SCRIPT_DIR}/Prism.PackConsumer" -c Release -p:PrismPackageVersion="${VERSION}"

echo "== package verified: layout + a real consumer resolving the native =="
