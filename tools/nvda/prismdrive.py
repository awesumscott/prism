# NVDA global plugin for the browser host's screen-reader check (accessibility-web.md, tracker 01M8XMDMMP).
# Runs inside a portable NVDA with the "No speech" synthesizer. NVDA follows the foreground window and takes its key
# commands through a low-level keyboard hook, neither of which a process launched through WSL interop can use, so
# this plugin drives NVDA from within: it reads command lines appended to $PRISM_NVDA_DIR\cmd.txt, finds the
# browser's document by owner process, takes its browse-mode tree interceptor, calls the same scripts a key would
# call, and writes what NVDA would speak (the speech.extensions.pre_speech action: the sequence handed to the
# synthesizer) to speech.txt as "S <text>" lines, only while a command runs (NVDA also speaks the foreground
# application, and none of that belongs in a file). Other results go to events.txt: "done <n>" after command n,
# "err <n> <message>" when it failed.
# Commands:
#   attach <browser pid> <document title>   find the document, make its tree interceptor
#   wait                                    load the browse-mode buffer, retrying until NVDA's in-process code is in
#                                           the browser (it goes in when the browser is the foreground once)
#   sync <tag>                              write "sync <tag>" to events.txt once everything before it has run
#   top | script <name>                     caret to the start; call script_<name> (quick nav, activatePosition, ...)
#   setvalue <n>                            IAccessibleValue::setCurrentValue on the object at the caret
#   mark <text> | dump <file> | caret | state | fg | restorefg <hwnd hex> | sleep <s> | quit
import ctypes
import ctypes.wintypes as wt
import os
import threading
import time
import traceback

import api
import globalPluginHandler
import queueHandler
import textInfos
import treeInterceptorHandler
import winUser
from logHandler import log
from NVDAObjects.IAccessible import getNVDAObjectFromEvent
from speech.extensions import pre_speech

DIR = os.environ.get("PRISM_NVDA_DIR", "")
_lock = threading.Lock()
_user32 = ctypes.windll.user32
_enum_proto = ctypes.WINFUNCTYPE(ctypes.c_bool, wt.HWND, wt.LPARAM)


def _append(name, text):
    with _lock, open(os.path.join(DIR, name), "a", encoding="utf-8", newline="\n") as f:
        f.write(text + "\n")


def _flat(seq):
    return " ".join(s.strip() for s in seq if isinstance(s, str) and s.strip())


def _cls(h):
    b = ctypes.create_unicode_buffer(256)
    _user32.GetClassNameW(h, b, 256)
    return b.value


def _fg():
    h = _user32.GetForegroundWindow()
    t = ctypes.create_unicode_buffer(256)
    _user32.GetWindowTextW(h, t, 256)
    return "%x %s %r" % (h, _cls(h), t.value[:30])


def _find_document_hwnds(pid):
    """The render widgets (Chromium) or content windows (Gecko) owned by the browser process pid. A minimized or
    covered window parks its document in a hidden top-level window, so the frame's title cannot find it; the
    owner process, which the caller started, can."""
    found = []

    def consider(h, _):
        p = wt.DWORD(0)
        _user32.GetWindowThreadProcessId(h, ctypes.byref(p))
        if p.value == pid and _cls(h) in ("Chrome_RenderWidgetHostHWND", "MozillaContentWindowClass"):
            found.append(h)
        return True

    def top(h, _):
        consider(h, 0)
        _user32.EnumChildWindows(h, _enum_proto(consider), 0)
        return True

    _user32.EnumWindows(_enum_proto(top), 0)
    return found


