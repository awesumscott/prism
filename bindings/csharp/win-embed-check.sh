#!/usr/bin/env bash
# Runs Prism.Sample.Embed --self-test on real Windows (tracker 01M8XMDT4): cross-builds prism_c.dll, publishes the
# WinForms host for win-x64 (framework-dependent, net10.0-windows) and runs it through interop. The host paints the tree
# into a panel through the pixel seam; the self-test PrintWindows the panel and compares the demo Image's pixel with the
# tree's, then posts a left press and release at prism_control_rect's point for a button and asserts its action ran.
# Out of the gate and test.sh like win-uia-check.sh: it needs Windows, the .NET desktop runtime and a desktop session.
# Run BARE so the real exit code survives: 0 held, 1 an assertion failed, 2 could not run (a locked session included).
# The process is killed on every exit path (taskkill.exe).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRISM_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# dotnet and the per-tree zig cache: see env.sh. env.sh exits 77 when no dotnet is found; this script's "could not run" is 2.
( . "${SCRIPT_DIR}/env.sh" ) || { [ $? -eq 77 ] && exit 2; }
. "${SCRIPT_DIR}/env.sh"
PUBLISH_DIR="${PRISM_DIR}/zig-out/embed-check"
EXE_NAME="prism-sample-embed.exe"

cleanup() { taskkill.exe /F /IM "${EXE_NAME}" >/dev/null 2>&1 || true; }
trap cleanup EXIT INT TERM

echo "== cross-building prism_c.dll (x86_64-windows-gnu, safe) =="
(cd "${PRISM_DIR}" && zig build cabi -Dtarget=x86_64-windows-gnu -Doptimize=safe)

echo "== publishing Prism.Sample.Embed win-x64 to ${PUBLISH_DIR} =="
"${DOTNET}" publish "${SCRIPT_DIR}/Prism.Sample.Embed" -c Release -r win-x64 --no-self-contained -o "${PUBLISH_DIR}"
cp "${PRISM_DIR}/zig-out/bin/prism_c.dll" "${PUBLISH_DIR}/prism_c.dll"

echo "== running ${EXE_NAME} --self-test =="
set +e
timeout 60 "${PUBLISH_DIR}/${EXE_NAME}" --self-test "$@"
code=$?
set -e
if [ "${code}" -eq 124 ]; then
  echo "CANNOT RUN: timed out (the window never finished its self-test)"
  code=2
fi
exit "${code}"
