//! Minimal config-file bridge for the preferences UI.
//!
//! Ghostty's config has no roundtripping serializer (parsed but not
//! emitted), so we manipulate the user's ~/.config/ghostty/config as
//! plain text: replace the last assignment of `key = value` if present,
//! otherwise append a new line. Comments and surrounding lines are
//! preserved.
//!
//! Caveats:
//! - Doesn't understand `+=` (list-append) syntax — treats it as a
//!   regular assignment and overwrites.
//! - If a key appears multiple times, only the last occurrence is
//!   replaced (matching Ghostty's load semantics: later wins). For
//!   `font-family`, where every line counts, use `setFontFamily`.
//! - Doesn't trigger a config reload — caller should request that
//!   separately via the app's reload-config action.

const std = @import("std");
const Allocator = std.mem.Allocator;
const global = @import("../../../global.zig");
const compat_file = @import("../../../lib/compat/file.zig");

const file_load = @import("../../../config/file_load.zig");

const log = std.log.scoped(.gtk_ptyxis_config_bridge);

/// Resolve the user's writable config path. Prefers $XDG_CONFIG_HOME-style
/// path; falls back to ~/.config/ghostty/config.ghostty.
pub fn resolveConfigPath(alloc: Allocator) ![]const u8 {
    return try file_load.defaultXdgPath(alloc);
}

/// Set the value of `key` in the user's config file. Creates the file
/// (and its parent directory) if missing. Replaces the last existing
/// occurrence of `key = ...` (under any of its names), otherwise appends
/// a new line.
pub fn setKey(alloc: Allocator, key: []const u8, value: []const u8, maybe_path: ?[]const u8) !void {
    const path = if (maybe_path) |p| try alloc.dupe(u8, p) else try resolveConfigPath(alloc);
    defer alloc.free(path);

    // Ensure parent directory exists.
    if (std.fs.path.dirname(path)) |dir| {
        std.Io.Dir.createDirAbsolute(global.io(), dir, .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
    }

    // Read existing contents (if any).
    var existing: []u8 = &.{};
    defer if (existing.len != 0) alloc.free(existing);
    existing = blk: {
        const f = std.Io.Dir.openFileAbsolute(global.io(), path, .{}) catch |err| switch (err) {
            error.FileNotFound => break :blk &.{},
            else => return err,
        };
        defer f.close(global.io());
        break :blk try compat_file.readToEndAlloc(f, alloc, 16 * 1024 * 1024);
    };

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);

    const new_line_writer = struct {
        fn write(buf: *std.ArrayList(u8), a: Allocator, k: []const u8, v: []const u8) !void {
            const line = try std.fmt.allocPrint(a, "{s} = {s}\n", .{ k, v });
            defer a.free(line);
            try buf.appendSlice(a, line);
        }
    };

    // Find the last line that assigns `key`. Two-pass: scan to find idx,
    // then write replacing that line.
    var last_match_start: ?usize = null;
    var last_match_end: usize = 0;

    var iter = std.mem.splitScalar(u8, existing, '\n');
    var pos: usize = 0;
    while (iter.next()) |line| {
        defer pos += line.len + 1; // +1 for the \n that split consumed
        if (lineSetsKey(line, key)) {
            last_match_start = pos;
            last_match_end = pos + line.len;
        }
    }

    if (last_match_start) |s| {
        try out.appendSlice(alloc, existing[0..s]);
        try new_line_writer.write(&out, alloc, key, value);
        // Skip the matched line; preserve everything after (the \n at
        // last_match_end is preserved if present).
        if (last_match_end + 1 < existing.len) {
            try out.appendSlice(alloc, existing[last_match_end + 1 ..]);
        } else if (last_match_end < existing.len) {
            // Final line with no trailing newline.
            try out.appendSlice(alloc, existing[last_match_end..last_match_end]);
        }
    } else {
        try out.appendSlice(alloc, existing);
        if (existing.len > 0 and existing[existing.len - 1] != '\n') {
            try out.append(alloc, '\n');
        }
        try new_line_writer.write(&out, alloc, key, value);
    }

    // Atomic-ish write: write to .tmp then rename.
    const tmp_path = try std.fmt.allocPrint(alloc, "{s}.tmp", .{path});
    defer alloc.free(tmp_path);

    {
        const f = try std.Io.Dir.createFileAbsolute(global.io(), tmp_path, .{ .truncate = true });
        defer f.close(global.io());
        try f.writeStreamingAll(global.io(), out.items);
    }
    try std.Io.Dir.renameAbsolute(tmp_path, path, global.io());

    log.info("config write: {s} = {s} -> {s}", .{ key, value, path });
}

