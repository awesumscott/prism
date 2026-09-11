//! `SemanticText` — a projection sink that renders the semantic tree as an indented text outline (the
//! verifiable demo/test output). An action shows only if the viewer holds its cap. Other sinks (an
//! automation/AT bridge, a structured-wire encoder) implement the same open/tomb/close shape.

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
        // face at all). Formatted for the human-facing outline, not machine-parsed here.
        switch (typed) {
            .none => {},
            .date => |d| {
                var b: [16]u8 = undefined;
                const s = std.fmt.bufPrint(&b, " @{d:0>4}-{d:0>2}-{d:0>2}", .{ d.year, d.month, d.day }) catch " @<date>";
                self.buf.put(s);
            },
            .index => |ix| {
                var b: [32]u8 = undefined;
                const s = if (ix.label.len > 0)
                    std.fmt.bufPrint(&b, " @{d}/{d} \"{s}\"", .{ ix.index + 1, ix.count, ix.label }) catch " @<index>"
                else
                    std.fmt.bufPrint(&b, " @{d}/{d}", .{ ix.index + 1, ix.count }) catch " @<index>";
                self.buf.put(s);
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
    pub fn slice(self: *const SemanticText) []const u8 {
        return self.buf.slice();
    }
};
