// Windows UI Automation client for the browser host's accessibility mirror (docs/accessibility-web.md, tracker
// 01M8XMDMM). Starts headed Edge on the served web_demo page with a throwaway profile, then drives the mirror the
// way a Windows screen reader's activate does: through UIA patterns, never SendInput or a screen read.
//   prism-uia-check.exe <url> [--dump] [--probe]
// --probe: the url is examples/web/range-probe.html; asserts what UIA reports for a range input with and without
// aria-valuetext and for a div role=slider (the engine premise of "Slider value text"), and nothing of the web demo.
// Exit 0: every assertion held; 1: an assertion failed; 2: could not run (no Edge, no window, UIA denied).
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;
using System.Windows.Automation;

static class UiaCheck
{
    static int fails;
    static int passes;

    static void Ok(bool cond, string msg)
    {
        if (cond) { passes++; Console.WriteLine("ok   " + msg); }
        else { fails++; Console.WriteLine("FAIL " + msg); }
    }

    static string? EdgePath()
    {
        foreach (var root in new[] { Environment.GetEnvironmentVariable("ProgramFiles(x86)"), Environment.GetEnvironmentVariable("ProgramFiles") })
        {
            if (root is null) continue;
            var p = Path.Combine(root, "Microsoft", "Edge", "Application", "msedge.exe");
            if (File.Exists(p)) return p;
        }
        return null;
    }

    static T? Until<T>(Func<T?> f, int ms = 15000) where T : class
    {
        var t0 = Environment.TickCount64;
        for (; ; )
        {
            T? v = null;
            try { v = f(); } catch (ElementNotAvailableException) { } catch (InvalidOperationException) { }
            if (v is not null) return v;
            if (Environment.TickCount64 - t0 > ms) return null;
            Thread.Sleep(100);
        }
    }

    static AutomationElement? Find(AutomationElement root, ControlType type, string? name = null)
    {
        Condition cond = name is null
            ? new PropertyCondition(AutomationElement.ControlTypeProperty, type)
            : new AndCondition(new PropertyCondition(AutomationElement.ControlTypeProperty, type), new PropertyCondition(AutomationElement.NameProperty, name));
        return root.FindFirst(TreeScope.Descendants, cond);
    }

    static void Dump(AutomationElement e, int depth)
    {
        if (depth > 14) return;
        var pats = string.Join(",", e.GetSupportedPatterns().Select(p => p.ProgrammaticName.Replace("PatternIdentifiers.Pattern", "")));
        var r = e.Current.BoundingRectangle;
        Console.WriteLine($"{new string(' ', depth * 2)}{e.Current.ControlType.ProgrammaticName.Replace("ControlType.", "")} \"{e.Current.Name}\" id={e.Current.AutomationId} [{pats}] {(r.IsEmpty ? "" : $"{r.X:F0},{r.Y:F0} {r.Width:F0}x{r.Height:F0}")}");
        for (var c = TreeWalker.RawViewWalker.GetFirstChild(e); c is not null; c = TreeWalker.RawViewWalker.GetNextSibling(c)) Dump(c, depth + 1);
    }

