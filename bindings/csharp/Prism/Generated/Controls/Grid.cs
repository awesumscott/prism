using Prism.Native;

namespace Prism.Controls;

/// <summary>A `Grid` track's size — mirrors `prism.Track`'s `union(enum){ fixed: u16, auto, star: u16 }`.
/// A tagged union, not a plain field-list struct, so it converts to the wire's `PrismGridTrack{kind,v}`
/// pair by hand (c-abi.md §12's `ArgKind.items_track`) rather than through the generic per-field
/// `items_struct` copy every other descriptor here uses.</summary>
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

/// <summary>A `Grid` child's cell placement — {row, col}. Mirrors `prism.GridPos` field-for-field (no
/// real conversion; `Row`/`Col` already match the wire's `uint16_t` width).</summary>
public readonly record struct GridPos(ushort Row, ushort Col);

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's grid entry (01M1ST0DX — the highest-value class-C
// item: the C# sample can rebuild examples/app_tree.zig's grid exactly through this wrapper). No
// setters/binds/callbacks: Grid's own fields (col_px/row_px/spacing/theme) are all resolved internally
// by measure, never caller-settable.
public sealed class Grid : Control
{
    public unsafe Grid(PrismTree tree, Track[] cols, Track[] rows, Control[] children, GridPos[] placement)
        : base(tree, Create(tree, cols, rows, children, placement))
    {
    }

    private static unsafe nint Create(PrismTree tree, Track[] cols, Track[] rows, Control[] children, GridPos[] placement)
    {
        var colDescs = new PrismGridTrack[cols.Length];
        for (int i = 0; i < cols.Length; i++)
        {
            colDescs[i] = cols[i].ToNative();
        }
        var rowDescs = new PrismGridTrack[rows.Length];
        for (int i = 0; i < rows.Length; i++)
        {
            rowDescs[i] = rows[i].ToNative();
        }
        var childHandles = new nint[children.Length];
        for (int i = 0; i < children.Length; i++)
        {
            childHandles[i] = children[i].Handle;
        }
        var posDescs = new PrismGridPos[placement.Length];
        for (int i = 0; i < placement.Length; i++)
        {
            posDescs[i] = new PrismGridPos { row = placement[i].Row, col = placement[i].Col };
        }

        fixed (PrismGridTrack* colsPtr = colDescs)
        fixed (PrismGridTrack* rowsPtr = rowDescs)
        fixed (nint* childrenPtr = childHandles)
        fixed (PrismGridPos* placementPtr = posDescs)
        {
            return PrismTree.CheckHandle(
                tree,
                NativeMethods.prism_grid_new(
                    tree.Handle,
                    colsPtr, (nuint)colDescs.Length,
                    rowsPtr, (nuint)rowDescs.Length,
                    childrenPtr, (nuint)childHandles.Length,
                    placementPtr, (nuint)posDescs.Length),
                nameof(NativeMethods.prism_grid_new));
        }
    }
}
