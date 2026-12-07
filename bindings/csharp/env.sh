# Sourced by test.sh, pack.sh and the win-*.sh scripts (needs PRISM_DIR set): resolves dotnet and picks the
# per-tree zig cache, so the scripts share one definition.
#
# dotnet: $DOTNET, then PATH, then ~/.dotnet/dotnet; with none, exit 77 (scripts/gate.sh reports a SKIP).
# Cache: one local cache PER TREE, derived by the Enix repo's scripts/cache-dir.sh -- a hardcoded
# main-checkout dir serves a sibling worktree's binary in place of this tree's edits (01M1BH1CE). A
# standalone prism checkout (no such script) falls back to its in-tree .zig-cache.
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

CACHE_DIR_SH="${PRISM_DIR}/../../scripts/cache-dir.sh"
if [ -f "${CACHE_DIR_SH}" ]; then
  ZIG_LOCAL_CACHE_DIR="$(sh "${CACHE_DIR_SH}" "${PRISM_DIR}")"
  export ZIG_LOCAL_CACHE_DIR
fi