/// Like `setKey`, but for list-append keys (e.g. `palette`, `keybind`,
/// `font-family`). Removes every existing assignment to `key` from the
/// file, then appends one new line per element of `values`.
pub fn setKeyList(alloc: Allocator, key: []const u8, values: []const []const u8, maybe_path: ?[]const u8) !void {
    const path = if (maybe_path) |p| try alloc.dupe(u8, p) else try resolveConfigPath(alloc);
    defer alloc.free(path);

    if (std.fs.path.dirname(path)) |dir| {
        std.Io.Dir.createDirAbsolute(global.io(), dir, .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
    }

    var existing: []u8 = &.{};
    defer if (existing.len != 0) alloc.free(existing);
    existing = blk: {
        const f = std.Io.Dir.openFileAbsolute(global.io(), path, .{}) catch |err| switch (err) {
            error.FileNotFound => break :blk &.{},
            else => return err,
        };
        defer f.close(global.io());
        break :blk try compat_file.readToEndAlloc(f, alloc, 16 * 1024 * 1024);
    };

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);

    var iter = std.mem.splitScalar(u8, existing, '\n');
    var first = true;
    while (iter.next()) |line| {
        if (lineSetsKey(line, key)) continue;
        if (!first) try out.append(alloc, '\n');
        try out.appendSlice(alloc, line);
        first = false;
    }
    if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') {
        try out.append(alloc, '\n');
    }
    for (values) |v| {
        const line = try std.fmt.allocPrint(alloc, "{s} = {s}\n", .{ key, v });
        defer alloc.free(line);
        try out.appendSlice(alloc, line);
    }

    const tmp_path = try std.fmt.allocPrint(alloc, "{s}.tmp", .{path});
    defer alloc.free(tmp_path);
    {
        const f = try std.Io.Dir.createFileAbsolute(global.io(), tmp_path, .{ .truncate = true });
        defer f.close(global.io());
        try f.writeStreamingAll(global.io(), out.items);
    }
    try std.Io.Dir.renameAbsolute(tmp_path, path, global.io());

    log.info("config list write: {s} ({d} entries) -> {s}", .{ key, values.len, path });
}

/// Remove every assignment of `key` from the config file. Used when a
/// setting is being replaced by another mechanism (e.g. direct color
/// assignments being replaced by a `theme`).
pub fn removeKey(alloc: Allocator, key: []const u8, maybe_path: ?[]const u8) !void {
    const none: []const []const u8 = &.{};
    try setKeyList(alloc, key, none, maybe_path);
}

/// Resolve the user's themes directory: the `themes` subdirectory of the
/// Ghostty config directory, which is the first location Ghostty searches
/// when resolving a `theme` by name.
pub fn resolveThemesDir(alloc: Allocator) ![]const u8 {
    const config_path = try resolveConfigPath(alloc);
    defer alloc.free(config_path);
    const dir = std.fs.path.dirname(config_path) orelse return error.NoConfigDir;
    return try std.fs.path.join(alloc, &.{ dir, "themes" });
}

/// Write a Ghostty theme file named `name` (a plain file name, no path
/// separators) into the user's themes directory. Any existing file with
/// that name is replaced.
pub fn writeTheme(
    alloc: Allocator,
    name: []const u8,
    contents: []const u8,
) !void {
    if (std.mem.indexOfAny(u8, name, "/\\") != null) return error.InvalidThemeName;
    const dir = try resolveThemesDir(alloc);
    defer alloc.free(dir);
    try writeThemeInDir(alloc, name, contents, dir);
}

