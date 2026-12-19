const builtin = @import("builtin");

/// Base application ID
pub const base_application_id = "org.tunaos.blueshell";

/// GTK application ID
pub const application_id = switch (builtin.mode) {
    .debug, .safe => base_application_id ++ "-debug",
    .fast, .small => base_application_id,
};

pub const resource_path = "/org/tunaos/blueshell";

/// GTK object path
pub const object_path = switch (builtin.mode) {
    .debug, .safe => resource_path ++ "_debug",
    .fast, .small => resource_path,
};

test "info: blueshell application id and object path" {
    const testing = @import("std").testing;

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
