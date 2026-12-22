const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const renderer = @import("../renderer.zig");
const terminal = @import("../terminal/main.zig");
const termio = @import("../termio.zig");
const Pty = @import("../pty.zig").Pty;
const ProcessInfo = @import("../pty.zig").ProcessInfo;
const windows = @import("../os/main.zig").windows;

const log = std.log.scoped(.io_adopt);

/// The kinds of backends.
pub const Kind = enum { exec, adopt };

/// Configuration for the various backend types.
pub const Config = union(Kind) {
    /// Exec uses posix exec to run a command with a pty.
    exec: termio.Exec.Config,

    /// Adopt uses a PTY master created by an external process.
    adopt: Adopt.Config,
};

/// Backend implementations. A backend is responsible for owning the pty
/// behavior and providing read/write capabilities.
pub const Backend = union(Kind) {
    exec: termio.Exec,
    adopt: Adopt,

    pub fn deinit(self: *Backend) void {
        switch (self.*) {
            .exec => |*exec| exec.deinit(),
            .adopt => |*adopt| adopt.deinit(),
        }
    }

    pub fn initTerminal(self: *Backend, t: *terminal.Terminal) void {
        switch (self.*) {
            .exec => |*exec| exec.initTerminal(t),
            .adopt => |*adopt| adopt.initTerminal(t),
        }
    }

    pub fn threadEnter(
        self: *Backend,
        alloc: Allocator,
        io: *termio.Termio,
        td: *termio.Termio.ThreadData,
    ) !void {
        switch (self.*) {
            .exec => |*exec| try exec.threadEnter(alloc, io, td),
            .adopt => |*adopt| try adopt.threadEnter(io, td),
        }
    }

    pub fn threadExit(self: *Backend, td: *termio.Termio.ThreadData) void {
        switch (self.*) {
            .exec => |*exec| exec.threadExit(td),
            .adopt => |*adopt| adopt.threadExit(td),
        }
    }

    pub fn focusGained(
        self: *Backend,
        td: *termio.Termio.ThreadData,
        focused: bool,
    ) !void {
        switch (self.*) {
            .exec => |*exec| try exec.focusGained(td, focused),
            .adopt => try termio.Exec.focusGainedPty(td, focused),
        }
    }

    pub fn resize(
        self: *Backend,
        grid_size: renderer.GridSize,
        screen_size: renderer.ScreenSize,
    ) !void {
        switch (self.*) {
            .exec => |*exec| try exec.resize(grid_size, screen_size),
            .adopt => |*adopt| try adopt.resize(grid_size, screen_size),
        }
    }

    pub fn queueWrite(
        self: *Backend,
        alloc: Allocator,
        td: *termio.Termio.ThreadData,
        data: []const u8,
        linefeed: bool,
    ) !void {
        switch (self.*) {
            .exec => |*exec| try exec.queueWrite(alloc, td, data, linefeed),
            .adopt => try termio.Exec.queueWritePty(alloc, td, data, linefeed),
        }
    }

    /// Restart the subprocess in-place. Adopted PTYs have no subprocess
    /// we own, so this is a no-op for them.
    pub fn restartSubprocess(
        self: *Backend,
        alloc: Allocator,
        io: *termio.Termio,
        td: *termio.Termio.ThreadData,
    ) !void {
        switch (self.*) {
            .exec => |*exec| try exec.restartSubprocess(alloc, io, td),
            .adopt => log.warn("restart_subprocess ignored for adopted pty", .{}),
        }
    }

    pub fn childExitedAbnormally(
        self: *Backend,
        gpa: Allocator,
        t: *terminal.Terminal,
        exit_code: u32,
        runtime_ms: u64,
    ) !void {
        switch (self.*) {
            .exec => |*exec| try exec.childExitedAbnormally(
                gpa,
                t,
                exit_code,
                runtime_ms,
            ),
            .adopt => unreachable,
        }
    }

    /// Get information about the process(es) attached to the backend. Returns
    /// `null` if there was an error getting the information or the information
    /// is not available on a particular platform.
    pub fn getProcessInfo(self: *Backend, comptime info: ProcessInfo) ?ProcessInfo.Type(info) {
        return switch (self.*) {
            .exec => |*exec| exec.getProcessInfo(info),
            .adopt => |*adopt| adopt.getProcessInfo(info),
        };
    }
};