/// Write a theme file into an explicit directory. This is also used to
/// keep palette-application tests hermetic.
pub fn writeThemeInDir(
    alloc: Allocator,
    name: []const u8,
    contents: []const u8,
    dir: []const u8,
) !void {
    if (std.mem.indexOfAny(u8, name, "/\\") != null) return error.InvalidThemeName;

    std.Io.Dir.createDirAbsolute(global.io(), dir, .default_dir) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };

    const path = try std.fs.path.join(alloc, &.{ dir, name });
    defer alloc.free(path);

    const tmp_path = try std.fmt.allocPrint(alloc, "{s}.tmp", .{path});
    defer alloc.free(tmp_path);
    {
        const f = try std.Io.Dir.createFileAbsolute(global.io(), tmp_path, .{ .truncate = true });
        defer f.close(global.io());
        try f.writeStreamingAll(global.io(), contents);
    }
    try std.Io.Dir.renameAbsolute(tmp_path, path, global.io());

    log.info("wrote theme: {s}", .{path});
}

/// Sanitize a palette id into something usable as a theme file name.
/// Path separators and the characters that are meaningful in a
/// `theme = light:...,dark:...` value are replaced with `-`.
pub fn sanitizeThemeName(alloc: Allocator, name: []const u8) ![]u8 {
    const out = try alloc.dupe(u8, name);
    for (out) |*c| {
        switch (c.*) {
            '/', '\\', ':', ',', '=' => c.* = '-',
            else => {},
        }
    }
    return out;
}

/// Set or remove a keybinding like `keybind = bind_key=action`.
/// If `action` is null, it removes any existing `keybind = bind_key=...` line.
/// Otherwise, it replaces/adds `keybind = bind_key=action`.
pub fn setKeybind(alloc: Allocator, bind_key: []const u8, maybe_action: ?[]const u8, maybe_path: ?[]const u8) !void {
    const path = if (maybe_path) |p| try alloc.dupe(u8, p) else try resolveConfigPath(alloc);
    defer alloc.free(path);

    if (std.fs.path.dirname(path)) |dir| {
        std.Io.Dir.createDirAbsolute(global.io(), dir, .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
    }

    var existing: []u8 = &.{};
    defer if (existing.len != 0) alloc.free(existing);
    existing = blk: {
        const f = std.Io.Dir.openFileAbsolute(global.io(), path, .{}) catch |err| switch (err) {
            error.FileNotFound => break :blk &.{},
            else => return err,
        };
        defer f.close(global.io());
        break :blk try compat_file.readToEndAlloc(f, alloc, 16 * 1024 * 1024);
    };

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);

    var iter = std.mem.splitScalar(u8, existing, '\n');
    var first = true;
    while (iter.next()) |line| {
        if (lineAssignsKeybind(line, bind_key)) continue;
        if (!first) try out.append(alloc, '\n');
        try out.appendSlice(alloc, line);
        first = false;
    }

    if (maybe_action) |action| {
        if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') {
            try out.append(alloc, '\n');
        }
        const line = try std.fmt.allocPrint(alloc, "keybind = {s}={s}\n", .{ bind_key, action });
        defer alloc.free(line);
        try out.appendSlice(alloc, line);
    }

    const tmp_path = try std.fmt.allocPrint(alloc, "{s}.tmp", .{path});
    defer alloc.free(tmp_path);
    {
        const f = try std.Io.Dir.createFileAbsolute(global.io(), tmp_path, .{ .truncate = true });
        defer f.close(global.io());
        try f.writeStreamingAll(global.io(), out.items);
    }
    try std.Io.Dir.renameAbsolute(tmp_path, path, global.io());

    log.info("config keybind write: {s} -> {s}", .{ bind_key, path });
}

/// What the `font-family` lines of `data` amount to: null if there are
/// none, "" if they end up reset (the system font), otherwise the primary
/// family. The result points into `data`.
pub fn fontFamilyState(data: []const u8) ?[]const u8 {
    var state: ?[]const u8 = null;
    var iter = std.mem.splitScalar(u8, data, '\n');
    while (iter.next()) |line| {
        const value = fontFamilyValue(line) orelse continue;
        if (value.len == 0 or state == null or state.?.len == 0) state = value;
    }
    return state;
}

/// Make `family` the primary font of the file, or the system font if it
/// is "". See `setFontFamily`.
pub fn setPrimaryFont(alloc: Allocator, family: []const u8, maybe_path: ?[]const u8) !void {
    const path = if (maybe_path) |p| try alloc.dupe(u8, p) else try resolveConfigPath(alloc);
    defer alloc.free(path);

    var arena: std.heap.ArenaAllocator = .init(alloc);
    defer arena.deinit();
    const existing = try readOrEmpty(arena.allocator(), path);
    try setFontFamily(alloc, fontFamilyState(existing), family, path);
}

