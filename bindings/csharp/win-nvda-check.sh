#!/usr/bin/env bash
# NVDA check of the browser host's accessibility mirror (docs/accessibility-web.md "Testing", tracker 01M8XMDMMP):
# builds the web demo, serves the repository to Windows, runs a PORTABLE NVDA (never installed) with the "No speech"
# synthesizer and a plugin (tools/nvda/prismdrive.py) that drives NVDA from inside, and asserts on what NVDA would
# have spoken, which the plugin writes to a file. Headed Edge shows web_demo; no key is sent and no screen is read.
# NVDA follows the foreground window and takes its keys through a keyboard hook, which a process started through WSL
# interop cannot feed, so the plugin calls the scripts a key would call (browse-mode quick navigation, activate).
# Out of the gate like win-uia-check.sh: needs Windows with Edge and an unlocked desktop; run it BARE so the real exit
# code survives: 0 every assertion held, 1 one failed, 2 could not run.
# The first run downloads NVDA (nvaccess.org, pinned, sha256 checked) to %LOCALAPPDATA%\prism-nvda and makes a portable
# copy there; nothing else is written outside the work directory below, which is removed at the end (NVDA's own log
# can hold whatever else was on screen, so it is never kept).
# Usage: win-nvda-check.sh [--sabotage NAME]   NAME: role | name | text | table | row | act (a temporary edit of
# src/backends/web/prism_web.js that one assertion must catch; reverted on exit)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRISM_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
NVDA_VERSION=2026.3.2
NVDA_URL="https://download.nvaccess.org/releases/${NVDA_VERSION}/nvda_${NVDA_VERSION}.exe"
NVDA_SHA256=daf2abfe6f94ba4cb842d39f1a65224a6c6954ad1cb965332d554b70169bd13e
PS="powershell.exe -NoProfile -ExecutionPolicy Bypass -File"

SABOTAGE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --sabotage) SABOTAGE="$2"; shift 2 ;;
    *) echo "unknown argument $1"; exit 2 ;;
  esac
done

LOCALAPPDATA_WIN="$(cmd.exe /c 'echo %LOCALAPPDATA%' 2>/dev/null </dev/null | tr -d '\r')"
ROOT="$(wslpath -u "${LOCALAPPDATA_WIN}")/prism-nvda"
ROOT_WIN="${LOCALAPPDATA_WIN}\\prism-nvda"
WORK="${ROOT}/work"
WORK_WIN="${ROOT_WIN}\\work"
HELPER="${ROOT_WIN}\\win-nvda.ps1"
mkdir -p "${ROOT}"

# ---- one-time setup: the portable NVDA ---------------------------------------------------------------------------
if [ ! -f "${ROOT}/portable/nvda.exe" ]; then
  echo "== downloading NVDA ${NVDA_VERSION} and making a portable copy in ${ROOT_WIN}\\portable =="
  curl -fL -o "${ROOT}/nvda_setup.exe" "${NVDA_URL}"
  echo "${NVDA_SHA256}  ${ROOT}/nvda_setup.exe" | sha256sum -c - || { echo "NVDA download does not match its pinned sha256"; exit 2; }
  cp "${SCRIPT_DIR}/../../tools/nvda/win-nvda.ps1" "${ROOT}/win-nvda.ps1"
  cat >"${ROOT}/make-portable.ps1" <<'EOF'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$p = Start-Process "$root\nvda_setup.exe" -ArgumentList "--create-portable-silent", "--portable-path=$root\portable" -PassThru
$p.WaitForExit(300000) | Out-Null
EOF
  ${PS} "${ROOT_WIN}\\make-portable.ps1"
  [ -f "${ROOT}/portable/nvda.exe" ] || { echo "no portable NVDA was made"; exit 2; }
