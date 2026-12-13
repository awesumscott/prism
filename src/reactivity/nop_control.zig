//! `nop_vtable` — a `Control.VTable` whose four functions do nothing beyond returning a default.
//! `Computed` and `TwoWay` each embed a synthetic `Control` purely as an `on_invalidate` hook target
//! (it is never measured/arranged/rendered/walked for real), so both need a vtable but neither needs
//! it to DO anything. Extracted 2026-08-03 (reuse sweep) — the two copies were byte-identical.

const core = @import("../core/core.zig");

pub const nop_vtable = core.semantic_stub_vtable;