/// Read a config file, treating a missing one as empty. Caller-owned.
pub fn readOrEmpty(alloc: Allocator, path: []const u8) ![]u8 {
    const f = std.Io.Dir.openFileAbsolute(global.io(), path, .{}) catch |err| switch (err) {
        error.FileNotFound => return try alloc.alloc(u8, 0),
        else => return err,
    };
    defer f.close(global.io());
    return try compat_file.readToEndAlloc(f, alloc, 16 * 1024 * 1024);
}

/// Change the primary font from `old` to `new` (both as returned by
/// `fontFamilyState`). `font-family` is a list in which the first entry
/// is the primary font and an empty one resets it, so `setKey` can't be
/// used. Other fonts in the file are kept as fallbacks. Clearing the
/// font (`new` is "") puts a reset after them, which keeps their lines
/// in the file but lets the system font take effect.
pub fn setFontFamily(
    alloc: Allocator,
    old: ?[]const u8,
    new: ?[]const u8,
    maybe_path: ?[]const u8,
) !void {
    const path = if (maybe_path) |p| try alloc.dupe(u8, p) else try resolveConfigPath(alloc);
    defer alloc.free(path);

    var arena: std.heap.ArenaAllocator = .init(alloc);
    defer arena.deinit();
    const a = arena.allocator();

    if (std.fs.path.dirname(path)) |dir| {
        std.Io.Dir.createDirAbsolute(global.io(), dir, .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
    }

    const existing = try readOrEmpty(a, path);

    var lines: std.ArrayList([]const u8) = .empty;
    var iter = std.mem.splitScalar(u8, existing, '\n');
    while (iter.next()) |line| try lines.append(a, line);
    if (lines.getLast().len == 0) _ = lines.pop();

    // Only the lines after the last reset are in effect.
    var start: usize = 0;
    for (lines.items, 0..) |line, i| {
        const value = fontFamilyValue(line) orelse continue;
        if (value.len == 0) start = i + 1;
    }

    // Drop the old primary. Dropping the new one too avoids a duplicate.
    var i = start;
    while (i < lines.items.len) {
        const value = fontFamilyValue(lines.items[i]) orelse {
            i += 1;
            continue;
        };
        const is_old = if (old) |v| std.mem.eql(u8, value, v) else false;
        const is_new = if (new) |v| std.mem.eql(u8, value, v) else false;
        if (is_old or is_new) {
            _ = lines.orderedRemove(i);
        } else {
            i += 1;
        }
    }

    if (new) |family| {
        var first: ?usize = null;
        var last: ?usize = null;
        for (lines.items, 0..) |line, n| {
            if (fontFamilyValue(line) == null) continue;
            if (n >= start and first == null) first = n;
            last = n;
        }

        const new_line = try std.fmt.allocPrint(a, "font-family = {s}", .{family});
        const after_last = if (last) |n| n + 1 else lines.items.len;
        if (family.len > 0) {
            try lines.insert(a, first orelse after_last, new_line);
        } else if (first != null or last == null) {
            try lines.insert(a, after_last, new_line);
        }
    }

    var out: std.ArrayList(u8) = .empty;
    for (lines.items) |line| {
        try out.appendSlice(a, line);
        try out.append(a, '\n');
    }

    const tmp_path = try std.fmt.allocPrint(a, "{s}.tmp", .{path});
    {
        const f = try std.Io.Dir.createFileAbsolute(global.io(), tmp_path, .{ .truncate = true });
        defer f.close(global.io());
        try f.writeStreamingAll(global.io(), out.items);
    }
    try std.Io.Dir.renameAbsolute(tmp_path, path, global.io());

    log.info("config font write: {s} -> {s}", .{ new orelse "(removed)", path });
}

/// The value of a non-comment `font-family` line, without any quotes.
fn fontFamilyValue(line: []const u8) ?[]const u8 {
    if (!lineAssignsKey(line, "font-family")) return null;
    const eq = std.mem.indexOfScalar(u8, line, '=').?;
    const value = std.mem.trim(u8, line[eq + 1 ..], " \t\r");
    if (value.len >= 2 and value[0] == '"' and value[value.len - 1] == '"') {
        return value[1 .. value.len - 1];
    }
    return value;
}

/// Old key names that Ghostty still accepts, each with its current name.
const renamed_keys = [_][2][]const u8{
    .{ "scrollback-limit", "scrollback-limit-bytes" },
    .{ "bold-is-bright", "bold-color" },
};

/// The current name of `key`.
pub fn canonicalKey(key: []const u8) []const u8 {
    for (renamed_keys) |names| {
        if (std.mem.eql(u8, key, names[0])) return names[1];
    }
    return key;
}

/// Returns true if `line` assigns `key` under any of its names.
fn lineSetsKey(line: []const u8, key: []const u8) bool {
    const name = canonicalKey(key);
    if (lineAssignsKey(line, name)) return true;
    for (renamed_keys) |names| {
        if (std.mem.eql(u8, names[1], name) and lineAssignsKey(line, names[0])) return true;
    }
    return false;
}

/// Returns true if `line` is a non-comment assignment of `key`.
fn lineAssignsKey(line: []const u8, key: []const u8) bool {
    var i: usize = 0;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) : (i += 1) {}
    if (i >= line.len) return false;
    if (line[i] == '#') return false;
    if (!std.mem.startsWith(u8, line[i..], key)) return false;
    var j = i + key.len;
    while (j < line.len and (line[j] == ' ' or line[j] == '\t')) : (j += 1) {}
    return j < line.len and line[j] == '=';
}