fi
cp "${SCRIPT_DIR}/../../tools/nvda/win-nvda.ps1" "${ROOT}/win-nvda.ps1"
mkdir -p "${ROOT}/cfg/scratchpad/globalPlugins"
cp "${SCRIPT_DIR}/../../tools/nvda/prismdrive.py" "${ROOT}/cfg/scratchpad/globalPlugins/prismdrive.py"
cat >"${ROOT}/cfg/nvda.ini" <<'EOF'
schemaVersion = 6
[general]
	showWelcomeDialogAtStartup = False
	askToExit = False
[speech]
	synth = silence
[update]
	autoCheckForUpdates = False
	startupNotification = False
[development]
	enableScratchpadDir = True
EOF

if [ -n "$(${PS} "${HELPER}" running | tr -d '\r')" ]; then
  echo "an NVDA is already running; quit it first (the check starts its own portable one)"; exit 2
fi
[ -d "/mnt/c/Program Files/Mozilla Firefox" ] || [ -d "/mnt/c/Program Files (x86)/Mozilla Firefox" ] \
  || echo "note: Firefox is not installed on Windows; the NVDA with Firefox row is not checked"

echo "== zig build web =="
(cd "${PRISM_DIR}" && zig build web)

# ---- cleanup, armed before anything below changes a file or starts a process --------------------------------------
JS="${PRISM_DIR}/src/backends/web/prism_web.js"
JS_BACKUP="" # set only once the copy is complete, so an early exit never copies a partial backup over the source
SERVER_PID=""
SERVER_LOG=""
STARTED=0 # NVDA, Edge and the work directory: set when this run begins making them
cleanup() {
  set +e
  if [ "${STARTED}" = 1 ]; then
    printf 'quit\n' >>"${WORK}/cmd.txt"; sleep 1
    ${PS} "${HELPER}" kill "${WORK_WIN}\\edge-profile" >/dev/null 2>&1
    ${PS} "${HELPER}" dialogs >/dev/null 2>&1
    sleep 2
    rm -rf "${WORK}" 2>/dev/null || { sleep 3; rm -rf "${WORK}"; }
  fi
  [ -z "${SERVER_PID}" ] || kill "${SERVER_PID}" 2>/dev/null
  [ -z "${SERVER_LOG}" ] || rm -f "${SERVER_LOG}"
  if [ -n "${JS_BACKUP}" ]; then
    if cp "${JS_BACKUP}" "${JS}"; then rm -f "${JS_BACKUP}"; else echo "could not restore ${JS}; the original is ${JS_BACKUP}"; fi
  fi
}
trap cleanup EXIT

# ---- the sabotage, reverted on exit --------------------------------------------------------------------------------
if [ -n "${SABOTAGE}" ]; then
  backup="$(mktemp)"
  cp "${JS}" "${backup}"
  JS_BACKUP="${backup}"
fi
sab() { # sab OLD NEW: replace one exact line fragment, or fail loudly if it moved
  grep -qF -- "$1" "${JS}" || { echo "sabotage target not found: $1"; exit 2; }
  OLD="$1" NEW="$2" python3 -c '
import os,sys
p=sys.argv[1]; s=open(p).read()
assert s.count(os.environ["OLD"])==1, "sabotage target not unique"
open(p,"w").write(s.replace(os.environ["OLD"],os.environ["NEW"]))' "${JS}"
}
case "${SABOTAGE}" in
  "") ;;
  role)  sab 'case "button": return div("button");' 'case "button": return div(null);' ;;
  name)  sab 'if (n.name && !(n.role === "label" && leaf)) want["aria-label"] = n.name;' 'if (false) want["aria-label"] = n.name;' ;;
  text)  sab 'text: valueText(n.typed) ?? value };' 'text: `${value}%` };' ;;
  table) sab 'if (k === "table") return div("grid");' 'if (k === "table") return div("list");' ;;
  row)   sab 'if (parentRole === "grid") return div("row");' 'if (parentRole === "grid") return div("listitem");' ;;
  act)   sab 'if (app.act(n.key, verb, generation) !== ACT.DONE) me.resync();' 'me.resync();' ;;
  *) echo "unknown sabotage ${SABOTAGE}"; exit 2 ;;
esac
[ -z "${SABOTAGE}" ] || echo "== sabotage ${SABOTAGE} applied to prism_web.js (reverted on exit) =="

