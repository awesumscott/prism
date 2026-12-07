#!/usr/bin/env bash
# Windows UI Automation check of the browser host's accessibility mirror (accessibility-web.md): builds the web
# demo, serves the repository to Windows, publishes Prism.UiaCheck for win-x64 and runs it through interop. It
# starts headed Edge (a window appears briefly), invokes the mirror's Pause button, sets the Slider's range value and
# selects table rows through UIA patterns, and ends Edge. Out of the gate like win-validate.sh: it needs Windows
# with Edge, the .NET desktop runtime and a desktop session. Run BARE so the real exit code survives:
# 0 every assertion held, 1 one failed, 2 could not run.
# Usage: win-uia-check.sh [--dump] [--probe]   (--dump prints Edge's UIA tree of the page; --probe checks
# examples/web/range-probe.html instead of the demo: what UIA reports for a range input with and without
# aria-valuetext, and for a div role=slider)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRISM_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
PUBLISH_DIR="${PRISM_DIR}/zig-out/uia-check"
DOTNET_WIN="/mnt/c/Program Files/dotnet/dotnet.exe"

echo "== zig build web =="
(cd "${PRISM_DIR}" && zig build web)

echo "== publishing Prism.UiaCheck win-x64 (framework-dependent) to ${PUBLISH_DIR} =="
~/.dotnet/dotnet publish "${SCRIPT_DIR}/Prism.UiaCheck" -c Release -r win-x64 --no-self-contained -o "${PUBLISH_DIR}"

# A node server of the repository, as scripts/web-check.cjs serves it but bound beyond loopback and on a fixed
# port: Windows reaches a WSL listener through localhost forwarding (the default of WSL2), so the server binds loopback only, not every interface (verified: curl.exe from Windows reached a 127.0.0.1 listener).
PORT="${PRISM_UIA_PORT:-18765}"
SERVER_LOG="$(mktemp)"
node -e '
const fs = require("node:fs"), http = require("node:http"), path = require("node:path");
const ROOT = process.argv[1];
const types = { ".html": "text/html", ".js": "text/javascript", ".wasm": "application/wasm" };
http.createServer((req, res) => {
  console.error(req.method, req.url);
  const p = decodeURIComponent(new URL(req.url, "http://x").pathname);
  const file = path.join(ROOT, p);
  if (!/^\/(src|examples|zig-out)\//.test(p) || p.includes("..") || !fs.existsSync(file) || !fs.statSync(file).isFile()) { res.writeHead(404).end(); return; }
  res.writeHead(200, { "content-type": types[path.extname(file)] || "application/octet-stream", "cache-control": "no-store" });
  res.end(fs.readFileSync(file));
}).listen(Number(process.argv[2]), "127.0.0.1", () => console.log("listening"));
' "${PRISM_DIR}" "${PORT}" >"${SERVER_LOG}" 2>&1 &
SERVER_PID=$!
trap 'kill ${SERVER_PID} 2>/dev/null || true; cat "${SERVER_LOG}"; rm -f "${SERVER_LOG}"' EXIT
for _ in $(seq 50); do grep -q listening "${SERVER_LOG}" && break; sleep 0.1; done
grep -q listening "${SERVER_LOG}" || { cat "${SERVER_LOG}"; echo "server did not start"; exit 2; }

PAGE=index.html
for a in "$@"; do [ "$a" = "--probe" ] && PAGE=range-probe.html; done
URL="http://127.0.0.1:${PORT}/examples/web/${PAGE}"
echo "== running prism-uia-check against ${URL} =="
"${DOTNET_WIN}" "$(wslpath -w "${PUBLISH_DIR}/prism-uia-check.dll")" "${URL}" "$@"
