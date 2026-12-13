using System.Diagnostics;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using Prism;
using Prism.Controls;
using PButton = Prism.Controls.Button;
using PImage = Prism.Controls.Image;
using PTreeView = Prism.Controls.TreeView;
using PContextMenu = Prism.Controls.ContextMenu;
using PTreeNode = Prism.Controls.TreeNode;
using PMenuItem = Prism.Controls.MenuItem;
using POrientation = Prism.Orientation;

namespace Prism.Sample.Embed;

/// <summary>A WinForms host over the pixel seam (c-abi.md §9c-§9d): one panel that blits the tree's 0x00RRGGBB surface
/// with Bitmap.LockBits Format32bppRgb, forwards its mouse through the pointer stream (context synthesis off, the
/// WM_CONTEXTMENU request forwarded as kind 5) and relayouts on resize. `--self-test` runs the two proofs a headless
/// test cannot (exit 0 held, 1 failed, 2 could not run, as Prism.UiaCheck): the blit's pixels are what the tree holds
/// (PrintWindow of the panel against the tree's own buffer), and a posted left press and release at the client point
/// prism_control_rect reports for the button (plus the panel's offset in the form) runs its action.</summary>
internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2);
        Application.EnableVisualStyles();
        var selfTest = args.Contains("--self-test");
        using var form = new HostForm(selfTest);
        Application.Run(form);
        return form.ExitCode;
    }
}

internal sealed class HostForm : Form
{
    // The demo image's colour. R and B differ, so a channel swap in the blit cannot pass.
    private const uint ImageColour = 0x00E0452A;
    // PW_RENDERFULLCONTENT is 2; 0 is the plain WM_PRINT route a child control takes (no DWM composition read-back).
    private static readonly uint PrintFlags = uint.TryParse(Environment.GetEnvironmentVariable("PRISM_PW_FLAGS"), out var f) ? f : 0;

    private readonly PrismTree _tree = new();
    private readonly PButton _button;
    private readonly PImage _image;
    private readonly PTreeView _files;
    private readonly PContextMenu _menu;
    private int _contextRequests;
    private bool _openMenu = true; // the self-test's first right-click leaves the menu shut, so a doubled request would be counted, not swallowed by the open menu
    private readonly Surface _surface = null!;
    private bool _actionRan;
    private int _paints;
    private bool _blackShot; // PrintWindow returned an all-black pixel: what a locked session gives, and the only failure that is exit 2

    public int ExitCode { get; private set; }

