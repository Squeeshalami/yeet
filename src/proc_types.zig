const std = @import("std");

pub const ProcessState = enum {
    running,
    sleeping,
    idle,
    blocked,
    stopped,
    zombie,
    unknown,

    pub fn fromStatusCode(code: u8) ProcessState {
        return switch (code) {
            'R' => .running,
            'S' => .sleeping,
            'I' => .idle,
            'D' => .blocked,
            'T', 't' => .stopped,
            'Z' => .zombie,
            else => .unknown,
        };
    }

    pub fn label(self: ProcessState) []const u8 {
        return switch (self) {
            .running => "running",
            .sleeping => "sleeping",
            .idle => "idle",
            .blocked => "blocked",
            .stopped => "stopped",
            .zombie => "zombie",
            .unknown => "unknown",
        };
    }

    pub fn notabilityRank(self: ProcessState) ?u8 {
        return switch (self) {
            .blocked => 4,
            .zombie => 3,
            .stopped => 2,
            .unknown => 1,
            .running, .sleeping, .idle => null,
        };
    }
};

pub const Process = struct {
    pid: u32,
    ppid: u32,
    name: []const u8,
    rss_kib: u64 = 0,
    state: ?ProcessState = null,
    is_helper: bool,
    flatpak_app_id: ?[]const u8 = null,
};

pub const Match = struct {
    process: Process,
    score: u8,
};

pub const TargetKind = union(enum) {
    process_tree,
    flatpak_app: []const u8,
};

pub const DisplayTarget = struct {
    match: Match,
    kind: TargetKind,
    process_count: usize,
    memory_kib: u64,
    notable_state: ?ProcessState = null,
};

pub fn targetKindForProcess(process: Process) TargetKind {
    if (process.flatpak_app_id) |app_id| {
        return .{ .flatpak_app = app_id };
    }

    return .process_tree;
}

pub fn matchLessThan(_: void, a: Match, b: Match) bool {
    if (a.score != b.score) {
        return a.score > b.score;
    }

    if (a.process.name.len != b.process.name.len) {
        return a.process.name.len < b.process.name.len;
    }

    return a.process.pid < b.process.pid;
}

pub fn printMemoryUsage(writer: *std.Io.Writer, kib: u64) !void {
    const mib = 1024;
    const gib = 1024 * mib;

    if (kib >= gib) {
        try printScaledMemory(writer, kib, gib, "GiB");
    } else if (kib >= mib) {
        try printScaledMemory(writer, kib, mib, "MiB");
    } else {
        try writer.print("{} KiB", .{kib});
    }
}

fn printScaledMemory(writer: *std.Io.Writer, kib: u64, unit_kib: u64, unit_name: []const u8) !void {
    var whole = kib / unit_kib;
    var decimal = ((kib % unit_kib) * 10 + unit_kib / 2) / unit_kib;

    if (decimal == 10) {
        whole += 1;
        decimal = 0;
    }

    try writer.print("{}.{} {s}", .{ whole, decimal, unit_name });
}

test printMemoryUsage {
    var buffer: [32]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);

    try printMemoryUsage(&writer, 512);
    try std.testing.expectEqualStrings("512 KiB", writer.buffered());

    writer = .fixed(&buffer);
    try printMemoryUsage(&writer, 1536);
    try std.testing.expectEqualStrings("1.5 MiB", writer.buffered());

    writer = .fixed(&buffer);
    try printMemoryUsage(&writer, 1024 * 1024 + 512 * 1024);
    try std.testing.expectEqualStrings("1.5 GiB", writer.buffered());
}

test ProcessState {
    try std.testing.expectEqual(.running, ProcessState.fromStatusCode('R'));
    try std.testing.expectEqual(.sleeping, ProcessState.fromStatusCode('S'));
    try std.testing.expectEqual(.idle, ProcessState.fromStatusCode('I'));
    try std.testing.expectEqual(.blocked, ProcessState.fromStatusCode('D'));
    try std.testing.expectEqual(.stopped, ProcessState.fromStatusCode('T'));
    try std.testing.expectEqual(.stopped, ProcessState.fromStatusCode('t'));
    try std.testing.expectEqual(.zombie, ProcessState.fromStatusCode('Z'));
    try std.testing.expectEqual(.unknown, ProcessState.fromStatusCode('X'));

    try std.testing.expectEqualStrings("running", ProcessState.running.label());
    try std.testing.expectEqualStrings("blocked", ProcessState.blocked.label());
    try std.testing.expect(ProcessState.running.notabilityRank() == null);
    try std.testing.expectEqual(4, ProcessState.blocked.notabilityRank().?);
}