fn lineAssignsKeybind(line: []const u8, bind_key: []const u8) bool {
    var i: usize = 0;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) : (i += 1) {}
    if (i >= line.len) return false;
    if (line[i] == '#') return false;
    if (!std.mem.startsWith(u8, line[i..], "keybind")) return false;
    var j = i + "keybind".len;
    while (j < line.len and (line[j] == ' ' or line[j] == '\t')) : (j += 1) {}
    if (j >= line.len or line[j] != '=') return false;
    j += 1;
    while (j < line.len and (line[j] == ' ' or line[j] == '\t')) : (j += 1) {}
    if (j >= line.len) return false;
    if (!std.mem.startsWith(u8, line[j..], bind_key)) return false;
    var k = j + bind_key.len;
    while (k < line.len and (line[k] == ' ' or line[k] == '\t')) : (k += 1) {}
    return k < line.len and line[k] == '=';
}

test "lineAssignsKey - simple" {
    try std.testing.expect(lineAssignsKey("background-opacity = 0.8", "background-opacity"));
    try std.testing.expect(lineAssignsKey("  background-opacity=0.8", "background-opacity"));
    try std.testing.expect(!lineAssignsKey("# background-opacity = 0.8", "background-opacity"));
    try std.testing.expect(!lineAssignsKey("background-opacity-foo = 1", "background-opacity"));
    try std.testing.expect(!lineAssignsKey("font-family = X", "background-opacity"));
}

// ---------------------------------------------------------------------
// Hermetic file round-trip tests. All use the explicit-path parameter,
// so nothing touches the user's real config.

const TestFile = struct {
    tmp: std.testing.TmpDir,
    path: []u8,

    fn init(alloc: Allocator) !TestFile {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        // NB: see profile_store.zig TestEnv — realPathFileAlloc's
        // sentinel byte trips the test allocator's size check on free.
        var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path_len = try tmp.dir.realPathFile(std.testing.io, ".", &path_buf);
        const base = try alloc.dupe(u8, path_buf[0..path_len]);
        defer alloc.free(base);
        const path = try std.fmt.allocPrint(alloc, "{s}/config", .{base});
        return .{ .tmp = tmp, .path = path };
    }

    fn deinit(self: *TestFile, alloc: Allocator) void {
        alloc.free(self.path);
        self.tmp.cleanup();
    }

    fn write(self: *TestFile, contents: []const u8) !void {
        const f = try std.Io.Dir.createFileAbsolute(std.testing.io, self.path, .{ .truncate = true });
        defer f.close(std.testing.io);
        try f.writeStreamingAll(std.testing.io, contents);
    }

    fn read(self: *TestFile, alloc: Allocator) ![]u8 {
        const f = try std.Io.Dir.openFileAbsolute(std.testing.io, self.path, .{});
        defer f.close(std.testing.io);
        return try compat_file.readToEndAlloc(f, alloc, 1 << 20);
    }
};