    public HostForm(bool selfTest)
    {
        Text = "prism embed";
        // 520x360 device-independent: scaled by the density the form was created at (the system DPI before it has a window).
        ClientSize = new Size(520 * DeviceDpi / 96, 360 * DeviceDpi / 96);
        StartPosition = FormStartPosition.CenterScreen;

        // A header above the panel, so the panel's origin in the form is not (0, 0): the embedded-control case
        // c-abi.md names (the host's client origin is not prism's surface origin). Docked, not placed at fixed
        // offsets, so the label's real (DPI-scaled) height decides where the panel starts. The panel is added first:
        // WinForms docks the last-added control first, so the Top label claims its strip before Fill takes the rest.
        AutoScaleMode = AutoScaleMode.Dpi;
        Padding = new Padding(12);
        _surface = new Surface(this) { Dock = DockStyle.Fill };
        Controls.Add(_surface);
        Controls.Add(new Label { Text = "host header", Dock = DockStyle.Top, AutoSize = true, Padding = new Padding(0, 0, 0, 6) });

        _tree.SetContextSynthesis(false); // this host forwards WM_CONTEXTMENU as kind 5; a synthesized request would double it
        var status = new Prism.Signals.StringSignal(_tree, "status: idle");
        var title = new TextBlock(_tree, "prism over a WinForms panel");
        var statusText = new TextBlock(_tree, "");
        statusText.BindText(status);
        _image = new PImage(_tree, "demo image");
        _image.BindPixels(Enumerable.Repeat(ImageColour, 8 * 8).ToArray(), 8, 8);
        _button = new PButton(_tree, "Press me") { Id = "press" };
        _button.Clicked += _ => { _actionRan = true; status.Value = "status: pressed"; };
        // Context requests (c-abi.md §9h) reach a program only through a control that hooks them: TreeView and TableView
        // do. Without one the request is not taken, which is what a right-click on this sample used to do.
        _files = new PTreeView(_tree, new PTreeNode[] { new PTreeNode("Documents", new[] { new PTreeNode("notes.txt") }, Expanded: true), new PTreeNode("Pictures") });
        _menu = new PContextMenu(_tree, new[] { new PMenuItem("Open", Id: "ctx-open"), new PMenuItem("Rename", Id: "ctx-rename") });
        _files.Context += (_, _, x, y) => { _contextRequests++; if (_openMenu) _menu.Open(x, y); };
        _tree.Root = new StackPanel(_tree, POrientation.Vertical, title, statusText, _image, _button, _files);

        Relayout(_surface.ClientSize);
        if (selfTest) Shown += async (_, _) => await RunSelfTest();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) _tree.Dispose();
        base.Dispose(disposing);
    }

    internal void Relayout(Size s)
    {
        if (_tree.Root is null || s.Width <= 0 || s.Height <= 0) return; // a resize before the tree is built (the constructor sizing the panel)
        // The host's density crosses as PixelOptions.Dpi (the box model) and FontScale (the glyph size: the bitmap face
        // has no continuous size, so a whole-number replication; 225% = 216 dpi is 2x).
        int dpi = _surface?.DeviceDpi ?? DeviceDpi;
        _tree.LayoutPixels((ushort)s.Width, (ushort)s.Height, new PixelOptions { Dpi = (ushort)dpi, FontScale = (byte)Math.Clamp((int)Math.Round(dpi / 96.0), 1, Limits.MaxFontScale) });
    }

    // ── the blit ────────────────────────────────────────────────────────────────────────────────────────────────

    internal unsafe void Blit(Graphics g, Size client)
    {
        _tree.FramePixels();
        var buf = _tree.Pixels();
        if (buf.Width != client.Width || buf.Height != client.Height) return; // a resize whose layout has not run yet
        using var bmp = new Bitmap(buf.Width, buf.Height, PixelFormat.Format32bppRgb);
        var data = bmp.LockBits(new Rectangle(0, 0, buf.Width, buf.Height), ImageLockMode.WriteOnly, PixelFormat.Format32bppRgb);
        try
        {
            // The surface's pitch is in pixels (uint), the bitmap's in bytes; both are 4 bytes a pixel, 0x00RRGGBB
            // little-endian = B, G, R, 0, which is Format32bppRgb's byte order.
            for (int y = 0; y < buf.Height; y++)
            {
                var src = buf.Data + (nint)y * buf.Stride * sizeof(uint);
                var dst = data.Scan0 + y * data.Stride;
                Buffer.MemoryCopy((void*)src, (void*)dst, buf.Width * 4, buf.Width * 4);
            }
        }
        finally { bmp.UnlockBits(data); }
        g.DrawImageUnscaled(bmp, 0, 0);
        _paints++;
    }

    // ── input: the pointer stream ───────────────────────────────────────────────────────────────────────────────

    private static PrismPointerButton ButtonOf(MouseButtons b) => b switch
    {
        MouseButtons.Right => PrismPointerButton.Secondary,
        MouseButtons.Middle => PrismPointerButton.Middle,
        _ => PrismPointerButton.Primary,
    };

    private static PrismMods ModsNow() =>
        (ModifierKeys.HasFlag(Keys.Shift) ? PrismMods.Shift : 0) | (ModifierKeys.HasFlag(Keys.Control) ? PrismMods.Ctrl : 0) |
        (ModifierKeys.HasFlag(Keys.Alt) ? PrismMods.Alt : 0);

    internal void Pointer(PrismPointerKind kind, int x, int y, MouseButtons b = MouseButtons.Left)
    {
        _tree.PointerEvent(kind, x, y, ButtonOf(b), mods: ModsNow());
        _surface.Invalidate();
    }

    internal void Wheel(int x, int y, int delta)
    {
        // WinForms reports 120 per notch; the ABI counts lines in 120ths, and a notch scrolls MouseWheelScrollLines lines
        // (3 by default: 360 per notch). A setting of 0 scrolls nothing; a negative one is WHEEL_PAGESCROLL, a page per notch.
        int lines = SystemInformation.MouseWheelScrollLines;
        if (lines == 0) return;
        bool page = lines < 0;
        int dy = page ? -delta : -delta * lines;
        if (_tree.PointerWheel(x, y, 0, dy, page ? PrismWheelUnit.Page : PrismWheelUnit.Line, ModsNow())) _surface.Invalidate();
    }

    internal void Context(int x, int y) => Pointer(PrismPointerKind.Context, x, y, MouseButtons.Right);

    internal void Resized(Size s)
    {
        Relayout(s);
        _surface?.Invalidate();
    }

    // ── --self-test ─────────────────────────────────────────────────────────────────────────────────────────────

    private async Task RunSelfTest()
    {
        int code;
        string? why;
        try { why = await SelfTest(); code = why is null ? 0 : 1; }
        catch (Exception e) { why = e.ToString(); code = 1; }
        var locked = Prism.Shared.LockApp.Locked();
        if (why is null) System.Console.WriteLine("PASS self-test" + (locked ? " (the session reports LockApp in the foreground, and it still held)" : ""));
        else if (locked && _blackShot && !why.Contains(";"))
        {
            code = 2;
            System.Console.WriteLine("CANNOT RUN: the Windows session is locked (LockApp is in the foreground), and the PrintWindow pixel check read black: " + why);
        }
        else System.Console.WriteLine("FAIL self-test: " + why);
        ExitCode = code;
        Close();
    }

    // Both checks run even when the first fails, so one run reports everything (a locked session fails PrintWindow only).
    private async Task<string?> SelfTest()
    {
        for (int i = 0; _paints == 0 && i < 100; i++) await Task.Delay(50);
        if (_paints == 0) return "the panel never painted";
        var failures = new List<string>();
        if (PixelCheck() is { } p) failures.Add(p);
        if (await ClickCheck() is { } c) failures.Add(c);
        if (await ContextCheck() is { } r) failures.Add(r);
        SaveShot();
        return failures.Count == 0 ? null : string.Join("; ", failures);
    }

    // PRISM_EMBED_SHOT=<path.png>: PrintWindow of the whole form (the context menu from the last check still open), for a look by eye.
    private void SaveShot()
    {
        if (Environment.GetEnvironmentVariable("PRISM_EMBED_SHOT") is not { Length: > 0 } path) return;
        using var bmp = new Bitmap(Width, Height, PixelFormat.Format32bppRgb);
        using (var g = Graphics.FromImage(bmp)) { var dc = g.GetHdc(); PrintWindow(Handle, dc, 2); g.ReleaseHdc(dc); }
        bmp.Save(path, ImageFormat.Png);
    }

    // (1) PrintWindow the panel, compare the demo Image's centre pixel with the colour the tree holds.
    private string? PixelCheck()
    {
        _tree.FramePixels();
        var r = _image.Rect;
        int cx = r.X + r.Width / 2, cy = r.Y + r.Height / 2;
        uint held = _tree.Pixels().Row(cy)[cx] & 0xFFFFFF;
        if (held != ImageColour) return $"the tree holds {held:X6} at the image centre ({cx},{cy}), expected {ImageColour:X6}";
        using var shot = new Bitmap(_surface.Width, _surface.Height, PixelFormat.Format32bppRgb);
        using var viaClient = new Bitmap(_surface.Width, _surface.Height, PixelFormat.Format32bppRgb);
        bool ok;
        using (var g = Graphics.FromImage(shot))
        {
            var dc = g.GetHdc();
            ok = PrintWindow(_surface.Handle, dc, PrintFlags);
            g.ReleaseHdc(dc);
        }
        // Diagnostic only (not an assertion): the same panel painted by WM_PRINTCLIENT into a memory DC, which needs no
        // compositor, so it tells a broken blit from a PrintWindow the session cannot serve.
        using (var g = Graphics.FromImage(viaClient))
        {
            var dc = g.GetHdc();
            SendMessage(_surface.Handle, 0x0318 /* WM_PRINTCLIENT */, dc, (IntPtr)4 /* PRF_CLIENT */);
            g.ReleaseHdc(dc);
        }
        uint got = (uint)shot.GetPixel(cx, cy).ToArgb() & 0xFFFFFF;
        uint viaPc = (uint)viaClient.GetPixel(cx, cy).ToArgb() & 0xFFFFFF;
        System.Console.WriteLine($"pixel ({cx},{cy}): tree {held:X6}, PrintWindow {got:X6} (returned {ok}), WM_PRINTCLIENT {viaPc:X6}");
        if (!ok) return "PrintWindow failed";
        _blackShot = got == 0 && held != 0;
        return got == held ? null : $"PrintWindow shows {got:X6} at the image centre, the tree holds {held:X6}";
    }

    // (2) Post a left press and release at the button's centre: prism_control_rect's point is in the panel's client
    // space; the test goes through the FORM's client space (plus the panel's offset) and back.
    private async Task<string?> ClickCheck()
    {
        var b = _button.Rect;
        var inForm = new Point(b.X + b.Width / 2 + _surface.Left, b.Y + b.Height / 2 + _surface.Top);
        var inPanel = _surface.PointToClient(PointToScreen(inForm));
        if (inPanel != new Point(b.X + b.Width / 2, b.Y + b.Height / 2)) return $"panel offset: form point {inForm} maps to panel {inPanel}";
        if (_actionRan) return "the button's action ran before any click";
        IntPtr lp = (IntPtr)((inPanel.Y << 16) | (inPanel.X & 0xFFFF));
        PostMessage(_surface.Handle, 0x0200 /* WM_MOUSEMOVE */, IntPtr.Zero, lp);
        PostMessage(_surface.Handle, 0x0201 /* WM_LBUTTONDOWN */, (IntPtr)1 /* MK_LBUTTON */, lp);
        PostMessage(_surface.Handle, 0x0202 /* WM_LBUTTONUP */, IntPtr.Zero, lp);
        for (int i = 0; !_actionRan && i < 60; i++) await Task.Delay(50);
        return _actionRan ? null : $"the button's action did not run after a posted press and release at panel ({inPanel.X},{inPanel.Y})";
    }

    // (3) A real right-click: a posted press and release makes the system send WM_CONTEXTMENU, which the panel forwards
    // as kind 5 with synthesis off, so exactly one request must run (a second would be the router's synthesis too).
    // The first click leaves the menu shut so a second request is counted; the second click opens it.
    private async Task<string?> ContextCheck()
    {
        var r = _files.Rect;
        var at = new Point(r.X + 10, r.Y + 8);
        if (_contextRequests != 0) return "a context request ran before any right-click";
        _openMenu = false;
        await RightClick(at);
        System.Console.WriteLine($"context requests after one right-click: {_contextRequests}");
        if (_contextRequests != 1) return $"a right press and release at panel ({at.X},{at.Y}) made {_contextRequests} context requests, expected exactly 1";
        _openMenu = true;
        await RightClick(at);
        var m = _menu.Rect;
        System.Console.WriteLine($"second right-click: requests {_contextRequests}, overlay empty {_tree.OverlayIsEmpty()}, menu {m.Width}x{m.Height} px");
        if (_contextRequests != 2 || _tree.OverlayIsEmpty()) return "the second right-click did not open the context menu";
        // A cell-sized menu (the pixel host's bug: 8x4) is invisible; one row of the face is 16 px or more.
        return m.Width >= 32 && m.Height >= 32 ? null : $"the context menu is {m.Width}x{m.Height} px, a sliver";
    }

    private async Task RightClick(Point at)
    {
        IntPtr lp = (IntPtr)((at.Y << 16) | (at.X & 0xFFFF));
        PostMessage(_surface.Handle, 0x0200 /* WM_MOUSEMOVE */, IntPtr.Zero, lp);
        PostMessage(_surface.Handle, 0x0204 /* WM_RBUTTONDOWN */, (IntPtr)2 /* MK_RBUTTON */, lp);
        PostMessage(_surface.Handle, 0x0205 /* WM_RBUTTONUP */, IntPtr.Zero, lp);
        int before = _contextRequests;
        for (int i = 0; _contextRequests == before && i < 60; i++) await Task.Delay(50);
        await Task.Delay(300); // a duplicate request would arrive right behind the first
    }

    [DllImport("user32.dll")] private static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
}

