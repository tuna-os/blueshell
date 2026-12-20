const std = @import("std");
const builtin = @import("builtin");
const options = @import("build_options");

/// Base application ID
pub const base_application_id = std.fmt.comptimePrint(
    "{s}",
    .{options.app_id},
);

/// GTK application ID
pub const application_id = applicationId(base_application_id, builtin.mode);

pub const resource_path = resourcePath(base_application_id);

/// GTK object path
pub const object_path = objectPath(base_application_id, builtin.mode);

/// Derives the build-mode GTK application ID from `base`.
pub fn applicationId(
    comptime base: []const u8,
    comptime mode: @TypeOf(builtin.mode),
) [:0]const u8 {
    return switch (mode) {
        .debug, .safe => std.fmt.comptimePrint("{s}-debug", .{base}),
        .fast, .small => std.fmt.comptimePrint("{s}", .{base}),
    };
}

/// Converts a reverse-DNS application ID into a D-Bus / GResource object path.
pub fn resourcePath(comptime id: []const u8) *const [id.len + 1:0]u8 {
    comptime {
        var mapped: [id.len]u8 = undefined;
        for (id, 0..) |c, i| {
            mapped[i] = switch (c) {
                '.' => '/',
                '-' => '_',
                else => c,
            };
        }
        const s: []const u8 = &mapped;
        return std.fmt.comptimePrint("/{s}", .{s});
    }
}

/// Derives the build-mode D-Bus object path from `base`.
pub fn objectPath(
    comptime base: []const u8,
    comptime mode: @TypeOf(builtin.mode),
) [:0]const u8 {
    return switch (mode) {
        .debug, .safe => std.fmt.comptimePrint("{s}_debug", .{resourcePath(base)}),
        .fast, .small => resourcePath(base),
    };
}

test "info: blueshell application id and object path" {
    const testing = std.testing;

    try testing.expectEqualStrings("org.tunaos.blueshell", base_application_id);
    try testing.expectEqualStrings("/org/tunaos/blueshell", resource_path);
    switch (builtin.mode) {
        .debug, .safe => {
            try testing.expectEqualStrings("org.tunaos.blueshell-debug", application_id);
            try testing.expectEqualStrings("/org/tunaos/blueshell_debug", object_path);
        },
        .fast, .small => {
            try testing.expectEqualStrings("org.tunaos.blueshell", application_id);
            try testing.expectEqualStrings("/org/tunaos/blueshell", object_path);
        },
    }
}

test "info: derives upstream ghostty and hyphenated ids from app-id option" {
    const testing = std.testing;

    try testing.expectEqualStrings("com.mitchellh.ghostty", comptime applicationId("com.mitchellh.ghostty", .fast));
    try testing.expectEqualStrings("com.mitchellh.ghostty-debug", comptime applicationId("com.mitchellh.ghostty", .debug));
    try testing.expectEqualStrings("/com/mitchellh/ghostty", comptime resourcePath("com.mitchellh.ghostty"));
    try testing.expectEqualStrings("/com/mitchellh/ghostty", comptime objectPath("com.mitchellh.ghostty", .fast));
    try testing.expectEqualStrings("/com/mitchellh/ghostty_debug", comptime objectPath("com.mitchellh.ghostty", .debug));

    try testing.expectEqualStrings("/org/example/my_app", comptime resourcePath("org.example.my-app"));
    try testing.expectEqualStrings("/org/example/my_app_debug", comptime objectPath("org.example.my-app", .debug));
}
