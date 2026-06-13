const std = @import("std");
const Io = std.Io;
const proc = @import("proc.zig");

const Options = struct {
    query: []const u8,
    show_all: bool,
    force: bool,
};

const ParseResult = union(enum) {
    run: Options,
    help,
    missing_query,
    unexpected_arg: []const u8,
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const io = init.io;

    var stdout_buffer: [1024]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    const stdout = &stdout_file_writer.interface;
    defer stdout.flush() catch {};

    const options = switch (parseArgs(args)) {
        .run => |options| options,
        .help, .missing_query => {
            try printUsage(stdout);
            return;
        },
        .unexpected_arg => |arg| {
            try stdout.print("Unexpected argument: {s}\n", .{arg});
            try printUsage(stdout);
            return;
        },
    };

    try stdout.print("Search: {s}\n\n", .{options.query});
    try proc.listProcesses(io, stdout, arena, options.query, options.show_all, options.force);
}

fn parseArgs(args: []const []const u8) ParseResult {
    var show_all = false;
    var force = false;
    var maybe_query: ?[]const u8 = null;

    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--all") or std.mem.eql(u8, arg, "-a")) {
            show_all = true;
            continue;
        }

        if (std.mem.eql(u8, arg, "--force") or std.mem.eql(u8, arg, "-f")) {
            force = true;
            continue;
        }

        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            return .help;
        }

        if (maybe_query == null) {
            maybe_query = arg;
            continue;
        }

        return .{ .unexpected_arg = arg };
    }

    const query = maybe_query orelse {
        return .missing_query;
    };

    return .{
        .run = .{
            .query = query,
            .show_all = show_all,
            .force = force,
        },
    };
}

fn printUsage(writer: *Io.Writer) !void {
    try writer.print(
        \\Usage:
        \\  yeet [options] <process-name>
        \\
        \\Options:
        \\  -a, --all      Show all top-level matches, including helper processes
        \\  -f, --force    Send SIGKILL instead of SIGTERM
        \\  -h, --help     Show this help message
        \\
    , .{});
}

test parseArgs {
    const args = [_][]const u8{ "yeet", "-a", "--force", "firefox" };

    const result = parseArgs(&args);

    try std.testing.expectEqual(.run, std.meta.activeTag(result));
    try std.testing.expectEqualStrings("firefox", result.run.query);
    try std.testing.expect(result.run.show_all);
    try std.testing.expect(result.run.force);
}

test "parseArgs reports help and unexpected arguments" {
    const help_args = [_][]const u8{ "yeet", "--help" };
    try std.testing.expectEqual(.help, std.meta.activeTag(parseArgs(&help_args)));

    const unexpected_args = [_][]const u8{ "yeet", "firefox", "extra" };
    const result = parseArgs(&unexpected_args);

    try std.testing.expectEqual(.unexpected_arg, std.meta.activeTag(result));
    try std.testing.expectEqualStrings("extra", result.unexpected_arg);
}
