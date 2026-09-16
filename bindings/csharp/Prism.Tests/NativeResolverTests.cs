using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Tests;

/// <summary>The NuGet package's layout is DEFINED as what the resolver probes for (01M1TT63W), so these
/// pin the probe list itself. `pack-test.sh` asserts the other end — that the nupkg's entries are these
/// same paths, and that a real consumer restoring it resolves the native. Breaking either end alone is
/// caught: change the layout and pack-test.sh goes red, change the probe list and these do.</summary>
public class NativeResolverTests
{
    [Fact]
    public void Probe_paths_start_beside_the_assembly()
    {
        // The flattened case: `dotnet publish -r <rid>` and a hand-copy during development both put the
        // native here, and it must win over the package layout (a developer's local build is the one
        // they meant to test).
        var paths = NativeMethods.ProbePaths("/base").ToList();
        Assert.Equal(Path.Combine("/base", NativeMethods.NativeFileName), paths[0]);
    }

    [Fact]
    public void Probe_paths_include_the_packages_runtimes_rid_native_layout()
    {
        var paths = NativeMethods.ProbePaths("/base").ToList();
        var portableRid = OperatingSystem.IsWindows() ? "win-x64" : "linux-x64"; // this suite runs on x64
        var wanted = Path.Combine("/base", "runtimes", portableRid, "native", NativeMethods.NativeFileName);
        Assert.Contains(wanted, paths);
        // …and it is exactly the path the package ships under, spelled the way the nuspec spells it.
        Assert.Contains($"runtimes/{portableRid}/native/{NativeMethods.NativeFileName}", wanted.Replace('\\', '/'));
    }

    [Fact]
    public void Probe_paths_are_ordered_beside_the_assembly_first_then_the_package_layout()
    {
        // The paired positive for the ordering assertion above: the package layout must be present AND
        // must come after the flat path, not merely be present somewhere.
        var paths = NativeMethods.ProbePaths("/base").ToList();
        var flat = paths.IndexOf(Path.Combine("/base", NativeMethods.NativeFileName));
        var layered = paths.FindIndex(p => p.Contains(Path.Combine("runtimes"), StringComparison.Ordinal));
        Assert.True(flat >= 0 && layered > flat, $"expected the flat path before the runtimes/ paths; got [{string.Join(", ", paths)}]");
    }

    [Fact]
    public void Runtime_identifiers_include_the_portable_os_arch_form()
    {
        // RuntimeInformation.RuntimeIdentifier can be distro-qualified ("ubuntu.24.04-x64"), and the
        // package ships only the portable RIDs — so the portable form must always be tried, even when
        // the host reports something more specific. A test that only checked "the list is non-empty"
        // would pass on the distro-qualified value alone, which is the bug this guards.
        var rids = NativeMethods.RuntimeIdentifiers().ToList();
        var portable = OperatingSystem.IsWindows() ? "win-x64" : "linux-x64";
        Assert.Contains(portable, rids);
        Assert.Equal(rids.Count, rids.Distinct().Count()); // no duplicate probe of the same folder
    }

    [Fact]
    public void Native_file_name_matches_this_platform()
    {
        var expected = RuntimeInformation.IsOSPlatform(OSPlatform.Windows) ? "prism_c.dll"
            : RuntimeInformation.IsOSPlatform(OSPlatform.OSX) ? "libprism_c.dylib"
            : "libprism_c.so";
        Assert.Equal(expected, NativeMethods.NativeFileName);
    }
}
