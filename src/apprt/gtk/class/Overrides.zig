const std = @import("std");
const Allocator = std.mem.Allocator;

const glib = @import("glib");

const cli = @import("../../../cli.zig");
const configpkg = @import("../../../config.zig");

const log = std.log.scoped(.gtk_ghostty_overrides);

const Overrides = @This();
const ParseError = Allocator.Error || error{ValueRequired};

command: ?configpkg.Command,
shell_integration: ?configpkg.Config.ShellIntegration,
working_directory: ?[:0]const u8,
title: ?[:0]const u8,
container_spawn_token: ?u64 = null,

pub const none: Overrides = .{
    .command = null,
    .shell_integration = null,
    .working_directory = null,
    .title = null,
    .container_spawn_token = null,
};

pub fn parse(arena_alloc: Allocator, arguments_it: *glib.VariantIter) ParseError!Overrides {
    var args: std.ArrayList([:0]const u8) = .empty;

    var working_directory: ?[:0]const u8 = null;
    var title: ?[:0]const u8 = null;
    var command: ?configpkg.Command = null;
    var parsed_shell_integration: struct {
        @"shell-integration": ?configpkg.Config.ShellIntegration = null,
    } = .{};

    const s_variant_type = glib.VariantType.new("s");
    defer s_variant_type.free();

    var e_seen: bool = false;
    var i: usize = 0;

    while (arguments_it.nextValue()) |value| : (i += 1) {
        defer value.unref();

        // just to be sure
        if (value.isOfType(s_variant_type) == 0) continue;

        var len: usize = undefined;
        const buf = value.getString(&len);
        const str = buf[0..len];

        log.debug("argument: {d} {s}", .{ i, str });

        if (e_seen) {
            const copy = arena_alloc.dupeSentinel(u8, str, 0) catch |err| {
                log.warn("unable to duplicate argument {d} {s}: {t}", .{ i, str, err });
                return err;
            };
            args.append(arena_alloc, copy) catch |err| {
                log.warn("unable to append argument {d} {s}: {t}", .{ i, str, err });
                return err;
            };
            continue;
        }

        if (std.mem.eql(u8, str, "-e")) {
            e_seen = true;
            continue;
        }

        if (std.mem.cutPrefix(u8, str, "--command=")) |v| {
            var cmd: configpkg.Command = undefined;
            cmd.parseCLI(arena_alloc, v) catch |err| {
                log.warn("unable to parse command: {t}", .{err});
                return err;
            };
            command = cmd;
            continue;
        }

        if (std.mem.cutPrefix(u8, str, "--shell-integration=")) |v| {
            cli.args.parseIntoField(
                @TypeOf(parsed_shell_integration),
                arena_alloc,
                &parsed_shell_integration,
                "shell-integration",
                std.mem.trim(u8, v, &std.ascii.whitespace),
            ) catch |err| {
                log.warn("unable to parse shell integration {s}: {t}", .{ v, err });
                continue;
            };
            continue;
        }

        if (std.mem.cutPrefix(u8, str, "--working-directory=")) |v| {
            working_directory = arena_alloc.dupeSentinel(u8, std.mem.trim(u8, v, &std.ascii.whitespace), 0) catch |err| {
                log.warn("unable to duplicate working directory: {t}", .{err});
                return err;
            };
            continue;
        }

        if (std.mem.cutPrefix(u8, str, "--title=")) |v| {
            title = arena_alloc.dupeSentinel(u8, std.mem.trim(u8, v, &std.ascii.whitespace), 0) catch |err| {
                log.warn("unable to duplicate title: {t}", .{err});
                return err;
            };
            continue;
        }
    }

    if (args.items.len > 0) {
        command = .{
            .direct = args.items,
        };
    }

    return .{
        .command = command,
        .shell_integration = parsed_shell_integration.@"shell-integration",
        .working_directory = working_directory,
        .title = title,
    };
}

/// Parse an array of strings (`as`), the type that the `app.new-window` and
/// `app.new-tab` actions receive over D-Bus.
fn testParse(arena_alloc: Allocator, arguments: []const [*:0]const u8) ParseError!Overrides {
    const array = glib.Variant.newStrv(arguments.ptr, @intCast(arguments.len)).refSink();
    defer array.unref();

    var it: glib.VariantIter = undefined;
    _ = it.init(array);
    return parse(arena_alloc, &it);
}

test "Overrides: no arguments" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    try testing.expectEqualDeep(none, try testParse(arena.allocator(), &.{}));
}

test "Overrides: -e collects the remaining arguments verbatim" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    const overrides = try testParse(arena.allocator(), &.{
        "--title=before",
        "-e",
        "nvim",
        " a b ",
        "--title=after",
        "-e",
    });

    const expected: []const [:0]const u8 = &.{ "nvim", " a b ", "--title=after", "-e" };
    try testing.expectEqualDeep(
        @as(?configpkg.Command, .{ .direct = expected }),
        overrides.command,
    );
    try testing.expectEqualStrings("before", overrides.title.?);
}

test "Overrides: -e arguments override --command" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const overridden = try testParse(alloc, &.{ "--command=top", "-e", "htop" });
    const expected: []const [:0]const u8 = &.{"htop"};
    try testing.expectEqualDeep(
        @as(?configpkg.Command, .{ .direct = expected }),
        overridden.command,
    );

    // A bare -e has nothing to run, so --command stays in effect.
    const bare = try testParse(alloc, &.{ "--command=top", "-e" });
    try testing.expectEqualStrings("top", bare.command.?.shell);
}

test "Overrides: values are trimmed" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    const overrides = try testParse(arena.allocator(), &.{
        "--command=  echo hi  ",
        "--working-directory= \t/tmp/my dir\n ",
        "--title=\t my title \r\n",
        "--shell-integration= fish ",
    });

    try testing.expectEqualStrings("echo hi", overrides.command.?.shell);
    try testing.expectEqualStrings("/tmp/my dir", overrides.working_directory.?);
    try testing.expectEqualStrings("my title", overrides.title.?);
    try testing.expectEqual(.fish, overrides.shell_integration.?);
}

test "Overrides: empty --command is an error" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    try testing.expectError(
        error.ValueRequired,
        testParse(arena.allocator(), &.{"--command= "}),
    );
}

test "Overrides: invalid --shell-integration is skipped" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    const overrides = try testParse(arena.allocator(), &.{
        "--shell-integration=not-a-shell",
        "--title=still parsed",
    });

    try testing.expect(overrides.shell_integration == null);
    try testing.expectEqualStrings("still parsed", overrides.title.?);
}

test "Overrides: non-string variants are skipped" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    // An array has a single element type, so mix types with a tuple.
    const children = [_]*glib.Variant{
        glib.Variant.newInt32(1),
        glib.Variant.newString("--title=title"),
        glib.Variant.newString("-e"),
        glib.Variant.newBoolean(1),
        glib.Variant.newString("top"),
    };
    const tuple = glib.Variant.newTuple(&children, children.len).refSink();
    defer tuple.unref();

    var it: glib.VariantIter = undefined;
    _ = it.init(tuple);
    const overrides = try parse(arena.allocator(), &it);

    const expected: []const [:0]const u8 = &.{"top"};
    try testing.expectEqualDeep(
        @as(?configpkg.Command, .{ .direct = expected }),
        overrides.command,
    );
    try testing.expectEqualStrings("title", overrides.title.?);
}