    // The demo's status line, read back through UIA: its text is the Text element's Name.
    static Dictionary<string, int>? Status(AutomationElement doc)
    {
        foreach (AutomationElement t in doc.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text)))
        {
            var n = t.Current.Name;
            if (!n.StartsWith("keys held: ")) continue;
            var d = new Dictionary<string, int>();
            foreach (Match m in Regex.Matches(n, @"([a-z_ ]+?): (-?\d+)")) d[m.Groups[1].Value.Trim()] = int.Parse(m.Groups[2].Value);
            return d;
        }
        return null;
    }

    static Dictionary<string, int>? StatusWhere(AutomationElement doc, Func<Dictionary<string, int>, bool> pred, int ms = 5000)
    {
        Dictionary<string, int>? last = null;
        Until<object>(() => { last = Status(doc); return last is not null && pred(last) ? last : null; }, ms);
        return last;
    }

    static double RangeNow(AutomationElement e) => ((RangeValuePattern)e.GetCurrentPattern(RangeValuePattern.Pattern)).Current.Value;

    static bool[] Selected(List<AutomationElement> rows) =>
        rows.Select(r => ((SelectionItemPattern)r.GetCurrentPattern(SelectionItemPattern.Pattern)).Current.IsSelected).ToArray();

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern IntPtr GetForegroundWindow();
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);

    // A locked workstation shows LockApp in the foreground. Edge's page is then hidden, and Chromium builds no
    // accessibility tree for a hidden page: the document is empty and no control can be found.
    static bool Locked()
    {
        var fg = GetForegroundWindow();
        if (fg == IntPtr.Zero) return false;
        GetWindowThreadProcessId(fg, out var pid);
        try { return Process.GetProcessById((int)pid).ProcessName.Equals("LockApp", StringComparison.OrdinalIgnoreCase); }
        catch (ArgumentException) { return false; }
    }

    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
    struct JobLimits // JOBOBJECT_EXTENDED_LIMIT_INFORMATION (x64)
    {
        public long PerProcessUserTimeLimit, PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass, SchedulingClass;
        public ulong ReadOps, WriteOps, OtherOps, ReadBytes, WriteBytes, OtherBytes;
        public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
    }
    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    static extern IntPtr CreateJobObjectW(IntPtr attrs, IntPtr name);
    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    static extern bool SetInformationJobObject(IntPtr job, int cls, ref JobLimits info, uint size);
    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    static extern bool AssignProcessToJobObject(IntPtr job, IntPtr proc);
    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    static extern IntPtr GetCurrentProcess();

    // This process joins a kill-on-close job before it starts Edge, so Edge and every helper it spawns are in the job
    // from their first instruction. The `finally` below ends Edge on every path this process controls; the job covers
    // the ones it does not: killed from WSL (Ctrl-C, timeout, SIGKILL of the interop proxy) or crashed, the job's last
    // handle closes with this process and Windows ends the whole Edge tree. The handle is never closed on purpose.
    static bool JoinKillOnCloseJob()
    {
        var job = CreateJobObjectW(IntPtr.Zero, IntPtr.Zero);
        if (job == IntPtr.Zero) return false;
        var info = new JobLimits { LimitFlags = 0x2000 }; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        return SetInformationJobObject(job, 9, ref info, (uint)System.Runtime.InteropServices.Marshal.SizeOf<JobLimits>()) // JobObjectExtendedLimitInformation
            && AssignProcessToJobObject(job, GetCurrentProcess());
    }

    static int Main(string[] args)
    {
        if (Locked()) { Console.WriteLine("CANNOT RUN: the Windows session is locked (LockApp is in the foreground); Edge hides the page and exposes no web tree"); return 2; }
        var url = args.Length > 0 ? args[0] : null;
        var dump = args.Contains("--dump");
        if (url is null) { Console.WriteLine("usage: prism-uia-check.exe <url> [--dump] [--probe]"); return 2; }
        var edge = EdgePath();
        if (edge is null) { Console.WriteLine("CANNOT RUN: msedge.exe not found under Program Files"); return 2; }
        if (!JoinKillOnCloseJob()) { Console.WriteLine("CANNOT RUN: could not join a kill-on-close job object, so an interrupted run would leave Edge behind"); return 2; }
        var profile = Path.Combine(Path.GetTempPath(), "prism-uia-" + Guid.NewGuid().ToString("N"));
        Process? proc = null;
        try
        {
            // Chromium builds a page's accessibility tree only once it sees an assistive technology, and a UIA client
            // launched through WSL interop did not reliably count as one (the page's document came back empty in 6 of 8
            // runs, with or without event handlers registered). --force-renderer-accessibility is Chromium's own switch
            // for "an assistive technology is present"; it changes when the tree is built, not what the tree holds.
            proc = Process.Start(new ProcessStartInfo(edge,
                $"--user-data-dir=\"{profile}\" --no-first-run --no-default-browser-check --disable-sync --force-renderer-accessibility --new-window \"{url}\"")
            { UseShellExecute = false });
            if (proc is null) { Console.WriteLine("CANNOT RUN: Edge did not start"); return 2; }
            Console.WriteLine($"edge pid {proc.Id}, profile {profile}");
            return args.Contains("--probe") ? Probe(proc, dump) : Run(proc, dump);
        }
        catch (Exception e)
        {
            Console.WriteLine("CANNOT RUN: " + e);
            return 2;
        }
        finally
        {
            try { proc?.Kill(true); } catch { }
            // Helpers of this profile can outlive the main process: end whatever still names the profile.
            try
            {
                var ps = Process.Start(new ProcessStartInfo("powershell.exe",
                    $"-NoProfile -Command \"Get-CimInstance Win32_Process -Filter \\\"Name='msedge.exe'\\\" | Where-Object {{ $_.CommandLine -like '*{Path.GetFileName(profile)}*' }} | ForEach-Object {{ Stop-Process -Id $_.ProcessId -Force }}\"")
                { UseShellExecute = false, CreateNoWindow = true });
                ps?.WaitForExit(20000);
            }
            catch { }
            Thread.Sleep(500);
            try { Directory.Delete(profile, true); } catch { }
        }
    }

    static string? ValueOf(AutomationElement e) =>
        e.TryGetCurrentPattern(ValuePattern.Pattern, out var p) ? ((ValuePattern)p).Current.Value : null;

    // The engine premise: Value reads the text where there is one and the number where there is not; RangeValue is the number.
    static int Probe(Process proc, bool dump)
    {
        var win = Until(() =>
        {
            foreach (AutomationElement w in AutomationElement.RootElement.FindAll(TreeScope.Children, Condition.TrueCondition))
                if (w.Current.ProcessId == proc.Id && w.Current.ControlType == ControlType.Window && w.Current.BoundingRectangle.Width > 0) return w;
            return null;
        });
        if (win is null) { Console.WriteLine("CANNOT RUN: no Edge window visible to UIA"); return 2; }
        Console.WriteLine($"window \"{win.Current.Name}\"");
        var first = Until(() => Find(win, ControlType.Slider, "with text"), 30000);
        if (dump) Dump(win, 0);
        if (first is null) { Console.WriteLine("CANNOT RUN: no Slider named \"with text\" in Edge's UIA tree"); return 2; }
        foreach (var (name, want) in new[] { ("with text", "low"), ("without text", "3"), ("div slider", "low") })
        {
            var e = Find(win, ControlType.Slider, name);
            Ok(e is not null, $"a Slider named \"{name}\" is in the UIA tree");
            if (e is null) continue;
            var v = ValueOf(e);
            var rv = (RangeValuePattern)e.GetCurrentPattern(RangeValuePattern.Pattern);
            Console.WriteLine($"probe {name}: Value \"{v}\" RangeValue {rv.Current.Value} range {rv.Current.Minimum}..{rv.Current.Maximum}");
            Ok(v == want, $"{name}: Value reads \"{v}\" (wanted \"{want}\")");
            Ok(rv.Current.Value == 3, $"{name}: RangeValue reads {rv.Current.Value} (wanted 3)");
        }
        Console.WriteLine($"{passes} ok, {fails} failed");
        return fails == 0 ? 0 : 1;
    }

    static int Run(Process proc, bool dump)
    {
        // The browser's top-level window: a child of the desktop owned by this process.
        var win = Until(() =>
        {
            foreach (AutomationElement w in AutomationElement.RootElement.FindAll(TreeScope.Children, Condition.TrueCondition))
                if (w.Current.ProcessId == proc.Id && w.Current.ControlType == ControlType.Window && w.Current.BoundingRectangle.Width > 0) return w;
            return null;
        });
        if (win is null) { Console.WriteLine("CANNOT RUN: no Edge window visible to UIA (denied, or Edge handed off to another process)"); return 2; }
        Console.WriteLine($"window \"{win.Current.Name}\"");

        // The page's mirror appears once the wasm is up: its Pause button.
        var pause = Until(() => Find(win, ControlType.Button, "Pause"), 30000);
        if (dump) Dump(win, 0);
        if (pause is null) { Console.WriteLine("CANNOT RUN: no button named Pause in Edge's UIA tree (mirror absent, or UIA not exposed)"); return 2; }

        var before = StatusWhere(win, _ => true);
        Ok(before is not null, "the status line is readable through UIA (Text named \"keys held: ...\")");
        if (before is null) return 1;
        Console.WriteLine("status before: " + string.Join(" ", before.Select(kv => kv.Key + "=" + kv.Value)));

        // --- Pause: InvokePattern on a pointer-events:none element ---------------------------------------------------
        Ok(pause.GetSupportedPatterns().Contains(InvokePattern.Pattern), "the Pause button supports InvokePattern");
        for (var round = 1; round <= 2; round++)
        {
            var was = Status(win)!["paused"];
            ((InvokePattern)pause.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
            var after = StatusWhere(win, s => s["paused"] != was);
            Ok(after is not null && after["paused"] == 1 - was, $"Invoke #{round} on Pause toggles the module's paused {was} -> {after?["paused"]}");
            pause = Find(win, ControlType.Button, "Pause") ?? pause;
        }

        // --- Slider: RangeValuePattern ---------------------------------------------------------------------------------
        var slider = Find(win, ControlType.Slider, "level");
        Ok(slider is not null, "a Slider named \"level\" is in the UIA tree");
        if (slider is not null)
        {
            var rv = (RangeValuePattern)slider.GetCurrentPattern(RangeValuePattern.Pattern);
            // Own units (accessibility-web.md "Slider value text"): the demo's "level" is 0..100 step 5, the range is that
            // and not a scale the page made up, and Value (the aria-valuetext) is the same number as text.
            Ok(rv.Current.Minimum == 0 && rv.Current.Maximum == 100, $"the range is {rv.Current.Minimum}..{rv.Current.Maximum}, wanted 0..100");
            string? ValueText() => ValueOf(slider);
            // The page turns a range input's change into focus plus the key that moves the value, so the module takes a
            // step, End or Home and the element then shows what the module says: 100 and 0 are set exactly.
            rv.SetValue(100);
            var s1 = StatusWhere(win, s => s["slider"] == 100);
            Ok(s1 is not null && s1["slider"] == 100, $"SetValue(100) moves the module's slider to {s1?["slider"]} (wanted 100)");
            Ok(Until(() => Math.Abs(RangeNow(slider) - 100) < 0.5 ? slider : null, 5000) is not null, $"RangeValue reads back 100 (read {RangeNow(slider)})");
            Ok(Until(() => ValueText() == "100" ? slider : null, 5000) is not null, $"Value reads \"100\" (read \"{ValueText()}\")");
            rv.SetValue(0);
            var s2 = StatusWhere(win, s => s["slider"] == 0);
            Ok(s2 is not null && s2["slider"] == 0, $"SetValue(0) moves the module's slider to {s2?["slider"]} (wanted 0)");
            Ok(Until(() => Math.Abs(RangeNow(slider)) < 0.5 ? slider : null, 5000) is not null, $"RangeValue reads back 0 (read {RangeNow(slider)})");
            Ok(Until(() => ValueText() == "0" ? slider : null, 5000) is not null, $"Value reads \"0\" (read \"{ValueText()}\")");
            rv.SetValue(50);
            var s3 = StatusWhere(win, s => s["slider"] > 0);
            Ok(s3 is not null && s3["slider"] == 5, $"SetValue(50) from 0 is one step up: module slider {s3?["slider"]} (wanted 5)");
            Ok(Until(() => s3 is not null && Math.Abs(RangeNow(slider) - s3["slider"]) < 0.5 ? slider : null, 5000) is not null,
                $"RangeValue equals the module's number (read {RangeNow(slider)}, module {s3?["slider"]})");
            Ok(Until(() => s3 is not null && ValueText() == s3["slider"].ToString() ? slider : null, 5000) is not null,
                $"Value equals that number as text (read \"{ValueText()}\", module {s3?["slider"]})");
        }

        // --- Table: GridPattern and SelectionItemPattern --------------------------------------------------------------
        var grid = Until(() => { foreach (AutomationElement e in win.FindAll(TreeScope.Descendants, Condition.TrueCondition)) if (e.GetSupportedPatterns().Contains(GridPattern.Pattern)) return e; return null; }, 5000);
        Ok(grid is not null, "an element with GridPattern is in the UIA tree (the table's role=grid)");
        if (grid is not null)
        {
            var gp = (GridPattern)grid.GetCurrentPattern(GridPattern.Pattern);
            Console.WriteLine($"grid rows={gp.Current.RowCount} cols={gp.Current.ColumnCount}");
            Ok(gp.Current.RowCount == 3, $"the grid has {gp.Current.RowCount} rows (wanted 3)");
            var cell = gp.GetItem(1, 0);
            Console.WriteLine($"cell(1,0) \"{cell.Current.Name}\" {cell.Current.ControlType.ProgrammaticName}");
            var rows = new List<AutomationElement>();
            foreach (AutomationElement e in grid.FindAll(TreeScope.Descendants, Condition.TrueCondition))
                if (e.GetSupportedPatterns().Contains(SelectionItemPattern.Pattern) && new[] { "A-101", "B-202", "C-303" }.Contains(e.Current.Name)) rows.Add(e);
            Ok(rows.Count == 3, $"three rows (A-101, B-202, C-303) support SelectionItemPattern: {rows.Count}");
            if (rows.Count == 3)
            {
                // The module's selected row (the demo selects the first) reads back through SelectionItem.IsSelected.
                var sel0 = Selected(rows);
                Ok(sel0.SequenceEqual(new[] { true, false, false }), $"SelectionItem.IsSelected reads the module's selected row: {string.Join(",", sel0)} (wanted True,False,False)");
                ((SelectionItemPattern)rows[0].GetCurrentPattern(SelectionItemPattern.Pattern)).Select();
                Thread.Sleep(500);
                Ok(Selected(rows).SequenceEqual(new[] { true, false, false }), $"Select on the selected row leaves it selected: {string.Join(",", Selected(rows))}");
                // Select on another row: Chromium answers it with a click on the row's element, which reaches the mirror's
                // click listener, and a table row offers no verb (it is operated by activate_at, accessibility-web.md "Not
                // designed here"), so the module's selection does not move. A KNOWN MISMATCH, printed and not failed; it is a
                // pass the day a row takes a verb.
                ((SelectionItemPattern)rows[2].GetCurrentPattern(SelectionItemPattern.Pattern)).Select();
                var moved = Until(() => Selected(rows)[2] ? rows : null, 2500) is not null;
                Console.WriteLine(moved
                    ? $"ok   SelectionItem.Select on row C-303 moves the module's selection: {string.Join(",", Selected(rows))}"
                    : $"note SelectionItem.Select on row C-303 did not move the module's selection (a row has no verb): {string.Join(",", Selected(rows))}");
            }
        }

        Console.WriteLine($"{passes} ok, {fails} failed");
        return fails == 0 ? 0 : 1;
    }
}
