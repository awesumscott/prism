using Prism.Native;

namespace Prism.Controls;

/// <summary>A `Grid` track's size — mirrors `prism.Track`'s `union(enum){ fixed: u16, auto,
/// star: u16 }`. A tagged union, not a plain field-list struct, so it converts to the wire's
/// `PrismGridTrack{kind,v}` pair by hand (c-abi.md §12's `ArgKind.items_track`) rather than through
/// the generic per-field `items_struct` copy every other descriptor here uses.</summary>
public abstract record Track
{
    public sealed record FixedTrack(ushort Value) : Track;
    public sealed record AutoTrack : Track;
    public sealed record StarTrack(ushort Value) : Track;

    public static Track Fixed(ushort value) => new FixedTrack(value);
    public static readonly Track Auto = new AutoTrack();
    public static Track Star(ushort weight) => new StarTrack(weight);

    internal PrismGridTrack ToNative() => this switch
    {
        FixedTrack f => new PrismGridTrack { kind = 0, v = f.Value },
        AutoTrack => new PrismGridTrack { kind = 1, v = 0 },
        StarTrack s => new PrismGridTrack { kind = 2, v = s.Value },
        _ => throw new ArgumentOutOfRangeException(nameof(Track), this, "unreachable Track variant"),
    };
}

public readonly record struct GridPos(ushort Row, ushort Col);

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's grid entry.
public sealed class Grid : Control
{
    public unsafe Grid(PrismTree tree, Track[] cols, Track[] rows, Control[] children, GridPos[] placement) : base(tree, Create(tree, cols, rows, children, placement))
    {
    }

    private static unsafe nint Create(PrismTree tree, Track[] cols, Track[] rows, Control[] children, GridPos[] placement)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(cols);
        var colsDescs = new PrismGridTrack[cols.Length];
        for (int i = 0; i < cols.Length; i++)
        {
            colsDescs[i] = cols[i].ToNative();
        }
        ArgumentNullException.ThrowIfNull(rows);
        var rowsDescs = new PrismGridTrack[rows.Length];
        for (int i = 0; i < rows.Length; i++)
        {
            rowsDescs[i] = rows[i].ToNative();
        }
        ArgumentNullException.ThrowIfNull(children);
        var childrenHandles = new nint[children.Length];
        for (int i = 0; i < children.Length; i++)
        {
            childrenHandles[i] = children[i].Handle;
        }
        ArgumentNullException.ThrowIfNull(placement);
        var placementDescs = new PrismGridPos[placement.Length];
        for (int i = 0; i < placement.Length; i++)
        {
            placementDescs[i] = new PrismGridPos
            {
                row = placement[i].Row,
                col = placement[i].Col,
            };
        }
        if (placement.Length != children.Length) throw new ArgumentException("placement and children must have the same length", nameof(placement));
        fixed (PrismGridTrack* colsDescsPtr = colsDescs)
        fixed (PrismGridTrack* rowsDescsPtr = rowsDescs)
        fixed (nint* childrenPtr = childrenHandles)
        fixed (PrismGridPos* placementDescsPtr = placementDescs)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_grid_new(tree.Handle, colsDescsPtr, (nuint)cols.Length, rowsDescsPtr, (nuint)rows.Length, childrenPtr, (nuint)childrenHandles.Length, placementDescsPtr, (nuint)placement.Length), nameof(NativeMethods.prism_grid_new));
        }
    }

}