test "config_bridge: setKey creates file and appends" {
    const alloc = std.testing.allocator;
    var tf = try TestFile.init(alloc);
    defer tf.deinit(alloc);

    try setKey(alloc, "background-opacity", "0.85", tf.path);
    const out = try tf.read(alloc);
    defer alloc.free(out);
    try std.testing.expectEqualStrings("background-opacity = 0.85\n", out);
}

test "config_bridge: setKey replaces last occurrence, preserves comments" {
    const alloc = std.testing.allocator;
    var tf = try TestFile.init(alloc);
    defer tf.deinit(alloc);

    try tf.write(
        \\# my config
        \\background-opacity = 0.5
        \\font-family = X
        \\background-opacity = 0.6
        \\
    );
    try setKey(alloc, "background-opacity", "0.9", tf.path);
    const out = try tf.read(alloc);
    defer alloc.free(out);
    try std.testing.expectEqualStrings(
        \\# my config
        \\background-opacity = 0.5
        \\font-family = X
        \\background-opacity = 0.9
        \\
    , out);
}

test "config_bridge: setKey appends to file without trailing newline" {
    const alloc = std.testing.allocator;
    var tf = try TestFile.init(alloc);
    defer tf.deinit(alloc);

    try tf.write("font-family = X"); // no trailing \n
    try setKey(alloc, "cursor-style", "bar", tf.path);
    const out = try tf.read(alloc);
    defer alloc.free(out);
    try std.testing.expectEqualStrings("font-family = X\ncursor-style = bar\n", out);
}

test "config_bridge: setKey replaces final line lacking trailing newline" {
    const alloc = std.testing.allocator;
    var tf = try TestFile.init(alloc);
    defer tf.deinit(alloc);

    try tf.write("a = 1\ncursor-style = block"); // no trailing \n
    try setKey(alloc, "cursor-style", "bar", tf.path);
    const out = try tf.read(alloc);
    defer alloc.free(out);
    try std.testing.expectEqualStrings("a = 1\ncursor-style = bar\n", out);
}

test "config_bridge: setKeyList removes all then appends" {
    const alloc = std.testing.allocator;
    var tf = try TestFile.init(alloc);
    defer tf.deinit(alloc);

    try tf.write(
        \\palette = 0=#000000
        \\font-family = X
        \\palette = 1=#111111
        \\
    );
    try setKeyList(alloc, "palette", &.{ "0=#aaaaaa", "1=#bbbbbb" }, tf.path);
    const out = try tf.read(alloc);
    defer alloc.free(out);
    try std.testing.expectEqualStrings(
        \\font-family = X
        \\palette = 0=#aaaaaa
        \\palette = 1=#bbbbbb
        \\
    , out);
}

test "config_bridge: removeKey drops every assignment" {
    const alloc = std.testing.allocator;
    var tf = try TestFile.init(alloc);
    defer tf.deinit(alloc);

    try tf.write(
        \\background = #000000
        \\font-family = X
        \\background = #111111
        \\
    );
    try removeKey(alloc, "background", tf.path);
    const out = try tf.read(alloc);
    defer alloc.free(out);
    try std.testing.expectEqualStrings(
        \\font-family = X
        \\
    , out);
}

test "config_bridge: sanitizeThemeName replaces separators" {
    const alloc = std.testing.allocator;
    const out = try sanitizeThemeName(alloc, "a/b:c,d=e f");
    defer alloc.free(out);
    try std.testing.expectEqualStrings("a-b-c-d-e f", out);
}

test "config_bridge: setKeybind adds, replaces, and removes" {
    const alloc = std.testing.allocator;
    var tf = try TestFile.init(alloc);
    defer tf.deinit(alloc);

    try setKeybind(alloc, "ctrl+t", "new_tab", tf.path);
    {
        const out = try tf.read(alloc);
        defer alloc.free(out);
        try std.testing.expectEqualStrings("keybind = ctrl+t=new_tab\n", out);
    }

    // Replacing the same trigger leaves a single line.
    try setKeybind(alloc, "ctrl+t", "new_window", tf.path);
    {
        const out = try tf.read(alloc);
        defer alloc.free(out);
        try std.testing.expectEqualStrings("keybind = ctrl+t=new_window\n", out);
    }

    // Removing (null action) deletes the line, keeps other bindings.
    try setKeybind(alloc, "ctrl+d", "inspector:toggle", tf.path);
    try setKeybind(alloc, "ctrl+t", null, tf.path);
    {
        const out = try tf.read(alloc);
        defer alloc.free(out);
        try std.testing.expectEqualStrings("keybind = ctrl+d=inspector:toggle\n", out);
    }
}

