//! `KeyEdges` — the pairing table behind key edges ("rendering-projections.md" "Pixel hosts" item 4).
//!
//! Per `Key` it records the recipient that consumed the `down`. That recipient gets every `repeat` and
//! exactly one `up`: the real one, or a synthetic one when the table releases it (`releaseAll`, or the
//! same key going down again unreleased). Focus moving mid-hold never redirects an `up`; an `up` with no
//! record is dropped. Tab is offered to the focused control only when it `wants_tab`, Shift+Tab never. A held-key consumer therefore keeps a correct set from edges alone.

const std = @import("std");
const core = @import("../core/core.zig");
const key_mod = @import("key.zig");
const overlay_mod = @import("../render/overlay.zig");
const FocusRing = @import("focus.zig").FocusRing;

const Control = core.Control;
pub const Key = key_mod.Key;
pub const KeyEdge = key_mod.KeyEdge;

/// A host's own edge hook, offered every `down` before the focused control. True = consumed.
pub const HostEdgeHook = struct {
    f: *const fn (ctx: ?*anyopaque, edge: KeyEdge) bool,
    ctx: ?*anyopaque = null,
};

pub const Recipient = union(enum) {
    host: HostEdgeHook,
    control: *Control,

    fn deliver(self: Recipient, edge: KeyEdge) bool {
        return switch (self) {
            .host => |h| h.f(h.ctx, edge),
            .control => |c| if (c.on_key_edge) |f| f(c, edge) else false,
        };
    }
};

pub const KeyEdges = struct {
    held: [256]?Recipient = @splat(null),

    fn slot(self: *KeyEdges, key: Key) *?Recipient {
        return &self.held[@backingInt(key)];
    }

    /// Route one edge. Returns true when the edge was consumed (a `down`/`repeat` a recipient took, an
    /// `up` delivered to its recorded recipient), so the host sends no translated key for it.
    pub fn route(self: *KeyEdges, overlay: ?*overlay_mod.OverlayLayer, host_hook: ?HostEdgeHook, ring: ?*FocusRing, edge: KeyEdge) bool {
        const s = self.slot(edge.key);
        switch (edge.action) {
            .down => {
                // A down for a key still recorded: its recipient is owed an up first.
                if (s.*) |prev| {
                    s.* = null;
                    _ = prev.deliver(.{ .key = edge.key, .action = .up, .mods = edge.mods, .synthetic = true });
                }
                if (overlay) |layer| if (layer.keyOwner() != null) return false;
                if (host_hook) |hk| {
                    const r = Recipient{ .host = hk };
                    if (r.deliver(edge)) {
                        s.* = r;
                        return true;
                    }
                }
                if (ring) |rg| if (rg.focused()) |f| {
                    // Tab is focus movement: a control is offered it only when it asked for it (`wants_tab`),
                    // and never Shift+Tab, which is always the ring's: the gate `FocusRing.handleKey` applies
                    // to the translated Tab. Without it an edge consumer that takes every key would trap focus
                    // (WCAG 2.1.2).
                    if (edge.key == .tab and (!f.wants_tab or edge.mods.shift)) return false;
                    const r = Recipient{ .control = f };
                    if (r.deliver(edge)) {
                        s.* = r;
                        return true;
                    }
                };
                return false;
            },
            .repeat => {
                const r = s.* orelse return false;
                return r.deliver(edge);
            },
            .up => {
                const r = s.* orelse return false;
                s.* = null;
                _ = r.deliver(edge);
                return true;
            },
        }
    }

    /// Route one keystroke of a host that has no key-up (a terminal): a `down`, and when a recipient takes
    /// it an immediate `up` marked `synthetic` (the table made it, the keyboard did not), so the recipient's
    /// pairing contract holds and nothing stays recorded. Returns true when a recipient consumed the down;
    /// false leaves the keystroke for the caller's translated-key fallback.
    pub fn tap(self: *KeyEdges, overlay: ?*overlay_mod.OverlayLayer, host_hook: ?HostEdgeHook, ring: ?*FocusRing, key: Key, mods: key_mod.Mods) bool {
        if (!self.route(overlay, host_hook, ring, .{ .key = key, .action = .down, .mods = mods })) return false;
        _ = self.route(overlay, host_hook, ring, .{ .key = key, .action = .up, .mods = mods, .synthetic = true });
        return true;
    }

    /// A synthetic `up` to every recorded recipient, then an empty table: the host lost focus or the
    /// tree/ring the recipients live in is being replaced.
    pub fn releaseAll(self: *KeyEdges) void {
        for (&self.held, 0..) |*s, i| {
            const r = s.* orelse continue;
            s.* = null;
            _ = r.deliver(.{ .key = @fromBackingInt(@intCast(i)), .action = .up, .synthetic = true });
        }
    }

    pub fn heldCount(self: *const KeyEdges) usize {
        var n: usize = 0;
        for (self.held) |s| {
            if (s != null) n += 1;
        }
        return n;
    }
};
