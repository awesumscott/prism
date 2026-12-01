//! `SemanticText` — a projection sink that renders the semantic tree as an indented text outline (the
//! verifiable demo/test output). An action shows only if the viewer holds its cap. Other sinks (an
//! automation/AT bridge, a structured-wire encoder) implement the same open/tomb/close/layer shape.

const std = @import("std");
const core = @import("../core/core.zig");
const Role = core.Role;
const State = core.State;
const Action = core.Action;
const CapSet = core.CapSet;
const FixedBuf = core.FixedBuf;
const SemanticValue = core.SemanticValue;

pub const SemanticText = struct {
    buf: FixedBuf(8192) = .{},
    depth: usize = 0,

    fn indent(self: *SemanticText) void {
        var i: usize = 0;
        while (i < self.depth) : (i += 1) self.buf.put("  ");
    }
    // The automation `id` is deliberately not rendered — this is the human-facing outline; the id is
    // the machine address (the wire sink carries it).
    pub fn open(self: *SemanticText, role: Role, name: []const u8, _: []const u8, state: State, actions: []const Action, caps: CapSet, value: []const u8, typed: SemanticValue) void {
        self.indent();
        self.buf.put(@tagName(role));
        if (name.len > 0) {
            self.buf.put(" \"");
            self.buf.put(name);
            self.buf.put("\"");
        }
        // The live value (a TextInput's typed buffer, …) — shown only when it differs from the static
        // name (most controls have no widget face, or their value IS their name; printing a redundant
        // duplicate would just be noise in the debug outline).
        if (value.len > 0 and !std.mem.eql(u8, value, name)) {
            self.buf.put(" = \"");
            self.buf.put(value);
            self.buf.put("\"");
        }
        // The control's own DECLARED typed value (SemanticValue) — a Calendar/Stepper's current
        // selection, independent of the `.edit`-widget `value` above (Calendar/Stepper have no widget
        // face at all). Formatted for the human-facing outline, not machine-parsed here. Written piece
        // by piece straight into the outline (numbers through the infallible `decimalPadded`, the label
        // as-is), never through an intermediate fixed buffer whose format error could be swallowed —
        // the shape that once narrated every date as a placeholder (01M28T85G BUG 2 / RISK 15).
        switch (typed) {
            .none => {},
            .date => |d| {
                var n: [core.DEC_MAX]u8 = undefined;
                self.buf.put(" @");
                self.buf.put(core.decimalPadded(&n, d.year, 4));
                self.buf.put("-");
                self.buf.put(core.decimalPadded(&n, d.month, 2));
                self.buf.put("-");
                self.buf.put(core.decimalPadded(&n, d.day, 2));
            },
            .index => |ix| {
                var n: [core.DEC_MAX]u8 = undefined;
                self.buf.put(" @");
                self.buf.put(core.decimalPadded(&n, @as(u64, ix.index) + 1, 0)); // 1-based; u64 so maxInt(u32) can't overflow
                self.buf.put("/");
                self.buf.put(core.decimalPadded(&n, ix.count, 0));
                if (ix.label.len > 0) {
                    self.buf.put(" \"");
                    self.buf.put(ix.label);
                    self.buf.put("\"");
                }
            },
            .text => |t| {
                if (t.len > 0) {
                    self.buf.put(" @\"");
                    self.buf.put(t);
                    self.buf.put("\"");
                }
            },
        }
        if (state.focused) self.buf.put(" *focused");
        if (state.checked) self.buf.put(" *checked");
        for (actions) |a| if (caps.has(a.cap)) {
            self.buf.put(" {");
            self.buf.put(@tagName(a.verb));
            self.buf.put("}");
        };
        self.buf.put("\n");
        self.depth += 1;
    }
    pub fn tomb(self: *SemanticText, role: Role) void {
        self.indent();
        self.buf.put("<sealed: ");
        self.buf.put(@tagName(role));
        self.buf.put(">\n");
    }
    pub fn close(self: *SemanticText, role: Role) void {
        _ = role;
        self.depth -= 1;
    }
    /// A floating entry follows (Enix's semantic-ui.md "What floats above the tree"): a top-level `overlay`
    /// heading (`*keys` on the one the keyboard is routed to), the entry's subtree indented under it.
    pub fn layer(self: *SemanticText, keys: bool) void {
        self.depth = 0; // a layer begins at the top level, after the base tree / the previous entry
        self.buf.put("overlay");
        if (keys) self.buf.put(" *keys");
        self.buf.put("\n");
        self.depth = 1;
    }
    pub fn slice(self: *const SemanticText) []const u8 {
        return self.buf.slice();
    }
};
