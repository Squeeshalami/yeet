const std = @import("std");
const types = @import("proc_types.zig");

pub const path_buffer_len = 256;
pub const name_buffer_len = 256;
const status_buffer_len = 4096;
const flatpak_info_buffer_len = 8192;

pub const ProcessStatus = struct {
    ppid: u32 = 0,
    rss_kib: u64 = 0,
    state: ?types.ProcessState = null,
};

pub fn commPath(buf: []u8, pid: u32) ![]const u8 {
    return try std.fmt.bufPrint(buf, "/proc/{}/comm", .{pid});
}

pub fn statusPath(buf: []u8, pid: u32) ![]const u8 {
    return try std.fmt.bufPrint(buf, "/proc/{}/status", .{pid});
}

pub fn flatpakInfoPath(buf: []u8, pid: u32) ![]const u8 {
    return try std.fmt.bufPrint(buf, "/proc/{}/root/.flatpak-info", .{pid});
}

pub fn readProcessName(io: std.Io, path: []const u8, buf: []u8) ![]const u8 {
    const cwd = std.Io.Dir.cwd();

    var file = try cwd.openFile(io, path, .{
        .mode = .read_only,
    });
    defer file.close(io);

    var reader_buf: [name_buffer_len]u8 = undefined;
    var file_reader = file.reader(io, &reader_buf);
    const reader = &file_reader.interface;

    const raw_name = try reader.takeDelimiterExclusive('\n');

    if (raw_name.len > buf.len) return error.NameTooLong;

    @memcpy(buf[0..raw_name.len], raw_name);

    return buf[0..raw_name.len];
}

pub fn readProcessStatus(io: std.Io, path: []const u8) !ProcessStatus {
    var buf: [status_buffer_len]u8 = undefined;

    const contents = try std.Io.Dir.readFile(
        std.Io.Dir.cwd(),
        io,
        path,
        &buf,
    );

    return try parseProcessStatus(contents);
}

pub fn readFlatpakAppId(io: std.Io, path: []const u8, buf: []u8) !?[]const u8 {
    var file_buf: [flatpak_info_buffer_len]u8 = undefined;

    const contents = try std.Io.Dir.readFile(
        std.Io.Dir.cwd(),
        io,
        path,
        &file_buf,
    );

    const app_id = parseFlatpakAppId(contents) orelse return null;
    if (app_id.len > buf.len) return error.NameTooLong;

    @memcpy(buf[0..app_id.len], app_id);

    return buf[0..app_id.len];
}

fn parseProcessStatus(contents: []const u8) !ProcessStatus {
    var status: ProcessStatus = .{};
    var lines = std.mem.tokenizeScalar(u8, contents, '\n');

    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "PPid:")) {
            const raw_value = std.mem.trim(u8, line["PPid:".len..], " \t");
            status.ppid = try std.fmt.parseInt(u32, raw_value, 10);
            continue;
        }

        if (std.mem.startsWith(u8, line, "VmRSS:")) {
            status.rss_kib = try parseStatusMemoryKib(line["VmRSS:".len..]);
            continue;
        }

        if (std.mem.startsWith(u8, line, "State:")) {
            status.state = parseProcessState(line["State:".len..]);
        }
    }

    return status;
}

fn parseProcessState(raw_value: []const u8) types.ProcessState {
    const trimmed = std.mem.trim(u8, raw_value, " \t");
    if (trimmed.len == 0) return .unknown;

    return types.ProcessState.fromStatusCode(trimmed[0]);
}

fn parseStatusMemoryKib(raw_value: []const u8) !u64 {
    const trimmed = std.mem.trim(u8, raw_value, " \t");
    const value_end = std.mem.indexOfAny(u8, trimmed, " \t") orelse trimmed.len;

    if (value_end == 0) return error.InvalidCharacter;

    return try std.fmt.parseInt(u64, trimmed[0..value_end], 10);
}

fn parseFlatpakAppId(contents: []const u8) ?[]const u8 {
    var in_application_section = false;
    var lines = std.mem.tokenizeScalar(u8, contents, '\n');

    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') {
            continue;
        }

        if (line[0] == '[' and line[line.len - 1] == ']') {
            in_application_section = std.mem.eql(u8, line, "[Application]");
            continue;
        }

        if (!in_application_section) {
            continue;
        }

        if (std.mem.startsWith(u8, line, "name=")) {
            const value = std.mem.trim(u8, line["name=".len..], " \t\r");
            if (value.len == 0) return null;
            return value;
        }
    }

    return null;
}

test parseProcessStatus {
    const status =
        \\Name:   bash
        \\State:  S (sleeping)
        \\PPid:   1234
        \\VmRSS:     2048 kB
        \\Uid:    1000
    ;

    const parsed = try parseProcessStatus(status);
    try std.testing.expectEqual(1234, parsed.ppid);
    try std.testing.expectEqual(2048, parsed.rss_kib);
    try std.testing.expectEqual(.sleeping, parsed.state.?);

    const minimal = try parseProcessStatus("Name:\tbash\n");
    try std.testing.expectEqual(0, minimal.ppid);
    try std.testing.expectEqual(0, minimal.rss_kib);
    try std.testing.expect(minimal.state == null);
    try std.testing.expectEqual(.blocked, (try parseProcessStatus("State:\tD (disk sleep)\n")).state.?);
    try std.testing.expectEqual(.unknown, (try parseProcessStatus("State:\tX (new state)\n")).state.?);
}

test parseFlatpakAppId {
    const info =
        \\[Instance]
        \\instance-id=123
        \\
        \\[Application]
        \\name=com.discordapp.Discord
        \\runtime=runtime/org.freedesktop.Platform/x86_64/24.08
    ;

    try std.testing.expectEqualStrings("com.discordapp.Discord", parseFlatpakAppId(info).?);
    try std.testing.expect(parseFlatpakAppId("[Application]\nname=\n") == null);
    try std.testing.expect(parseFlatpakAppId("[Instance]\nname=com.example.Nope\n") == null);
}
