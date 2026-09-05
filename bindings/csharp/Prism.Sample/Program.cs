using Prism;
using Prism.Controls;
using Prism.Signals;

namespace Prism.Sample;

/// <summary>The `annex/prism/examples/app_tree.zig` tree, restricted to the five controls this C#
/// binding covers (TextBlock, Button, Checkbox, StackPanel, Border — no Grid/Field, which are out of
/// scope for slice 1): a title, a status TextBlock bound to a StringSignal, a Save button that sets the
/// status, a cap-gated Delete button, and a Checkbox. `--mode terminal|native` picks the run mode
/// (default terminal on Linux/macOS, native on Windows).</summary>
internal static class Program
{
    private const ushort AdminCap = 1; // mirrors app_tree.zig's ADMIN cap gating Delete

    private static int Main(string[] args)
    {
        var mode = ParseMode(args);

        using var tree = new PrismTree();
        var status = new StringSignal(tree, "status: idle");

        var title = new TextBlock(tree, "the enix annex · prism — one tree, many projections (C#)");
        title.Role = Role.Label;

        var statusValue = new TextBlock(tree, "");
        statusValue.Bind(status);
        statusValue.Role = Role.Label;

        // Every action-bearing control gets an automation id: without one the semantic wire withholds
        // its verbs entirely (PRISM_SEM_FLAG_BAD_ID) — a gap app_tree.zig itself has (it predates the
        // id requirement) and this sample deliberately does not reproduce.
        var save = new Button(tree, "Save") { Id = "save" };
        save.Clicked += _ => status.Value = "status: saved (verb invoke)";

        var delete = new Button(tree, "Delete") { Id = "delete" };
        delete.AddAction(Verb.Invoke, AdminCap, _ => status.Value = "status: deleted (admin)");

        var wrap = new Checkbox(tree, "wrap text", false) { Id = "wrap" };
        wrap.Changed += (_, value) => status.Value = value ? "status: wrap on" : "status: wrap off";

        var stack = new StackPanel(tree, Orientation.Vertical, title, statusValue, save, delete, wrap);
        var border = new Border(tree, stack);

        tree.Root = border;
        tree.SetFocus(save, delete, wrap);

        if (mode == RunMode.Terminal)
        {
            Console.WriteLine("Running in terminal mode. Tab to move focus, Enter/Space to activate, Esc to quit.");
        }

        tree.Run(new RunOptions
        {
            Mode = mode,
            Width = 60,
            Height = 10,
            Title = "prism csharp sample",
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
                    var other => throw new ArgumentException($"unknown --mode '{other}' (expected terminal|native)"),
                };
            }
        }

        return OperatingSystem.IsWindows() ? RunMode.Native : RunMode.Terminal;
    }
}