/// Termio backend for an externally-created PTY master.
pub const Adopt = struct {
    master_fd: Pty.Fd,
    pty: if (builtin.os.tag == .windows) void else Pty,

    pub const Config = struct {
        master_fd: Pty.Fd,
    };

    pub fn init(config: Adopt.Config) Adopt {
        return .{
            .master_fd = config.master_fd,
            .pty = if (comptime builtin.os.tag == .windows) {} else .{
                .master = config.master_fd,
                .slave = -1,
            },
        };
    }

    pub fn deinit(self: *Adopt) void {
        if (comptime builtin.os.tag == .windows) {
            _ = windows.exp.kernel32.CloseHandle(self.master_fd);
        } else {
            self.pty.deinit();
        }
        self.* = undefined;
    }

    pub fn initTerminal(self: *Adopt, t: *terminal.Terminal) void {
        self.resize(
            .{ .columns = t.cols, .rows = t.rows },
            .{ .width = t.width_px, .height = t.height_px },
        ) catch |err| {
            log.warn("failed to set size on adopted pty err={}", .{err});
        };
    }

    pub fn threadEnter(
        self: *Adopt,
        io: *termio.Termio,
        td: *termio.Termio.ThreadData,
    ) !void {
        try termio.Exec.threadEnterPty(
            .{ .read = self.master_fd, .write = self.master_fd },
            null,
            io,
            td,
            .adopt,
        );
    }

    pub fn threadExit(_: *Adopt, td: *termio.Termio.ThreadData) void {
        termio.Exec.threadExitPty(td);
    }

    pub fn resize(
        self: *Adopt,
        grid_size: renderer.GridSize,
        screen_size: renderer.ScreenSize,
    ) !void {
        if (comptime builtin.os.tag == .windows) {
            return error.OperationNotSupported;
        } else {
            try self.pty.setSize(.{
                .ws_row = std.math.cast(u16, grid_size.rows) orelse std.math.maxInt(u16),
                .ws_col = std.math.cast(u16, grid_size.columns) orelse std.math.maxInt(u16),
                .ws_xpixel = std.math.cast(u16, screen_size.width) orelse std.math.maxInt(u16),
                .ws_ypixel = std.math.cast(u16, screen_size.height) orelse std.math.maxInt(u16),
            });
        }
    }

    pub fn getProcessInfo(
        self: *Adopt,
        comptime info: ProcessInfo,
    ) ?ProcessInfo.Type(info) {
        if (comptime builtin.os.tag == .windows) return null;
        return self.pty.getProcessInfo(info);
    }
};

/// Termio thread data. See termio.ThreadData for docs.
pub const ThreadData = union(Kind) {
    exec: termio.Exec.ThreadData,
    adopt: termio.Exec.ThreadData,

    pub fn deinit(self: *ThreadData, alloc: Allocator) void {
        switch (self.*) {
            .exec => |*exec| exec.deinit(alloc),
            .adopt => |*adopt| adopt.deinit(alloc),
        }
    }

    pub fn changeConfig(self: *ThreadData, config: *termio.DerivedConfig) void {
        _ = self;
        _ = config;
    }
};

fn skipAdoptTest() error{SkipZigTest}!void {
    switch (builtin.os.tag) {
        .windows, .ios => return error.SkipZigTest,
        else => {},
    }
}

const adopt_test_size: @import("../pty.zig").winsize = .{
    .ws_row = 24,
    .ws_col = 80,
    .ws_xpixel = 0,
    .ws_ypixel = 0,
};

test "Adopt init wraps the external master and has no slave" {
    const testing = std.testing;
    try skipAdoptTest();

    const opened = try Pty.open(adopt_test_size);
    defer _ = std.posix.system.close(opened.slave);

    var adopt = Adopt.init(.{ .master_fd = opened.master });
    defer adopt.deinit();

    try testing.expectEqual(opened.master, adopt.master_fd);
    try testing.expectEqual(opened.master, adopt.pty.master);
    try testing.expectEqual(@as(Pty.Fd, -1), adopt.pty.slave);
    try testing.expect(adopt.pty.tty_name == null);
}

test "Adopt resize sets the pty window size" {
    const testing = std.testing;
    try skipAdoptTest();

    const opened = try Pty.open(adopt_test_size);
    defer _ = std.posix.system.close(opened.slave);

    var adopt = Adopt.init(.{ .master_fd = opened.master });
    defer adopt.deinit();

    try adopt.resize(
        .{ .columns = 120, .rows = 40 },
        .{ .width = 960, .height = 800 },
    );

    // Read back through the original Pty handle which shares the fd.
    const ws = try opened.getSize();
    try testing.expectEqual(@as(u16, 40), ws.ws_row);
    try testing.expectEqual(@as(u16, 120), ws.ws_col);
    try testing.expectEqual(@as(u16, 960), ws.ws_xpixel);
    try testing.expectEqual(@as(u16, 800), ws.ws_ypixel);
}

