#!/usr/bin/env bash
# Builds the two natives from the Zig tree and packs the Enix.Prism NuGet package around them.
#
# `dotnet pack` PACKAGES the natives; it never builds them (MSBuild driving a Zig cross-compile would
# make the package's contents depend on whatever `zig` happens to be on PATH). This script is the
# documented driver for that precondition — and the precondition is CHECKED, not assumed: running
# `dotnet pack` on its own with the natives missing or stale fails with the exact commands below
# (Prism.csproj's PrismVerifyNatives). Nothing is ever hand-copied into the repo.
#
# Run BARE (no pipe to tail/grep) so the real exit code of each step survives.
#
#   ./pack.sh [output-dir]      (default: <annex/prism>/zig-out-pack/nupkg)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRISM_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
OUT_DIR="${1:-${PRISM_DIR}/zig-out-pack/nupkg}"

# One local cache PER TREE, derived by the Enix repo's scripts/cache-dir.sh — test.sh's comment
# (01M1BH1CE). A standalone prism checkout falls back to its in-tree .zig-cache.
CACHE_DIR_SH="${PRISM_DIR}/../../scripts/cache-dir.sh"
if [ -f "${CACHE_DIR_SH}" ]; then
  ZIG_LOCAL_CACHE_DIR="$(sh "${CACHE_DIR_SH}" "${PRISM_DIR}")"
  export ZIG_LOCAL_CACHE_DIR
fi

# ReleaseSafe for both, and a per-RID --prefix kept OUT of the plain zig-out/ the dev loop (test.sh)
# owns: a package must never be able to ship the Debug .so a test run happened to leave there.
# win-validate.sh makes the same call for the same reason -- this is what a consumer actually ships.
echo "== building linux-x64 libprism_c.so (ReleaseSafe) =="
(cd "${PRISM_DIR}" && zig build cabi -Doptimize=ReleaseSafe --prefix zig-out-pack/linux-x64)

echo "== cross-building win-x64 prism_c.dll (x86_64-windows-gnu, ReleaseSafe) =="
(cd "${PRISM_DIR}" && zig build cabi -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseSafe --prefix zig-out-pack/win-x64)

echo "== dotnet pack -> ${OUT_DIR} =="
rm -rf "${OUT_DIR}"
~/.dotnet/dotnet pack "${SCRIPT_DIR}/Prism/Prism.csproj" -c Release -o "${OUT_DIR}"

echo "== packed =="
ls -1 "${OUT_DIR}"
