const std = @import("std");

pub const path_buffer_len = 256;
pub const name_buffer_len = 256;
const status_buffer_len = 4096;
const flatpak_info_buffer_len = 8192;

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

pub fn readParentPid(io: std.Io, path: []const u8) !u32 {
    var buf: [status_buffer_len]u8 = undefined;

    const contents = try std.Io.Dir.readFile(
        std.Io.Dir.cwd(),
        io,
        path,
        &buf,
    );

    return try parseParentPid(contents);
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

fn parseParentPid(contents: []const u8) !u32 {
    var lines = std.mem.tokenizeScalar(u8, contents, '\n');

    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "PPid:")) {
            const raw_value = std.mem.trim(u8, line["PPid:".len..], " \t");
            return try std.fmt.parseInt(u32, raw_value, 10);
        }
    }

    return 0;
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

test parseParentPid {
    const status =
        \\Name:   bash
        \\State:  S (sleeping)
        \\PPid:   1234
        \\Uid:    1000
    ;

    try std.testing.expectEqual(1234, try parseParentPid(status));
    try std.testing.expectEqual(0, try parseParentPid("Name:\tbash\n"));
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
