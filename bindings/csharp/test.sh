#!/usr/bin/env bash
# Builds libprism_c.so from the Zig tree, points PRISM_C_LIB at it, and runs the C# xunit suite against
# it. Run BARE (no pipe to tail/grep) so the real dotnet-test exit code survives.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRISM_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"

echo "== building libprism_c.so from ${PRISM_DIR} =="
(cd "${PRISM_DIR}" && ZIG_LOCAL_CACHE_DIR="${HOME}/.cache/enix/local" zig build)

export PRISM_C_LIB="${PRISM_DIR}/zig-out/lib/libprism_c.so"
echo "== PRISM_C_LIB=${PRISM_C_LIB} =="

echo "== dotnet test =="
~/.dotnet/dotnet test "${SCRIPT_DIR}/Prism.Tests"
