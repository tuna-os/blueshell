//! Program status (OSC 7501): the fork-owned, GTK-free half. `Update` is a
//! fixed-size copy of one report that can cross from the IO thread to the
//! app thread; `Store` holds a surface's records and reduces them to the one
//! thing a tab can show.
//!
//! Spec: https://www.superlogical.com/rex/docs/build/program-status

const std = @import("std");
const Allocator = std.mem.Allocator;
const Report = @import("../terminal/osc.zig").Command.ProgramStatus.Report;
const parser = @import("../terminal/osc/parsers/program_status.zig");

/// Ordered by urgency: the larger value wins when records or panes are
/// combined.
pub const State = enum { idle, working, done, failed, blocked };

pub const Kind = enum { permission, question, auth };

/// The spec requires at least 64 records per terminal.
pub const max_records = 64;

/// Longest message kept, in bytes. Longer messages are truncated, which the
/// spec allows. Keeps the surface message small.
pub const max_msg_bytes = 160;

/// What the IO thread tells the app thread.
pub const Event = union(enum) {
    report: Update,
    /// A new shell prompt began (OSC 133 A).
    prompt,
};

pub const Update = struct {
    /// Null removes the record and everything beneath it.
    state: ?State,
    kind: ?Kind = null,
    /// 0 to 100, or null when indeterminate.
    progress: ?u8 = null,
    id_buf: [parser.max_id_bytes]u8 = undefined,
    id_len: u8 = 0,
    app_buf: [parser.max_app_bytes]u8 = undefined,
    app_len: u8 = 0,
    msg_buf: [max_msg_bytes]u8 = undefined,
    msg_len: u8 = 0,

    /// Copy a report out of the parser's buffer.
    pub fn init(report: Report) Update {
        var self: Update = .{ .state = switch (report.state) {
            .idle => .idle,
            .working => .working,
            .done => .done,
            .blocked => .blocked,
            .@"error" => .failed,
            .clear => null,
        } };
        if (report.readOption(.kind)) |kind| self.kind = switch (kind) {
            .permission => .permission,
            .question => .question,
            .auth => .auth,
        };
        self.progress = report.readOption(.progress);
        if (report.readOption(.id)) |v| self.id_len = copy(&self.id_buf, v);
        if (report.readOption(.app)) |v| self.app_len = copy(&self.app_buf, v);

        var decoded: [parser.max_msg_bytes]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&decoded);
        report.writeText(.msg, &writer) catch {};
        self.msg_len = sanitize(&self.msg_buf, writer.buffered());
        return self;
    }

    pub fn id(self: *const Update) []const u8 {
        return self.id_buf[0..self.id_len];
    }

    pub fn app(self: *const Update) []const u8 {
        return self.app_buf[0..self.app_len];
    }

    pub fn msg(self: *const Update) []const u8 {
        return self.msg_buf[0..self.msg_len];
    }

    fn copy(dst: []u8, src: []const u8) u8 {
        const n = @min(dst.len, src.len);
        @memcpy(dst[0..n], src[0..n]);
        return @intCast(n);
    }
};

/// Copy `src` (valid UTF-8) into `dst`, dropping invisible formatting and
/// text direction characters, and stopping at a code point boundary.
fn sanitize(dst: []u8, src: []const u8) u8 {
    var len: usize = 0;
    var it: std.unicode.Utf8Iterator = .{ .bytes = src, .i = 0 };
    while (it.nextCodepointSlice()) |slice| {
        const cp = std.unicode.utf8Decode(slice) catch continue;
        switch (cp) {
            0x00AD, 0x061C, 0x180E, 0x200B...0x200F, 0x2028...0x202E => continue,
            0x2060...0x206F, 0xFEFF, 0xE0000...0xE007F => continue,
            else => {},
        }
        if (len + slice.len > dst.len) break;
        @memcpy(dst[len..][0..slice.len], slice);
        len += slice.len;
    }
    return @intCast(len);
}