# ---- the server, as win-uia-check.sh's ----------------------------------------------------------------------------
PORT="${PRISM_NVDA_PORT:-18767}"
SERVER_LOG="$(mktemp)"
node -e '
const fs = require("node:fs"), http = require("node:http"), path = require("node:path");
const ROOT = process.argv[1];
const types = { ".html": "text/html", ".js": "text/javascript", ".wasm": "application/wasm" };
http.createServer((req, res) => {
  const p = decodeURIComponent(new URL(req.url, "http://x").pathname);
  const file = path.join(ROOT, p);
  if (!/^\/(src|examples|zig-out)\//.test(p) || p.includes("..") || !fs.existsSync(file) || !fs.statSync(file).isFile()) { res.writeHead(404).end(); return; }
  res.writeHead(200, { "content-type": types[path.extname(file)] || "application/octet-stream", "cache-control": "no-store" });
  res.end(fs.readFileSync(file));
}).listen(Number(process.argv[2]), "0.0.0.0", () => console.log("listening"));
' "${PRISM_DIR}" "${PORT}" >"${SERVER_LOG}" 2>&1 &
SERVER_PID=$!
for _ in $(seq 50); do grep -q listening "${SERVER_LOG}" && break; sleep 0.1; done
grep -q listening "${SERVER_LOG}" || { cat "${SERVER_LOG}"; echo "server did not start"; exit 2; }

# ---- the driver: command lines to the plugin, speech lines back ---------------------------------------------------
STARTED=1
rm -rf "${WORK}"; mkdir -p "${WORK}"; : >"${WORK}/cmd.txt"; : >"${WORK}/speech.txt"; : >"${WORK}/events.txt"
TAG=0
ERRS=0 # "err" lines in events.txt as of the last answered sync
send() { printf '%s\n' "$@" >>"${WORK}/cmd.txt"; }
# sync: wait until the plugin has run everything sent so far; 0 if none of it failed. The baseline is the count at the
# previous answered sync, not at this call: the commands are sent before it and can fail before a count taken here.
sync() {
  TAG=$((TAG + 1))
  send "sync t${TAG}"
  for _ in $(seq 1200); do grep -qx "sync t${TAG}" "${WORK}/events.txt" 2>/dev/null && break; sleep 0.1; done
  grep -qx "sync t${TAG}" "${WORK}/events.txt" || { echo "NVDA did not answer"; return 2; }
  local was="${ERRS}"
  ERRS="$(grep -c '^err' "${WORK}/events.txt" || true)"
  [ "${ERRS}" = "${was}" ]
}
fails=0; passes=0
ok() { passes=$((passes + 1)); echo "ok   $1"; }
bad() { fails=$((fails + 1)); echo "FAIL $1"; }
# seg NAME: the speech lines between "M NAME" and the next mark
seg() { awk -v m="M $1" '$0==m{on=1;next} /^M /{on=0} on' "${WORK}/speech.txt"; }
expect() { # expect MARK 'regex' description
  if seg "$1" | grep -Eq -- "$2"; then ok "$3"; else bad "$3"; echo "     spoken after $1:"; seg "$1" | sed 's/^/       /'; fi
}

echo "== starting the portable NVDA =="
NVDA_PID=$(${PS} "${HELPER}" nvda "${WORK_WIN}" | tr -d '\r')
for _ in $(seq 600); do grep -qx ready "${WORK}/events.txt" 2>/dev/null && break; sleep 0.1; done
# A dialog of NVDA's (bad argument, error) would sit on the user's screen: it counts as a failure and is closed.
DIALOGS="$(${PS} "${HELPER}" dialogs | tr -d '\r')"
[ -z "${DIALOGS}" ] || { echo "NVDA raised a dialog (closed): ${DIALOGS}"; exit 2; }
grep -qx ready "${WORK}/events.txt" 2>/dev/null || { echo "NVDA's plugin did not load (nvda pid ${NVDA_PID})"; exit 2; }
echo "NVDA ${NVDA_VERSION} pid ${NVDA_PID}, plugin loaded"

# The foreground at this moment is the user's; Edge opens in front of it and takes it, which is when NVDA puts its
# in-process code into the browser (it does so for the foreground window and no other). Give the foreground back
# straight after, so everything below runs with Edge in the background.
send fg; sync fg0 2>/dev/null || true
FG0=$(grep '^fg ' "${WORK}/events.txt" | tail -1 | cut -d' ' -f2)
URL="http://127.0.0.1:${PORT}/examples/web/index.html"
echo "== Edge on ${URL} =="
EDGE_PID=$(${PS} "${HELPER}" edge "${WORK_WIN}\\edge-profile" "${URL}" | tr -d '\r')
attached=0
for _ in $(seq 40); do
  sleep 1
  send "attach ${EDGE_PID} prism web demo"
  if sync; then attached=1; break; fi
done
[ "${attached}" = 1 ] || { echo "NVDA found no document in Edge (pid ${EDGE_PID})"; exit 2; }
send "restorefg ${FG0}" wait state
sync || { echo "NVDA's browse-mode buffer never loaded"; grep '^err' "${WORK}/events.txt" | head -3 | cut -c1-300; exit 2; }
grep -E '^(attach|foreground now|state)' "${WORK}/events.txt" | sed 's/^/     /'

# ---- assertions ----------------------------------------------------------------------------------------------------
echo "== Pause button =="
send "mark pause" top "script nextButton" "script nextButton"
sync || bad "NVDA failed to move to the Pause button"
expect pause '^S Pause button$' 'the Pause button is spoken with its name and role: "Pause button"'

echo "== Slider =="
send "mark slider0" top "script nextSlider"
sync || bad "NVDA failed to move to the Slider"
expect slider0 '^S 0 level slider$' 'the Slider at 0 is spoken "0 level slider" (name, role, value in own units)'
send "setvalue 80 16" "sleep 1" "mark slider80" top "script nextSlider" "dump slider.txt"
sync || bad "NVDA failed to set the Slider"
expect slider80 '^S 80 level slider$' 'the Slider at 80 is spoken "80 level slider"'
if seg slider80 | grep -q . && ! seg slider80 | grep -q '%'; then ok 'the Slider text has no percent sign'; else bad 'the Slider text has no percent sign (or nothing was spoken)'; fi
grep -qE 'slider: 80( |$)' "${WORK}/slider.txt" && ok 'the module read 80 back (status line "slider: 80")' || bad 'the module read 80 back (status line "slider: 80")'

echo "== table =="
send "mark table" top "script nextTable" "script moveByLine_forward" "script moveByLine_forward" "script moveByLine_forward" "script moveByLine_forward"
sync || bad "NVDA failed to move through the table"
expect table '^S table with 3 rows and 2 columns row 1 column 1 A-101$' 'the table is announced with its three rows and two columns'
expect table '^S row 2 column 1 B-202$' 'the second row is reached and spoken'
expect table '^S row 3 column 1 C-303$' 'the third row is reached and spoken'

echo "== activation =="
send top "script nextButton" "script nextButton" "sleep 1" "dump before.txt" "script activatePosition" "sleep 2" "dump paused.txt" "script activatePosition" "sleep 2" "dump resumed.txt"
sync || bad "NVDA failed to activate"
grep -q 'paused: 0' "${WORK}/before.txt" && ok 'before: paused: 0' || bad 'before: paused: 0'
grep -q 'paused: 1' "${WORK}/paused.txt" && ok "NVDA's default action on Pause toggles the module: paused: 1" || bad "NVDA's default action on Pause toggles the module: paused: 1"
grep -q 'paused: 0' "${WORK}/resumed.txt" && ok 'and again: paused: 0' || bad 'and again: paused: 0'

echo "== what NVDA spoke (speech.txt) =="
sed 's/^/   /' "${WORK}/speech.txt"
echo "== ${passes} ok, ${fails} failed =="
[ "${fails}" = 0 ]
