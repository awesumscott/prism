#!/usr/bin/env bash
# End-to-end native-USER32 validation for the prism C# bindings (c-abi.md's promotion trigger):
# cross-build prism_c.dll, publish Prism.Sample self-contained for win-x64, copy the dll beside the exe,
# then run it directly from WSL bash (finding 2026-07-16: WSL executes cross-compiled Windows exes
# directly) in native mode with a bounded --exit-after-ticks so a clean exit IS the evidence that the
# window opened, pumped, ticked, and closed through the ABI. Run BARE (no pipe to tail/grep) so the real
# exit code of each step survives -- see Enix's CLAUDE.md "run bare".
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRISM_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
PUBLISH_DIR="${SCRIPT_DIR}/.publish-win"
TICKS="${1:-20}"

# One local cache PER TREE (test.sh's comment; 01M1BH1CE).
CACHE_DIR_SH="${PRISM_DIR}/../../scripts/cache-dir.sh"
if [ -f "${CACHE_DIR_SH}" ]; then
  ZIG_LOCAL_CACHE_DIR="$(sh "${CACHE_DIR_SH}" "${PRISM_DIR}")"
  export ZIG_LOCAL_CACHE_DIR
fi

# `safe` (-Doptimize=safe), NOT the default `debug`: this is what a consumer actually ships (the NuGet native runtime,
# 01M1TT63W), so it is what the validation should exercise -- a `debug` artifact was never the right thing
# to prove Windows behavior about. It is NO LONGER a workaround: the Debug build's 1.68 MB stack frame in
# Node.control (01M2EYVG6), which used to blow .NET's 1.5 MB main thread at the first control
# constructor, is FIXED at the source, and a Debug dll passes the same 1.5 MB-stack probe now.
echo "== cross-building prism_c.dll (x86_64-windows-gnu, safe) from ${PRISM_DIR} =="
(cd "${PRISM_DIR}" && zig build cabi -Dtarget=x86_64-windows-gnu -Doptimize=safe)

DLL="${PRISM_DIR}/zig-out/bin/prism_c.dll"
echo "== dll: ${DLL} =="
test -f "${DLL}"

echo "== publishing Prism.Sample self-contained win-x64 to ${PUBLISH_DIR} =="
~/.dotnet/dotnet publish "${SCRIPT_DIR}/Prism.Sample" -c Release -r win-x64 --self-contained \
  -p:PublishSingleFile=true -o "${PUBLISH_DIR}"

cp "${DLL}" "${PUBLISH_DIR}/prism_c.dll"

EXE="${PUBLISH_DIR}/prism-sample.exe"
echo "== running ${EXE} --mode native --exit-after-ticks ${TICKS} --print-rows =="
(cd "${PUBLISH_DIR}" && timeout 30 ./prism-sample.exe --mode native --exit-after-ticks "${TICKS}" --print-rows)
echo "== native mode exited clean (window opened, ticked, closed through the ABI) =="