/// One surface's records, least recently updated first.
pub const Store = struct {
    records: std.ArrayList(Update) = .empty,

    pub fn deinit(self: *Store, alloc: Allocator) void {
        self.records.deinit(alloc);
        self.* = .{};
    }

    /// Apply a report. Returns true if the record newly entered a state the
    /// user should hear about (blocked, done or failed).
    pub fn apply(self: *Store, alloc: Allocator, update: Update) Allocator.Error!bool {
        const state = update.state orelse {
            self.clear(update.id());
            return false;
        };

        var previous: ?State = null;
        for (self.records.items, 0..) |*record, i| {
            if (!std.mem.eql(u8, record.id(), update.id())) continue;
            previous = record.state;
            _ = self.records.orderedRemove(i);
            break;
        }
        if (self.records.items.len >= max_records) _ = self.records.orderedRemove(0);
        try self.records.append(alloc, update);

        return switch (state) {
            .blocked, .done, .failed => previous != state,
            .idle, .working => false,
        };
    }

    /// Remove `id` and every record beneath it; an empty id removes all.
    fn clear(self: *Store, id: []const u8) void {
        var i: usize = 0;
        while (i < self.records.items.len) {
            const other = self.records.items[i].id();
            const match = id.len == 0 or std.mem.eql(u8, other, id) or
                (other.len > id.len and other[id.len] == '/' and
                    std.mem.startsWith(u8, other, id));
            if (match) _ = self.records.orderedRemove(i) else i += 1;
        }
    }

    /// A new shell prompt or the child exiting ends anything in progress.
    /// `done` and `failed` survive so the user can still find them.
    pub fn programEnded(self: *Store) void {
        self.drop(&.{ .idle, .working, .blocked });
    }

    /// The user looked at the surface, so finished results are seen.
    pub fn acknowledge(self: *Store) void {
        self.drop(&.{ .done, .failed });
    }

    fn drop(self: *Store, states: []const State) void {
        var i: usize = 0;
        while (i < self.records.items.len) {
            const state = self.records.items[i].state.?;
            if (std.mem.indexOfScalar(State, states, state) != null) {
                _ = self.records.orderedRemove(i);
            } else i += 1;
        }
    }

    /// The most urgent record, or null if there are none.
    pub fn summary(self: *const Store) ?State {
        var result: ?State = null;
        for (self.records.items) |record| {
            const state = record.state.?;
            if (result == null or @backingInt(state) > @backingInt(result.?))
                result = state;
        }
        return result;
    }

    /// One line describing the most urgent record, the newest one on a
    /// tie, such as "omp (40%): Running tests". Null if there are none.
    /// The result is Pango markup, for the tab tooltip: `msg` is escaped
    /// and cut short if `buf` is too small.
    pub fn describe(self: *const Store, buf: []u8) ?[:0]const u8 {
        const urgent = self.summary() orelse return null;
        var i = self.records.items.len;
        const record = while (i > 0) {
            i -= 1;
            if (self.records.items[i].state.? == urgent) break &self.records.items[i];
        } else return null;

        var app = self.appFor(record.id());
        if (app.len == 0) app = "A program";
        var progress_buf: [8]u8 = undefined;
        const progress = if (record.progress) |v|
            std.mem.print(&progress_buf, " ({}%)", .{v}) catch ""
        else
            "";
        const separator = if (record.msg_len > 0) ": " else "";
        const head = std.mem.print(
            buf,
            "{s}{s}{s}",
            .{ app, progress, separator },
        ) catch return null;
        var len = head.len;
        if (len >= buf.len) return null;

        // `app` cannot hold markup characters, but `msg` is any text.
        var it: std.unicode.Utf8Iterator = .{ .bytes = record.msg(), .i = 0 };
        while (it.nextCodepointSlice()) |slice| {
            const text = switch (slice[0]) {
                '&' => "&amp;",
                '<' => "&lt;",
                '>' => "&gt;",
                else => slice,
            };
            if (len + text.len >= buf.len) break;
            @memcpy(buf[len..][0..text.len], text);
            len += text.len;
        }
        buf[len] = 0;
        return buf[0..len :0];
    }

    /// The `app` of a record, inherited from its nearest ancestor.
    pub fn appFor(self: *const Store, id: []const u8) []const u8 {
        var current = id;
        while (true) {
            for (self.records.items) |*record| {
                if (std.mem.eql(u8, record.id(), current) and record.app_len > 0)
                    return record.app();
            }
            if (current.len == 0) return "";
            current = current[0 .. std.mem.lastIndexOfScalar(u8, current, '/') orelse 0];
        }
    }
};

fn testUpdate(state: ?State, id: []const u8, app: []const u8) Update {
    var u: Update = .{ .state = state };
    u.id_len = Update.copy(&u.id_buf, id);
    u.app_len = Update.copy(&u.app_buf, app);
    return u;
}

test "program_status: most urgent record wins" {
    const testing = std.testing;
    var store: Store = .{};
    defer store.deinit(testing.allocator);

    try testing.expect(store.summary() == null);
    try testing.expect(!try store.apply(testing.allocator, testUpdate(.working, "", "")));
    try testing.expect(try store.apply(testing.allocator, testUpdate(.blocked, "a", "")));
    try testing.expectEqual(State.blocked, store.summary().?);
    // Repeating a state is not news.
    try testing.expect(!try store.apply(testing.allocator, testUpdate(.blocked, "a", "")));
    try testing.expectEqual(@as(usize, 2), store.records.items.len);
}

