using Prism;
using Prism.Controls;
using Prism.Signals;

namespace Prism.Sample;

/// <summary>The `examples/app_tree.zig` tree in C#: a title, a status TextBlock bound to a StringSignal, a
/// Save button that sets the status, a cap-gated Delete button, a Checkbox, the overlay buttons (a ContextMenu
/// and a Popup) and a TableView. `--mode terminal|native|window` picks the run mode (default terminal on
/// Linux/macOS, native on Windows; window needs a library built with the desktop host).
///
/// `--exit-after-ticks &lt;n&gt;` counts OnTick firings (which fire on the run thread per c-abi.md §8)
/// and calls `tree.RequestQuit()` on the n-th — RequestQuit must be called on the run thread (c-abi.md
/// §8), so a background timer cannot do this; the tick hook is the only sound way to end a run
/// programmatically for an automated probe. A clean exit 0 with this flag set is therefore evidence
/// that the run mode opened, pumped at least n ticks, and closed cleanly through the ABI.
///
/// `--print-rows` runs the headless seam (c-abi.md §9) before Run: Layout(60, 12) then Text() to
/// stdout, so the same exe proves the headless seam on whatever OS it runs on, independent of the run
/// mode.
///
/// `--admin` grants the ADMIN cap to the Delete button's and the ContextMenu's `InvokeCaps`. Without it
/// Delete is cap-denied and does nothing — correct, and indistinguishable from a broken button unless
/// you can run both — and the menu's "Delete permanently" row is grayed and unchoosable.
///
/// The "Context menu" and "Toggle popup" buttons reach the OVERLAY RECONCILE (01KYPBMPZ,
/// rendering-projections.md §3a): an OS-owned TrackPopupMenuEx cascade and a WS_EX_NOACTIVATE shell,
/// neither of which has a WS_CHILD form and neither of which the cross-build can execute.</summary>
internal static class Program
{
    private const ushort AdminCap = 1; // mirrors app_tree.zig's ADMIN cap gating Delete

