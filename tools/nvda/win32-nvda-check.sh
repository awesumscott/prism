#!/usr/bin/env bash
# NVDA check of the Win32 backend's UI Automation providers (task 01M9V871W, design section 5): a portable NVDA with the "No speech"
# synthesizer reads a prism window the way a user would, and the check asserts on what NVDA would have spoken. The window is the
# win32-verify "nvda target" test (an island holding a button and a checkbox, beside a native radio group in a GroupBox, and a three-line Console), held open
# while this runs. NVDA follows the foreground and takes keys through a hook, neither of which a process started through WSL
# interop can use, so the plugin (tools/nvda/prismdrive.py) calls what the keys would: the gainFocus event on an object (the groupings
# entered and the object, spoken) and UI Automation patterns, whose events NVDA then speaks the state change of.
# Out of the gate like win-nvda-check.sh: needs Windows and an unlocked desktop, and the portable NVDA that script makes under
# %LOCALAPPDATA%\prism-nvda (run it once first). Run it BARE so the real exit code survives: 0 every assertion held, 1 one failed,
# 2 could not run.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRISM_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
PS="powershell.exe -NoProfile -ExecutionPolicy Bypass -File"
LOCALAPPDATA_WIN="$(cmd.exe /c 'echo %LOCALAPPDATA%' 2>/dev/null </dev/null | tr -d '\r')"
ROOT="$(wslpath -u "${LOCALAPPDATA_WIN}")/prism-nvda"
ROOT_WIN="${LOCALAPPDATA_WIN}\\prism-nvda"
WORK="${ROOT}/work32"
WORK_WIN="${ROOT_WIN}\\work32"
HELPER="${ROOT_WIN}\\win-nvda.ps1"

[ -f "${ROOT}/portable/nvda.exe" ] || { echo "no portable NVDA in ${ROOT_WIN}: run bindings/csharp/win-nvda-check.sh once to make it"; exit 2; }
cp "${SCRIPT_DIR}/win-nvda.ps1" "${ROOT}/win-nvda.ps1"
mkdir -p "${ROOT}/cfg/scratchpad/globalPlugins"
cp "${SCRIPT_DIR}/prismdrive.py" "${ROOT}/cfg/scratchpad/globalPlugins/prismdrive.py"
cat >"${ROOT}/cfg/nvda.ini" <<'INI'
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
INI
if [ -n "$(${PS} "${HELPER}" locked | tr -d '\r')" ] && [ -z "${PRISM_NVDA_LOCKED_OK:-}" ]; then
  echo "the desktop is locked: NVDA hides the names of every object below the lock screen, so only the first object read is meaningful (PRISM_NVDA_LOCKED_OK=1 runs it anyway)"; exit 2
fi
if [ -n "$(${PS} "${HELPER}" running | tr -d '\r')" ]; then
  echo "an NVDA is already running; quit it first (the check starts its own portable one)"; exit 2
fi

echo "== building the target (win32-verify, test filter \"nvda target\") =="
(cd "${PRISM_DIR}" && zig build build-win32-verify -Dtarget=x86_64-windows-gnu -Dtest-filter="nvda target" -p .zig-cache/winnvda)

STARTED=0
TARGET_PID=""
cleanup() {
  set +e
  if [ "${STARTED}" = 1 ]; then
    printf 'quit\n' >>"${WORK}/cmd.txt"; : >"${WORK}/stop"; sleep 1
    [ -z "${TARGET_PID}" ] || ${PS} "${HELPER}" stopid "${TARGET_PID}" >/dev/null 2>&1
    ${PS} "${HELPER}" kill "${WORK_WIN}\\none" >/dev/null 2>&1
    ${PS} "${HELPER}" dialogs >/dev/null 2>&1
    sleep 2
    rm -rf "${WORK}" 2>/dev/null || { sleep 3; rm -rf "${WORK}"; }
  fi
}
trap cleanup EXIT
STARTED=1
rm -rf "${WORK}"; mkdir -p "${WORK}"; : >"${WORK}/cmd.txt"; : >"${WORK}/speech.txt"; : >"${WORK}/events.txt"
cp "${PRISM_DIR}/.zig-cache/winnvda/win32-verify/win32-verify.exe" "${WORK}/target.exe"

TAG=0
ERRS=0
send() { printf '%s\n' "$@" >>"${WORK}/cmd.txt"; }
sync() {
  TAG=$((TAG + 1))
  send "sync t${TAG}"
  for _ in $(seq 600); do grep -qx "sync t${TAG}" "${WORK}/events.txt" 2>/dev/null && break; sleep 0.1; done
  grep -qx "sync t${TAG}" "${WORK}/events.txt" || { echo "NVDA did not answer"; return 2; }
  local was="${ERRS}"
  ERRS="$(grep -c '^err' "${WORK}/events.txt" || true)"
  [ "${ERRS}" = "${was}" ]
}
fails=0; passes=0
ok() { passes=$((passes + 1)); echo "ok   $1"; }
bad() { fails=$((fails + 1)); echo "FAIL $1"; }
seg() { awk -v m="M $1" '$0==m{on=1;next} /^M /{on=0} on' "${WORK}/speech.txt"; }
expect() { # expect MARK 'regex' description
  if seg "$1" | grep -Eq -- "$2"; then ok "$3"; else bad "$3"; echo "     spoken after $1:"; seg "$1" | sed 's/^/       /'; fi
}
errs() { grep '^err' "${WORK}/events.txt" | cut -c1-3000 | sed 's/^/     /'; }