test "program_status: clear removes a subtree only" {
    const testing = std.testing;
    var store: Store = .{};
    defer store.deinit(testing.allocator);

    for ([_][]const u8{ "", "a", "a/b", "ab" }) |id| {
        _ = try store.apply(testing.allocator, testUpdate(.working, id, ""));
    }
    _ = try store.apply(testing.allocator, testUpdate(null, "a", ""));
    try testing.expectEqual(@as(usize, 2), store.records.items.len);
    _ = try store.apply(testing.allocator, testUpdate(null, "", ""));
    try testing.expectEqual(@as(usize, 0), store.records.items.len);
}

test "program_status: prompt and acknowledge lifetimes" {
    const testing = std.testing;
    var store: Store = .{};
    defer store.deinit(testing.allocator);

    _ = try store.apply(testing.allocator, testUpdate(.working, "w", ""));
    _ = try store.apply(testing.allocator, testUpdate(.done, "d", ""));
    _ = try store.apply(testing.allocator, testUpdate(.failed, "f", ""));
    store.programEnded();
    try testing.expectEqual(State.failed, store.summary().?);
    store.acknowledge();
    try testing.expect(store.summary() == null);
}

test "program_status: record cap drops the least recently updated" {
    const testing = std.testing;
    var store: Store = .{};
    defer store.deinit(testing.allocator);

    var buf: [8]u8 = undefined;
    for (0..max_records + 1) |i| {
        const id = try std.mem.print(&buf, "r{}", .{i});
        _ = try store.apply(testing.allocator, testUpdate(.idle, id, ""));
    }
    try testing.expectEqual(@as(usize, max_records), store.records.items.len);
    try testing.expectEqualStrings("r1", store.records.items[0].id());
}

test "program_status: app is inherited from an ancestor" {
    const testing = std.testing;
    var store: Store = .{};
    defer store.deinit(testing.allocator);

    _ = try store.apply(testing.allocator, testUpdate(.working, "", "omp"));
    _ = try store.apply(testing.allocator, testUpdate(.working, "a/b", ""));
    try testing.expectEqualStrings("omp", store.appFor("a/b"));
}

test "program_status: describe the most urgent record" {
    const testing = std.testing;
    var store: Store = .{};
    defer store.deinit(testing.allocator);

    var buf: [256]u8 = undefined;
    try testing.expect(store.describe(&buf) == null);
    _ = try store.apply(testing.allocator, .init(.{
        .state = .working,
        .data = "state=working:app=omp:progress=40:msg=UnVubmluZyB0ZXN0cw==",
    }));
    try testing.expectEqualStrings("omp (40%): Running tests", store.describe(&buf).?);
    _ = try store.apply(testing.allocator, testUpdate(.blocked, "a", ""));
    try testing.expectEqualStrings("omp", store.describe(&buf).?);
}

test "program_status: describe escapes Pango markup in msg" {
    const testing = std.testing;
    var store: Store = .{};
    defer store.deinit(testing.allocator);

    // "a & <b>x</b>"
    _ = try store.apply(testing.allocator, .init(.{
        .state = .working,
        .data = "state=working:app=omp:msg=YSAmIDxiPng8L2I+",
    }));
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("omp: a &amp; &lt;b&gt;x&lt;/b&gt;", store.describe(&buf).?);
}

test "program_status: describe truncates between whole entities" {
    const testing = std.testing;
    var store: Store = .{};
    defer store.deinit(testing.allocator);

    var update = testUpdate(.working, "", "omp");
    @memset(&update.msg_buf, '&');
    update.msg_len = max_msg_bytes;
    _ = try store.apply(testing.allocator, update);

    // The size tab.zig passes; "omp: " plus 50 entities and no partial one.
    var buf: [256]u8 = undefined;
    const result = store.describe(&buf).?;
    try testing.expectStringStartsWith(result, "omp: ");
    var rest: []const u8 = result["omp: ".len..];
    try testing.expectEqual(50 * "&amp;".len, rest.len);
    while (rest.len > 0) : (rest = rest["&amp;".len..]) {
        try testing.expectStringStartsWith(rest, "&amp;");
    }
}

test "program_status: copy a parsed report" {
    const testing = std.testing;
    // "Run\u{202E}?" carries a direction override that must be dropped.
    const update: Update = .init(.{
        .state = .blocked,
        .data = "state=blocked:kind=permission:app=omp:id=a/b:msg=UnVu4oCuPw==",
    });
    try testing.expectEqual(State.blocked, update.state.?);
    try testing.expectEqual(Kind.permission, update.kind.?);
    try testing.expectEqualStrings("omp", update.app());
    try testing.expectEqualStrings("a/b", update.id());
    try testing.expectEqualStrings("Run?", update.msg());
}

test "program_status: truncation keeps whole code points" {
    var dst: [4]u8 = undefined;
    const n = sanitize(&dst, "abc\u{00e9}");
    try std.testing.expectEqualStrings("abc", dst[0..n]);
}
