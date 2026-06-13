const std = @import("std");

pub const Score = struct {
    pub const exact: u8 = 100;
    pub const prefix: u8 = 80;
    pub const substring: u8 = 60;
    pub const subsequence: u8 = 30;
    pub const none: u8 = 0;
};

const helper_name_parts = [_][]const u8{
    "crashpad",
    "helper",
    "zygote",
    "renderer",
    "gpu-process",
};

pub fn scoreName(name: []const u8, query: []const u8) u8 {
    if (std.ascii.eqlIgnoreCase(name, query)) {
        return Score.exact;
    }

    if (std.ascii.startsWithIgnoreCase(name, query)) {
        return Score.prefix;
    }

    if (std.ascii.indexOfIgnoreCase(name, query) != null) {
        return Score.substring;
    }

    if (query.len > 0 and isSubsequenceIgnoreCase(name, query) and firstMatchIndexIgnoreCase(name, query[0]) == 0) {
        return Score.subsequence;
    }

    return Score.none;
}

pub fn scoreProcess(name: []const u8, flatpak_app_id: ?[]const u8, query: []const u8) u8 {
    var best = scoreName(name, query);

    if (flatpak_app_id) |app_id| {
        best = @max(best, scoreName(app_id, query));
        best = @max(best, scoreName(flatpakDisplayName(app_id), query));
    }

    return best;
}

pub fn flatpakDisplayName(app_id: []const u8) []const u8 {
    var last_part = app_id;
    var parts = std.mem.splitScalar(u8, app_id, '.');

    while (parts.next()) |part| {
        if (part.len > 0) {
            last_part = part;
        }
    }

    return last_part;
}

pub fn isHelperProcess(name: []const u8) bool {
    for (helper_name_parts) |part| {
        if (std.ascii.indexOfIgnoreCase(name, part) != null) {
            return true;
        }
    }

    return false;
}

fn isSubsequenceIgnoreCase(name: []const u8, query: []const u8) bool {
    if (query.len == 0) return false;

    var query_index: usize = 0;

    for (name) |name_char| {
        if (query_index >= query.len) break;

        const a = std.ascii.toLower(name_char);
        const b = std.ascii.toLower(query[query_index]);

        if (a == b) {
            query_index += 1;
        }
    }

    return query_index == query.len;
}

fn firstMatchIndexIgnoreCase(name: []const u8, needle: u8) usize {
    const lowered_needle = std.ascii.toLower(needle);

    for (name, 0..) |char, index| {
        if (std.ascii.toLower(char) == lowered_needle) {
            return index;
        }
    }

    return std.math.maxInt(usize);
}

test scoreName {
    try std.testing.expectEqual(Score.exact, scoreName("firefox", "Firefox"));
    try std.testing.expectEqual(Score.prefix, scoreName("firefox", "fire"));
    try std.testing.expectEqual(Score.substring, scoreName("firefox", "fox"));
    try std.testing.expectEqual(Score.subsequence, scoreName("firefox", "ffx"));
    try std.testing.expectEqual(Score.none, scoreName("firefox", "chrome"));
}

test scoreProcess {
    try std.testing.expectEqual(
        Score.exact,
        scoreProcess("com.discordapp.", "com.discordapp.Discord", "discord"),
    );
    try std.testing.expectEqual(
        Score.substring,
        scoreProcess("com.discordapp.", "com.discordapp.Discord", "discordapp"),
    );
}

test flatpakDisplayName {
    try std.testing.expectEqualStrings("Discord", flatpakDisplayName("com.discordapp.Discord"));
    try std.testing.expectEqualStrings("app", flatpakDisplayName("app"));
}

test isHelperProcess {
    try std.testing.expect(isHelperProcess("chrome_crashpad_handler"));
    try std.testing.expect(isHelperProcess("Web Content Helper"));
    try std.testing.expect(!isHelperProcess("firefox"));
}