/// <summary>The panel the tree is blitted into. Painting is the whole of OnPaint (no background erase).</summary>
internal sealed class Surface : Panel
{
    private const int WM_CONTEXTMENU = 0x007B;
    private readonly HostForm _host;

    public Surface(HostForm host)
    {
        _host = host;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.Opaque | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer, true);
    }

    protected override void OnPaint(PaintEventArgs e) => _host.Blit(e.Graphics, ClientSize);
    protected override void OnResize(EventArgs e) { base.OnResize(e); _host.Resized(ClientSize); }
    // The first layout ran before the panel had a window (so on the default DPI); a move to another monitor changes it.
    protected override void OnHandleCreated(EventArgs e) { base.OnHandleCreated(e); _host.Resized(ClientSize); }
    protected override void OnDpiChangedAfterParent(EventArgs e) { base.OnDpiChangedAfterParent(e); _host.Resized(ClientSize); }
    protected override void OnMouseMove(MouseEventArgs e) { base.OnMouseMove(e); _host.Pointer(PrismPointerKind.Move, e.X, e.Y, e.Button); }
    protected override void OnMouseDown(MouseEventArgs e) { base.OnMouseDown(e); _host.Pointer(PrismPointerKind.Down, e.X, e.Y, e.Button); }
    protected override void OnMouseUp(MouseEventArgs e) { base.OnMouseUp(e); _host.Pointer(PrismPointerKind.Up, e.X, e.Y, e.Button); }
    protected override void OnMouseWheel(MouseEventArgs e) { base.OnMouseWheel(e); _host.Wheel(e.X, e.Y, e.Delta); }
    protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); _host.Pointer(PrismPointerKind.Leave, -1, -1, MouseButtons.None); }

    protected override void WndProc(ref Message m)
    {
        // WM_CONTEXTMENU: lParam is the SCREEN point, or -1 for the keyboard (Menu key, Shift+F10). This sample forwards no
        // keyboard to prism (a host that does sends the context request as a key), so the -1 case is left to the default.
        if (m.Msg == WM_CONTEXTMENU && (long)m.LParam != -1)
        {
            var p = PointToClient(new Point((short)((long)m.LParam & 0xFFFF), (short)(((long)m.LParam >> 16) & 0xFFFF)));
            _host.Context(p.X, p.Y);
            return;
        }
        base.WndProc(ref m);
    }
}
