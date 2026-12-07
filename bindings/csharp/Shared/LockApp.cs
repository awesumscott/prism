using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Prism.Shared;

/// <summary>Linked (not referenced) into the two Windows-only check projects, Prism.UiaCheck and
/// Prism.Sample.Embed. A locked workstation shows LockApp in the foreground: the checks cannot run then
/// (Edge's page is hidden and builds no accessibility tree; the embed host's window is not painted).</summary>
internal static class LockApp
{
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);

    public static bool Locked()
    {
        var fg = GetForegroundWindow();
        if (fg == IntPtr.Zero) return false;
        GetWindowThreadProcessId(fg, out var pid);
        try { return Process.GetProcessById((int)pid).ProcessName.Equals("LockApp", StringComparison.OrdinalIgnoreCase); }
        catch (ArgumentException) { return false; }
    }
}
