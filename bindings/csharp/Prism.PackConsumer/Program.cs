using System.Runtime.InteropServices;
using Prism;
using Prism.Controls;
// prism has a `Console` CONTROL, so the unqualified name is ambiguous under `using Prism.Controls`.
using Console = System.Console;

namespace Prism.PackConsumer;

/// <summary>Verifies the produced NuGet package by CONSUMING it: restore Enix.Prism from a local feed,
/// build with no RuntimeIdentifier, then actually call into the native library through the managed
/// object model. Exit 0 is the evidence; every failure mode below is a non-zero exit with a reason.
///
/// Three things are asserted, and each of them can fail independently:
///   1. the native RESOLVED at all — `new PrismTree()` runs NativeMethods' static ctor, which loads the
///      library and throws PrismAbiException if its major disagrees with the binding's;
///   2. it resolved FROM THE PACKAGE'S LAYOUT — the loaded path (read out of /proc/self/maps) must sit
///      under runtimes/&lt;rid&gt;/native. A hand-copied .so beside the assembly, or a stray system-wide
///      one picked up by default probing, would satisfy (1) and fail here — which is the whole point,
///      since what is under test is the LAYOUT, not the binding;
///   3. the library WORKS across the boundary — lay out a TextBlock and read the rendered row back.
///
/// PRISM_C_LIB must NOT be set: it would short-circuit the resolver's path probing and make (2)
/// vacuous. pack-test.sh unsets it; this refuses to run if it is set anyway.</summary>
internal static class Program
{
    private static int Main()
    {
        if (!string.IsNullOrEmpty(Environment.GetEnvironmentVariable("PRISM_C_LIB")))
        {
            Console.Error.WriteLine("FAIL: PRISM_C_LIB is set — it would bypass the package layout this test exists to verify.");
            return 2;
        }

        using var tree = new PrismTree(); // (1)
        var label = new TextBlock(tree, "packaged");
        tree.Root = label;
        tree.Layout(12, 1);
        tree.Frame();
        var row = tree.RowText(0); // (3)

        var loaded = LoadedNativePath();
        Console.WriteLine($"native: {loaded ?? "<unknown>"}");
        Console.WriteLine($"row0: '{row}'");

        if (!row.StartsWith("packaged", StringComparison.Ordinal))
        {
            Console.Error.WriteLine($"FAIL: rendered row0 was '{row}', expected it to start with 'packaged'.");
            return 3;
        }

        if (OperatingSystem.IsLinux())
        {
            if (loaded is null)
            {
                Console.Error.WriteLine("FAIL: the process has no libprism_c.so mapped — /proc/self/maps did not name it.");
                return 4;
            }
            var wanted = Path.Combine("runtimes", RuntimeInformation.RuntimeIdentifier, "native");
            var portable = Path.Combine("runtimes", "linux-x64", "native");
            if (!loaded.Contains(wanted, StringComparison.Ordinal) && !loaded.Contains(portable, StringComparison.Ordinal))
            {
                Console.Error.WriteLine($"FAIL: the native resolved from '{loaded}', which is not the package's runtimes/<rid>/native layout.");
                return 5;
            }
        }

        Console.WriteLine("PASS: the package's native resolved from runtimes/<rid>/native and the ABI works.");
        return 0;
    }

    /// <summary>The path of the mapped libprism_c.so, from /proc/self/maps (Linux only; null elsewhere
    /// or if it is not mapped).</summary>
    private static string? LoadedNativePath()
    {
        if (!OperatingSystem.IsLinux()) return null;
        foreach (var line in File.ReadLines("/proc/self/maps"))
        {
            var at = line.IndexOf('/');
            if (at < 0) continue;
            var path = line[at..].Trim();
            if (path.EndsWith("libprism_c.so", StringComparison.Ordinal)) return path;
        }
        return null;
    }
}