    [STAThread] // Win32 UI wants an STA host thread (a .NET Main is an MTA by default; see README.md)
    private static int Main(string[] args)
    {
        var mode = ParseMode(args);
        var exitAfterTicks = ParseExitAfterTicks(args);
        var printRows = args.Contains("--print-rows");
        var admin = args.Contains("--admin");

        using var tree = new PrismTree();
        var status = new StringSignal(tree, "status: idle");

        var title = new TextBlock(tree, "the enix annex · prism — one tree, many projections (C#)");
        title.Role = Role.Label;

        var statusValue = new TextBlock(tree, "");
        statusValue.BindText(status);
        statusValue.Role = Role.Label;

        // Every action-bearing control gets an automation id: without one the semantic wire withholds
        // its verbs entirely (PRISM_SEM_FLAG_BAD_ID) — a gap app_tree.zig itself has (it predates the
        // id requirement) and this sample deliberately does not reproduce.
        var save = new Button(tree, "Save") { Id = "save" };
        save.Clicked += _ => status.Value = "status: saved (verb invoke)";

        var delete = new Button(tree, "Delete") { Id = "delete" };
        delete.AddAction(Verb.Invoke, AdminCap, _ => status.Value = "status: deleted (admin)");
        // The cap gate, made OBSERVABLE. Delete's action requires ADMIN; a control presents its own
        // `InvokeCaps` when the user activates it, and the default is empty — so WITHOUT `--admin` this
        // button is inert by design (invokeAction returns Denied and the handler never runs), which
        // reads as "the button is broken" to anyone who doesn't know the gate is there. `--admin` grants
        // the cap so the same click fires. One flag, both sides of the gate, nothing else changed.
        if (admin) delete.InvokeCaps = new ushort[] { AdminCap };

        var wrap = new Checkbox(tree, "wrap text", false) { Id = "wrap" };
        wrap.Changed += (_, value) => status.Value = value ? "status: wrap on" : "status: wrap off";

        // ── the OVERLAY half (01KYPBMPZ) ────────────────────────────────────────────────────────────
        // Everything above this line is a WS_CHILD widget the static tree walk realizes at present-time.
        // What follows goes through a different machine entirely: the overlay RECONCILE, which diffs
        // `tree.overlay`'s membership against the surfaces this window holds and opens an OS-owned
        // primitive (a real HMENU via TrackPopupMenuEx; a WS_EX_NOACTIVATE shell) for each new entry —
        // `rendering-projections.md` §3a. It has no WS_CHILD form and the cross-build cannot reach it.
        //
        // The menu is shaped to exercise the cases that only a real USER32 run can settle: a cap-gated
        // row (MF_GRAYED, and unchoosable — not merely painted gray), a separator, and a BRANCH whose
        // children are walked eagerly into a cascade at construction. Every row carries an automation id
        // because an actable row without one has its verb withheld on the wire (FLAG_BAD_ID, 01M296ERP).
        var menu = new ContextMenu(tree, new[]
        {
            new MenuItem("Rename", Id: "cm-rename"),
            new MenuItem("Delete permanently", Cap: AdminCap, Id: "cm-delete"),
            MenuItem.Separator(),
            new MenuItem("Export", Id: "cm-export", Children: new[]
            {
                new MenuItem("as CSV", Id: "cm-export-csv"),
                new MenuItem("as JSON", Id: "cm-export-json"),
            }),
        });
        // Fires ONCE per chosen row, through the model's own activate — the id-map fallback firing too
        // would show up here as a doubled status write, which is the point of watching it.
        menu.Invoked += (_, index) => status.Value = $"status: menu row {index} invoked";
        if (admin) menu.InvokeCaps = new ushort[] { AdminCap };

        // PLACEMENT SPEAKS THE RUNNING PROJECTION'S UNIT, and the unit is not the same in both modes
        // (c-abi.md §9c): under `.terminal` an overlay rect and a menu anchor are CELLS; under `.native`
        // they are CLIENT PIXELS, because the window publishes its client area as `OverlayLayer.bounds`
        // on every sync. The call is identical, so a program that hardcodes one unit is silently wrong in
        // the other mode — a cell-sized rect under a native run produced a real, visible, 44x3-PIXEL
        // popup shell here. Picking the numbers off `mode` is the whole lesson.
        var native = mode == RunMode.Native;
        ushort menuX = native ? (ushort)64 : (ushort)8;
        ushort menuY = native ? (ushort)48 : (ushort)4;
        (ushort X, ushort Y, ushort W, ushort H) popupRect = native
            ? ((ushort)80, (ushort)96, (ushort)320, (ushort)56)
            : ((ushort)10, (ushort)6, (ushort)44, (ushort)3);

        var menuBtn = new Button(tree, "Context menu") { Id = "menu" };
        menuBtn.Clicked += _ =>
        {
            // PRISM_ERR_STATE here would mean no projection has published its client area as
            // `OverlayLayer.bounds` yet — guess-list item 9. Surfacing it in the status line rather than
            // throwing keeps the window alive so the failure is readable on screen.
            try { menu.Open(menuX, menuY); status.Value = "status: menu opened"; }
            catch (PrismException e) { status.Value = $"status: menu open failed ({e.Status})"; }
        };

        // A non-activating popup shell: it must NOT take the caret (item 6), and because it never fires
        // WM_ACTIVATE(WA_INACTIVE), an outside click on the main client area is what dismisses it (item 7).
        var popupText = new TextBlock(tree, "a floating popup — click outside to dismiss");
        var popup = new Popup(tree, new Border(tree, popupText));
        var popupBtn = new Button(tree, "Toggle popup") { Id = "popup" };
        popupBtn.Clicked += _ =>
        {
            if (!tree.OverlayIsEmpty()) { tree.PopOverlay(); status.Value = "status: popup closed"; return; }
            try { tree.PushOverlay(popup, popupRect.X, popupRect.Y, popupRect.W, popupRect.H); status.Value = "status: popup pushed"; }
            catch (PrismException e) { status.Value = $"status: popup push failed ({e.Status})"; }
        };

        // ── the row menu (01M8XMBKFP) ───────────────────────────────────────────────────────────────
        // A right-click or the Menu key / Shift+F10 on a table row arrives as TableView.Context with the DATA row
        // and a point ContextMenu.Open takes as it is, in either mode's unit. The table has already selected the
        // row. "Copy ID" writes the row's ID to the OS clipboard (c-abi.md §9g): a menu is a shortcut, so Enter on
        // the row still does whatever it did.
        var ids = new[] { "01M8XMBKFP", "01M8XMBKG6", "01M8XMBKEP" };
        var table = new TableView(tree,
            new[] { new Column("ID", 12), new Column("Name", 10) },
            new[] { new[] { ids[0], "alpha" }, new[] { ids[1], "beta" }, new[] { ids[2], "gamma" } });
        table.Id = "table";
        var rowMenu = new ContextMenu(tree, new[] { new MenuItem("Copy ID", Id: "cm-copy-id") });
        int? menuRow = null;
        rowMenu.Invoked += (_, index) =>
        {
            if (index != 0 || menuRow is not int r) return;
            status.Value = tree.SetClipboardText(ids[r]) switch
            {
                ClipboardResult.Ok => $"status: copied {ids[r]}",
                ClipboardResult.Sent => $"status: sent {ids[r]} to the clipboard",
                ClipboardResult.Unsupported => "status: no clipboard here",
                _ => "status: clipboard write failed",
            };
        };
        table.Context += (_, row, x, y) =>
        {
            if (row is null) return; // the header or the blank area: no row menu
            menuRow = row;
            try { rowMenu.Open(x, y); }
            catch (PrismException e) { status.Value = $"status: row menu failed ({e.Status})"; }
        };

        var stack = new StackPanel(tree, Orientation.Vertical, title, statusValue, save, delete, wrap, menuBtn, popupBtn, table);
        var border = new Border(tree, stack);

        tree.Root = border;
        tree.SetFocus(save, delete, wrap, menuBtn, popupBtn, table);

        if (printRows)
        {
            tree.Layout(60, 12);
            System.Console.WriteLine(tree.Text());
        }

        if (mode == RunMode.Terminal)
        {
            System.Console.WriteLine("Running in terminal mode. Tab to move focus, Enter/Space to activate, Esc to quit.");
        }

        int ticks = 0;
        tree.Run(new RunOptions
        {
            Mode = mode,
            Width = 60,
            // 8 controls + the Border's own chrome. At the old 10 this tree overflowed and layout handed
            // the LAST two controls a 0x0 rect — they realize as real HWNDs, WS_VISIBLE, and paint
            // nothing, so an overflowing tree looks like a backend that dropped them rather than like a
            // window that is too small. Sized with headroom deliberately.
            Height = 22,
            Title = "prism csharp sample",
            OnTick = exitAfterTicks is int n
                ? () =>
                {
                    ticks++;
                    if (ticks >= n) tree.RequestQuit();
                }
                : null,
        });

        return 0;
    }

    private static RunMode ParseMode(string[] args)
    {
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--mode" && i + 1 < args.Length)
            {
                return args[i + 1].ToLowerInvariant() switch
                {
                    "terminal" => RunMode.Terminal,
                    "native" => RunMode.Native,
                    "window" => RunMode.Window,
                    var other => throw new ArgumentException($"unknown --mode '{other}' (expected terminal|native|window)"),
                };
            }
        }

        return OperatingSystem.IsWindows() ? RunMode.Native : RunMode.Terminal;
    }

    private static int? ParseExitAfterTicks(string[] args)
    {
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--exit-after-ticks" && i + 1 < args.Length)
            {
                return int.Parse(args[i + 1]);
            }
        }

        return null;
    }
}