test "config_bridge: emitted file parses with Ghostty's real config loader" {
    const alloc = std.testing.allocator;
    var tf = try TestFile.init(alloc);
    defer tf.deinit(alloc);

    // Write the same keys the preferences UI writes.
    try setKey(alloc, "background-opacity", "0.85", tf.path);
    try setKey(alloc, "cursor-style", "block_hollow", tf.path);
    try setKey(alloc, "bell-features", "audio,no-attention,title", tf.path);
    try setKey(alloc, "scroll-to-bottom", "no-keystroke,output", tf.path);
    try setKeybind(alloc, "ctrl+t", "new_tab", tf.path);
    try setKeyList(alloc, "palette", &.{ "0=#1e1e1e", "1=#ff5555" }, tf.path);

    const Config = @import("../../../config.zig").Config;
    var cfg = try Config.default(alloc);
    defer cfg.deinit();
    try cfg.loadFile(alloc, tf.path);
    try cfg.finalize();

    try std.testing.expectApproxEqAbs(@as(f64, 0.85), cfg.@"background-opacity", 0.001);
    try std.testing.expectEqual(.block_hollow, cfg.@"cursor-style");
    try std.testing.expect(cfg.@"bell-features".audio);
    try std.testing.expect(!cfg.@"bell-features".attention);
    try std.testing.expect(cfg.@"bell-features".title);
    try std.testing.expect(!cfg.@"scroll-to-bottom".keystroke);
    try std.testing.expect(cfg.@"scroll-to-bottom".output);
    // The config must parse with zero diagnostics — a diagnostic means
    // the UI wrote a line Ghostty rejects.
    try std.testing.expect(cfg._diagnostics.empty());
}

test "lineAssignsKeybind" {
    try std.testing.expect(lineAssignsKeybind("keybind = backspace=text:\\x7f", "backspace"));
    try std.testing.expect(lineAssignsKeybind("  keybind=backspace = text:\\x7f", "backspace"));
    try std.testing.expect(!lineAssignsKeybind("# keybind = backspace=text:\\x7f", "backspace"));
    try std.testing.expect(!lineAssignsKeybind("keybind = delete=text:\\x7f", "backspace"));
}

// ---------------------------------------------------------------------
// Fuzz targets. The config file is arbitrary user text, so the line
// matchers and the text-rewriting functions must hold up on any bytes.

/// Encode a corpus entry the way `std.testing.Smith.slice` reads it back:
/// a little-endian u32 length, then the bytes.
fn fuzzSeed(comptime bytes: []const u8) []const u8 {
    // Forced to comptime so the result is static, not on this stack frame.
    return comptime &std.mem.toBytes(std.mem.nativeToLittle(u32, bytes.len)) ++ bytes;
}

const fuzz_corpus: []const []const u8 = &.{
    fuzzSeed(
        \\# my config
        \\background-opacity = 0.5
        \\font-family = X
        \\background-opacity = 0.6
        \\
    ),
    // No trailing newline.
    fuzzSeed("a = 1\nfont-size = 11"),
    fuzzSeed("font-size=10\n  font-size\t=\t13\n# font-size = 9\nfont-size-foo = 1\n"),
    fuzzSeed(
        \\keybind = backspace=text:\x7f
        \\  keybind=ctrl+t = new_tab
        \\# keybind = ctrl+t=close_surface
        \\keybind = ctrl+d=inspector:toggle
        \\
    ),
    fuzzSeed("\n\n"),
    fuzzSeed("font-size"),
    fuzzSeed(""),
};

const fuzz_keys = [_][]const u8{ "font-size", "keybind", "background-opacity", "" };
const fuzz_binds = [_][]const u8{ "ctrl+t", "backspace", "keybind", "" };