class GlobalPlugin(globalPluginHandler.GlobalPlugin):
    def __init__(self):
        super().__init__()
        self.ti = None
        self.obj = None
        self.n = 0
        self.rec = False
        pre_speech.register(self._on_speech)
        if DIR:
            threading.Thread(target=self._poll, daemon=True).start()
        log.info("prismdrive loaded, dir=%s" % DIR)
        if DIR:
            _append("events.txt", "ready")

    def terminate(self):
        pre_speech.unregister(self._on_speech)
        super().terminate()

    def _on_speech(self, speechSequence=None, **kw):
        t = _flat(speechSequence or [])
        if t and self.rec:
            _append("speech.txt", "S " + t)

    def _poll(self):
        path = os.path.join(DIR, "cmd.txt")
        pos = 0
        while True:
            time.sleep(0.1)
            try:
                with open(path, "rb") as f:
                    f.seek(pos)
                    data = f.read()
                nl = data.rfind(b"\n")
                if nl < 0:
                    continue
                pos += nl + 1
                for line in data[: nl + 1].decode("utf-8").splitlines():
                    if line.startswith("sleep "):
                        time.sleep(float(line.split()[1]))
                    elif line == "wait":
                        self._wait_ready()
                    elif line.startswith("sync "):
                        _append("events.txt", line)
                    elif line.strip():
                        n = self.n + 1  # the number _run will take
                        done = threading.Event()
                        queueHandler.queueFunction(queueHandler.eventQueue, self._run, line, done)
                        if not done.wait(60):
                            # the command never finished: say so, and stop, so a later `sync` cannot report a state it never reached
                            _append("events.txt", "err %d timeout" % n)
                            return
            except FileNotFoundError:
                pass
            except Exception:
                _append("events.txt", "err poll " + traceback.format_exc().replace("\n", " | "))

    def _run(self, line, done):
        self.n += 1
        try:
            verb, _, arg = line.partition(" ")
            self.rec = True
            getattr(self, "c_" + verb)(arg.strip())
            _append("events.txt", "done %d" % self.n)
        except Exception:
            _append("events.txt", "err %d %s" % (self.n, traceback.format_exc().replace("\n", " | ")))
        finally:
            self.rec = False
            done.set()

    def _wait_ready(self):
        """On the poll thread, not the NVDA event queue, which the load itself needs. Until NVDA's in-process code
        is in the browser the load fails ("binding handle is invalid"), so it is started again every two seconds."""
        self.n += 1
        t0 = time.time()
        last = 0
        while time.time() - t0 < 40:
            if self.ti is not None and self.ti.isReady:
                _append("events.txt", "done %d" % self.n)
                return
            if self.ti is not None and time.time() - last > 2:
                last = time.time()
                queueHandler.queueFunction(queueHandler.eventQueue, self._try_load)
            time.sleep(0.2)
        _append("events.txt", "err %d buffer never ready" % self.n)

    def _try_load(self):
        try:
            if not self.ti.isLoading and not self.ti.isReady:
                self.ti.loadBuffer()
        except Exception as e:
            _append("events.txt", "load retry: %s" % e)

    def c_attach(self, arg):
        pid, _, title = arg.partition(" ")
        hs = _find_document_hwnds(int(pid))
        if not hs:
            raise RuntimeError("no document window of process %s" % pid)
        for h in hs:
            obj = getNVDAObjectFromEvent(h, winUser.OBJID_CLIENT, 0)
            if obj is None or title not in (obj.name or ""):
                continue
            ti = treeInterceptorHandler.update(obj, force=True)
            _append("events.txt", "attach hwnd=%x role=%s name=%r ti=%s" % (h, obj.role, obj.name, type(ti).__name__))
            if ti is not None:
                self.obj, self.ti = obj, ti
                api.setFocusObject(obj)
                api.setNavigatorObject(obj)
                return
        raise RuntimeError("no tree interceptor")

    def c_script(self, name):
        getattr(self.ti, "script_" + name)(None)

    def c_top(self, arg):
        self.ti.makeTextInfo(textInfos.POSITION_FIRST).updateCaret()

    def c_setvalue(self, arg):
        """IAccessibleValue::setCurrentValue(n) on the object at the caret, `times` times: the mirror moves one step
        toward n per call, as Edge's UIA RangeValue.SetValue does."""
        from comtypes.gen import IAccessible2Lib as IA2

        n, _, times = arg.partition(" ")
        obj = self.ti.makeTextInfo(textInfos.POSITION_CARET).NVDAObjectAtStart
        v = obj.IAccessibleObject.QueryInterface(IA2.IAccessibleValue)
        before = v.currentValue
        for _ in range(int(times or 1)):
            v.setCurrentValue(float(n))
            time.sleep(0.15)
        _append("events.txt", "setvalue on %r: %s -> %s (min %s max %s) accValue=%r" % (
            obj.name, before, v.currentValue, v.minimumValue, v.maximumValue,
            obj.IAccessibleObject.accValue(obj.IAccessibleChildID)))

    def c_mark(self, text):
        _append("speech.txt", "M " + text)

    def c_dump(self, name):
        info = self.ti.makeTextInfo(textInfos.POSITION_ALL)
        with open(os.path.join(DIR, name), "w", encoding="utf-8") as f:
            f.write(info.text)

    def c_caret(self, arg):
        info = self.ti.makeTextInfo(textInfos.POSITION_CARET)
        info.expand(textInfos.UNIT_LINE)
        _append("events.txt", "caret %r" % info.text)

    def c_state(self, arg):
        t = self.ti
        _append("events.txt", "state ready=%s loading=%s handle=%s passThrough=%s fg=%s" % (
            t.isReady, t.isLoading, t.VBufHandle, t.passThrough, _fg()))

    def c_fg(self, arg):
        _append("events.txt", "fg %x" % _user32.GetForegroundWindow())

    def c_restorefg(self, arg):
        """Hand the foreground back to the window that had it before the browser started, which the browser took
        when it opened: NVDA runs in the foreground's thread of input, so this one call is allowed."""
        _user32.SetForegroundWindow(int(arg, 16))
        time.sleep(0.5)
        _append("events.txt", "foreground now %s" % _fg())

    def c_quit(self, arg):
        import core

        core.triggerNVDAExit()