echo "== starting the portable NVDA =="
NVDA_PID=$(${PS} "${HELPER}" nvda "${WORK_WIN}" | tr -d '\r')
for _ in $(seq 600); do grep -qx ready "${WORK}/events.txt" 2>/dev/null && break; sleep 0.1; done
DIALOGS="$(${PS} "${HELPER}" dialogs | tr -d '\r')"
[ -z "${DIALOGS}" ] || { echo "NVDA raised a dialog (closed): ${DIALOGS}"; exit 2; }
grep -qx ready "${WORK}/events.txt" 2>/dev/null || { echo "NVDA's plugin did not load (nvda pid ${NVDA_PID})"; exit 2; }
echo "NVDA pid ${NVDA_PID}, plugin loaded"

echo "== the target window =="
TARGET_PID=$(${PS} "${HELPER}" target "${WORK_WIN}\\target.exe" "${WORK_WIN}" | tr -d '\r')
for _ in $(seq 300); do [ -s "${WORK}/target.txt" ] && break; sleep 0.1; done
[ -s "${WORK}/target.txt" ] || { echo "the target window did not open (pid ${TARGET_PID})"; exit 2; }
send "findwin prism nvda target" "tree tree.txt"
sync || { echo "NVDA could not read the window"; errs; exit 2; }
echo "-- the tree NVDA reads (UI Automation) --"; sed 's/^/   /' "${WORK}/tree.txt"

echo "== group box (G4) =="
send "mark radio" "gain Small radiobutton"
sync || bad "NVDA failed to move to the radio"
expect radio 'Size.*group' 'entering a native radio inside a BS_GROUPBOX speaks the caption as a grouping'
expect radio 'Small' 'the radio is spoken with its name'

echo "== reading by name =="
send "mark save" "gain Save button"
send "mark remember" "gain Remember_me"
sync || bad "NVDA failed to move to the island's controls"
expect save '(^|[ ])Save( |$).*button|button.*Save' 'the island button is spoken with its name and role'
expect remember 'Remember me' 'the island checkbox is spoken with its name'
expect remember 'check ?box' 'the island checkbox is spoken as a check box'
expect remember '(^| )checked' 'the island checkbox is spoken checked'

echo "== events =="
send "mark toggled" "toggle Remember_me" "listen 3"
sync || bad "NVDA failed to toggle"
expect toggled 'not checked' 'a Toggle through UI Automation: NVDA speaks the new state, from the island'"'"'s property-changed event'

echo "== a Console read line by line (the Text pattern, 01M9VPQDG) =="
send "mark lines" "readlines Log 3"
sync || bad "NVDA failed to read the Console by line"
expect lines 'build started' 'the first line of the scrollback is spoken'
expect lines 'build ok' 'the second line is spoken'
expect lines 'tests passed' 'the third line is spoken'
if seg lines | grep -E 'build started' | grep -q 'build ok'; then bad 'the lines are spoken one at a time, not the whole scrollback as one string'; else ok 'the lines are spoken one at a time, not the whole scrollback as one string'; fi
send "mark words" "readwords Log 3"
sync || bad "NVDA failed to read the Console by word"
expect words '(^|[ ])build' 'a word of the scrollback is spoken'
if seg words | grep -E 'tests' | grep -q 'build'; then bad 'the words are spoken one at a time'; else ok 'the words are spoken one at a time'; fi

echo "== a wrapped TextArea read line by line: a screen row, not the paragraph (01M9VVWG4) =="
send "mark wrapped" "readlines Notes 2"
sync || bad "NVDA failed to read the wrapped TextArea by line"
expect wrapped 'aa01' 'the first screen row of the paragraph is spoken'
if seg wrapped | grep -E 'aa01' | grep -q 'aa40'; then bad 'the current line is a screen row, not the whole soft-wrapped paragraph'; else ok 'the current line is a screen row, not the whole soft-wrapped paragraph'; fi
if [ "$(seg wrapped | grep -c 'aa')" -ge 2 ]; then ok 'the next line is the next screen row of the same paragraph'; else bad 'the next line is the next screen row of the same paragraph'; fi

echo "== what NVDA spoke (speech.txt) =="
sed 's/^/   /' "${WORK}/speech.txt"
errs
echo "== ${passes} ok, ${fails} failed =="
[ "${fails}" = 0 ]