fn fuzzLineMatchers(_: void, smith: *std.testing.Smith) !void {
    var buf: [2048]u8 = undefined;
    const bytes = buf[0..smith.slice(&buf)];

    var iter = std.mem.splitScalar(u8, bytes, '\n');
    while (iter.next()) |line| {
        const trimmed = std.mem.trimStart(u8, line, " \t");
        for (fuzz_keys) |key| {
            if (lineAssignsKey(line, key)) {
                try std.testing.expect(std.mem.startsWith(u8, trimmed, key));
                try std.testing.expect(trimmed.len == 0 or trimmed[0] != '#');
            }
        }
        for (fuzz_binds) |bind| {
            if (lineAssignsKeybind(line, bind)) {
                try std.testing.expect(std.mem.startsWith(u8, trimmed, "keybind"));
                try std.testing.expect(std.mem.indexOf(u8, trimmed, bind) != null);
            }
        }
    }
}

test "config_bridge fuzz: line matchers" {
    try std.testing.fuzz({}, fuzzLineMatchers, .{ .corpus = fuzz_corpus });
}

const LineMatcher = union(enum) {
    key: []const u8,
    keybind: []const u8,

    fn matches(self: LineMatcher, line: []const u8) bool {
        return switch (self) {
            .key => |k| lineAssignsKey(line, k),
            .keybind => |b| lineAssignsKeybind(line, b),
        };
    }
};

/// Every line of `orig` that `m` does not match must appear in `out`,
/// in the same order.
fn expectKeptLines(orig: []const u8, out: []const u8, m: LineMatcher) !void {
    var out_iter = std.mem.splitScalar(u8, out, '\n');
    var orig_iter = std.mem.splitScalar(u8, orig, '\n');
    next: while (orig_iter.next()) |line| {
        if (m.matches(line)) continue;
        while (out_iter.next()) |o| {
            if (std.mem.eql(u8, o, line)) continue :next;
        }
        std.debug.print("line lost: {any}\norig: {any}\nout: {any}\n", .{ line, orig, out });
        return error.TestUnexpectedResult;
    }
}

/// The last line of `out` that `m` matches must equal `expected`, or
/// there must be no such line when `expected` is null.
fn expectLastAssignment(out: []const u8, m: LineMatcher, expected: ?[]const u8) !void {
    var last: ?[]const u8 = null;
    var iter = std.mem.splitScalar(u8, out, '\n');
    while (iter.next()) |line| {
        if (m.matches(line)) last = line;
    }
    if (expected) |e| {
        try std.testing.expect(last != null);
        try std.testing.expectEqualStrings(e, last.?);
    } else {
        try std.testing.expectEqual(@as(?[]const u8, null), last);
    }
}

fn fuzzTextEdits(_: void, smith: *std.testing.Smith) !void {
    const alloc = std.testing.allocator;
    var buf: [2048]u8 = undefined;
    const bytes = buf[0..smith.slice(&buf)];

    var tf = try TestFile.init(alloc);
    defer tf.deinit(alloc);

    const key_m: LineMatcher = .{ .key = "font-size" };
    const bind_m: LineMatcher = .{ .keybind = "ctrl+t" };

    try tf.write(bytes);
    try setKey(alloc, "font-size", "12", tf.path);
    {
        const out = try tf.read(alloc);
        defer alloc.free(out);
        try expectKeptLines(bytes, out, key_m);
        try expectLastAssignment(out, key_m, "font-size = 12");
    }

    try tf.write(bytes);
    try setKeybind(alloc, "ctrl+t", "new_tab", tf.path);
    {
        const out = try tf.read(alloc);
        defer alloc.free(out);
        try expectKeptLines(bytes, out, bind_m);
        try expectLastAssignment(out, bind_m, "keybind = ctrl+t=new_tab");
    }

    try tf.write(bytes);
    try setKeybind(alloc, "ctrl+t", null, tf.path);
    {
        const out = try tf.read(alloc);
        defer alloc.free(out);
        try expectKeptLines(bytes, out, bind_m);
        try expectLastAssignment(out, bind_m, null);
    }

    try tf.write(bytes);
    try removeKey(alloc, "font-size", tf.path);
    {
        const out = try tf.read(alloc);
        defer alloc.free(out);
        try expectKeptLines(bytes, out, key_m);
        try expectLastAssignment(out, key_m, null);
    }
}

test "config_bridge fuzz: text edits" {
    try std.testing.fuzz({}, fuzzTextEdits, .{ .corpus = fuzz_corpus });
}
