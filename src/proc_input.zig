const std = @import("std");

const escape_byte = 0x1b;

pub fn readSelectionInput(
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    buf: []u8,
) !?[]const u8 {
    const stdin_file = std.Io.File.stdin();
    const original_termios = std.posix.tcgetattr(stdin_file.handle) catch |err| switch (err) {
        error.NotATerminal => return readLine(reader, buf),
        else => |e| return e,
    };

    var raw_termios = original_termios;
    raw_termios.lflag.ICANON = false;
    raw_termios.lflag.ECHO = false;
    raw_termios.cc[@intFromEnum(std.os.linux.V.MIN)] = 1;
    raw_termios.cc[@intFromEnum(std.os.linux.V.TIME)] = 0;

    try std.posix.tcsetattr(stdin_file.handle, .NOW, raw_termios);
    const result = readSelectionKeyInput(reader, writer, buf);
    try std.posix.tcsetattr(stdin_file.handle, .NOW, original_termios);
    return result;
}

pub fn readLine(reader: *std.Io.Reader, buf: []u8) !?[]const u8 {
    var len: usize = 0;

    while (len < buf.len) {
        const byte = reader.takeByte() catch |err| switch (err) {
            error.EndOfStream => {
                if (len == 0) return null;
                break;
            },
            else => |e| return e,
        };

        if (byte == '\n') break;

        buf[len] = byte;
        len += 1;
    }

    if (len == buf.len) return error.InputTooLong;
    return buf[0..len];
}

fn readSelectionKeyInput(
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    buf: []u8,
) !?[]const u8 {
    var len: usize = 0;

    while (len < buf.len) {
        const byte = reader.takeByte() catch |err| switch (err) {
            error.EndOfStream => {
                if (len == 0) return null;
                break;
            },
            else => |e| return e,
        };

        switch (byte) {
            '\n', '\r' => {
                try writer.print("\n", .{});
                return buf[0..len];
            },
            escape_byte => {
                try writer.print("\n", .{});
                return "\x1b";
            },
            8, 127 => {
                if (len > 0) {
                    len -= 1;
                    try writer.print("\x08 \x08", .{});
                    try writer.flush();
                }
            },
            else => {
                if (std.ascii.isPrint(byte)) {
                    buf[len] = byte;
                    len += 1;
                    try writer.print("{c}", .{byte});
                    try writer.flush();
                }
            },
        }
    }

    if (len == buf.len) return error.InputTooLong;
    return buf[0..len];
}

test readLine {
    var reader = std.Io.Reader.fixed("one\ntwo");
    var buf: [8]u8 = undefined;

    try std.testing.expectEqualStrings("one", (try readLine(&reader, &buf)).?);
    try std.testing.expectEqualStrings("two", (try readLine(&reader, &buf)).?);
    try std.testing.expect((try readLine(&reader, &buf)) == null);
}

test "readLine rejects lines that fill the buffer" {
    var reader = std.Io.Reader.fixed("abcd");
    var buf: [4]u8 = undefined;

    try std.testing.expectError(error.InputTooLong, readLine(&reader, &buf));
}

test readSelectionKeyInput {
    var input_buf: [8]u8 = undefined;
    var output_buf: [32]u8 = undefined;

    var submit_reader = std.Io.Reader.fixed("12\n");
    var output_writer: std.Io.Writer = .fixed(&output_buf);
    try std.testing.expectEqualStrings(
        "12",
        (try readSelectionKeyInput(&submit_reader, &output_writer, &input_buf)).?,
    );
    try std.testing.expectEqualStrings("12\n", output_writer.buffered());

    var escape_reader = std.Io.Reader.fixed("\x1b");
    output_writer = .fixed(&output_buf);
    try std.testing.expectEqualStrings(
        "\x1b",
        (try readSelectionKeyInput(&escape_reader, &output_writer, &input_buf)).?,
    );
    try std.testing.expectEqualStrings("\n", output_writer.buffered());

    var backspace_reader = std.Io.Reader.fixed("12\x7f3\r");
    output_writer = .fixed(&output_buf);
    try std.testing.expectEqualStrings(
        "13",
        (try readSelectionKeyInput(&backspace_reader, &output_writer, &input_buf)).?,
    );

    var eof_reader = std.Io.Reader.fixed("");
    output_writer = .fixed(&output_buf);
    try std.testing.expect((try readSelectionKeyInput(&eof_reader, &output_writer, &input_buf)) == null);

    var long_reader = std.Io.Reader.fixed("1234");
    var short_buf: [4]u8 = undefined;
    output_writer = .fixed(&output_buf);
    try std.testing.expectError(
        error.InputTooLong,
        readSelectionKeyInput(&long_reader, &output_writer, &short_buf),
    );
}