test "Adopt resize clamps oversized pixel dimensions to u16 max" {
    const testing = std.testing;
    try skipAdoptTest();

    const opened = try Pty.open(adopt_test_size);
    defer _ = std.posix.system.close(opened.slave);

    var adopt = Adopt.init(.{ .master_fd = opened.master });
    defer adopt.deinit();

    try adopt.resize(
        .{ .columns = 10, .rows = 5 },
        .{ .width = std.math.maxInt(u32), .height = @as(u32, std.math.maxInt(u16)) + 1 },
    );

    const ws = try opened.getSize();
    try testing.expectEqual(@as(u16, 5), ws.ws_row);
    try testing.expectEqual(@as(u16, 10), ws.ws_col);
    try testing.expectEqual(@as(u16, std.math.maxInt(u16)), ws.ws_xpixel);
    try testing.expectEqual(@as(u16, std.math.maxInt(u16)), ws.ws_ypixel);
}

test "Adopt resize on an invalid fd returns an error" {
    const testing = std.testing;
    try skipAdoptTest();

    var adopt: Adopt = .{
        .master_fd = -1,
        .pty = .{ .master = -1, .slave = -1 },
    };
    try testing.expectError(
        error.IoctlFailed,
        adopt.resize(.{ .columns = 80, .rows = 24 }, .{ .width = 1, .height = 1 }),
    );
}

test "Adopt initTerminal applies the terminal size to the pty" {
    const testing = std.testing;
    try skipAdoptTest();

    const opened = try Pty.open(adopt_test_size);
    defer _ = std.posix.system.close(opened.slave);

    var adopt = Adopt.init(.{ .master_fd = opened.master });
    defer adopt.deinit();

    var t: terminal.Terminal = try .init(testing.io, testing.allocator, .{ .cols = 100, .rows = 30 });
    defer t.deinit(testing.allocator);
    t.width_px = 1000;
    t.height_px = 600;

    adopt.initTerminal(&t);

    const ws = try opened.getSize();
    try testing.expectEqual(@as(u16, 30), ws.ws_row);
    try testing.expectEqual(@as(u16, 100), ws.ws_col);
    try testing.expectEqual(@as(u16, 1000), ws.ws_xpixel);
    try testing.expectEqual(@as(u16, 600), ws.ws_ypixel);
}

test "Adopt initTerminal swallows resize errors" {
    const testing = std.testing;
    try skipAdoptTest();

    var adopt: Adopt = .{
        .master_fd = -1,
        .pty = .{ .master = -1, .slave = -1 },
    };

    var t: terminal.Terminal = try .init(testing.io, testing.allocator, .{ .cols = 80, .rows = 24 });
    defer t.deinit(testing.allocator);

    // Must only log a warning, not propagate or crash.
    adopt.initTerminal(&t);
}

test "Adopt getProcessInfo tty_name resolves the adopted master" {
    const testing = std.testing;
    switch (builtin.os.tag) {
        .linux, .macos => {},
        else => return error.SkipZigTest,
    }

    const opened = try Pty.open(adopt_test_size);
    defer _ = std.posix.system.close(opened.slave);

    var adopt = Adopt.init(.{ .master_fd = opened.master });
    defer adopt.deinit();

    const name = adopt.getProcessInfo(.tty_name) orelse return error.TestUnexpectedResult;
    try testing.expect(std.mem.startsWith(u8, name, "/dev/"));
}

test "Adopt backend union dispatches resize to the adopt variant" {
    const testing = std.testing;
    try skipAdoptTest();

    const opened = try Pty.open(adopt_test_size);
    defer _ = std.posix.system.close(opened.slave);

    var be: Backend = .{ .adopt = Adopt.init(.{ .master_fd = opened.master }) };
    defer be.deinit();

    try be.resize(
        .{ .columns = 70, .rows = 20 },
        .{ .width = 700, .height = 400 },
    );
    const ws = try opened.getSize();
    try testing.expectEqual(@as(u16, 20), ws.ws_row);
    try testing.expectEqual(@as(u16, 70), ws.ws_col);
}

test "Adopt restartSubprocess is a no-op and does not touch exec" {
    // The `none` runtime's App has no `wakeup`, which the exec restart path needs to compile.
    if (comptime @import("../build_config.zig").app_runtime == .none) return error.SkipZigTest;
    const testing = std.testing;
    try skipAdoptTest();

    const opened = try Pty.open(adopt_test_size);
    defer _ = std.posix.system.close(opened.slave);

    var be: Backend = .{ .adopt = Adopt.init(.{ .master_fd = opened.master }) };
    defer be.deinit();

    // io and td are never dereferenced for the adopt variant.
    try be.restartSubprocess(testing.allocator, undefined, undefined);
    try testing.expect(be == .adopt);
}
