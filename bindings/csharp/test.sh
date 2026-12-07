#!/usr/bin/env bash
# Builds libprism_c.so from the Zig tree, points PRISM_C_LIB at it, and runs the C# xunit suite against
# it. Run BARE (no pipe to tail/grep) so the real dotnet-test exit code survives.
# dotnet is resolved from $DOTNET, then PATH, then ~/.dotnet/dotnet; with none, exit 77 (scripts/gate.sh reports a SKIP).
set -euo pipefail

if [ -n "${DOTNET:-}" ]; then
  :
elif command -v dotnet >/dev/null 2>&1; then
  DOTNET="$(command -v dotnet)"
elif [ -x "${HOME}/.dotnet/dotnet" ]; then
  DOTNET="${HOME}/.dotnet/dotnet"
else
  echo "no dotnet: set DOTNET, put dotnet on PATH, or install it at ~/.dotnet/dotnet" >&2
  exit 77
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRISM_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"

# One local cache PER TREE, derived by the Enix repo's scripts/cache-dir.sh: a hardcoded main-checkout
# dir serves a sibling worktree's binary in place of this tree's edits (01M1BH1CE). A standalone prism
# checkout (no such script) falls back to its in-tree .zig-cache.
CACHE_DIR_SH="${PRISM_DIR}/../../scripts/cache-dir.sh"
if [ -f "${CACHE_DIR_SH}" ]; then
  ZIG_LOCAL_CACHE_DIR="$(sh "${CACHE_DIR_SH}" "${PRISM_DIR}")"
  export ZIG_LOCAL_CACHE_DIR
fi

echo "== building libprism_c.so from ${PRISM_DIR} =="
(cd "${PRISM_DIR}" && "${ZIG:-zig}" build)

export PRISM_C_LIB="${PRISM_DIR}/zig-out/lib/libprism_c.so"
echo "== PRISM_C_LIB=${PRISM_C_LIB} =="

echo "== dotnet test =="
"${DOTNET}" test "${SCRIPT_DIR}/Prism.Tests"
