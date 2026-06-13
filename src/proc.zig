const std = @import("std");
const fs = @import("proc_fs.zig");
const matcher = @import("proc_match.zig");
const tree = @import("proc_tree.zig");
const types = @import("proc_types.zig");

const Process = types.Process;
const Match = types.Match;
const DisplayTarget = types.DisplayTarget;

const max_display_targets = 10;
const stdin_buffer_len = 1024;

const SignalSummary = struct {
    sent: usize,
    failed: usize,
};

const Selection = union(enum) {
    selected: usize,
    cancelled,
    invalid: []const u8,
    out_of_range: usize,
};

const Confirmation = enum {
    confirmed,
    cancelled,
};

pub fn listProcesses(
    io: std.Io,
    writer: *std.Io.Writer,
    allocator: std.mem.Allocator,
    query: []const u8,
    show_all: bool,
    force: bool,
) !void {
    var processes = try scanProcesses(io, allocator);
    defer freeProcesses(allocator, &processes);

    var matches = try collectMatches(allocator, processes.items, query);
    defer matches.deinit(allocator);

    std.mem.sort(Match, matches.items, {}, types.matchLessThan);

    var process_tree = try tree.ProcessTree.init(allocator, processes.items, matches.items);
    defer process_tree.deinit();

    var visible_targets = try process_tree.collectVisibleTargets(
        allocator,
        show_all,
        @min(matches.items.len, max_display_targets),
    );
    defer visible_targets.deinit(allocator);

    try printTargetList(writer, visible_targets.items);
    try printSummary(writer, matches.items.len, visible_targets.items.len);

    var stdin_reader_buffer: [stdin_buffer_len]u8 = undefined;
    var stdin_file_reader: std.Io.File.Reader = .init(.stdin(), io, &stdin_reader_buffer);
    const stdin = &stdin_file_reader.interface;

    try promptForSelection(io, allocator, stdin, writer, visible_targets.items, &process_tree, force);
}

fn scanProcesses(
    io: std.Io,
    allocator: std.mem.Allocator,
) !std.ArrayList(Process) {
    var processes: std.ArrayList(Process) = .empty;
    errdefer freeProcesses(allocator, &processes);

    var proc_dir = try std.Io.Dir.openDirAbsolute(io, "/proc", .{
        .iterate = true,
    });
    defer proc_dir.close(io);

    var iter = proc_dir.iterate();

    while (try iter.next(io)) |entry| {
        if (entry.kind != .directory) continue;

        const pid = std.fmt.parseInt(u32, entry.name, 10) catch continue;
        try appendProcess(io, allocator, &processes, pid);
    }

    return processes;
}

fn appendProcess(
    io: std.Io,
    allocator: std.mem.Allocator,
    processes: *std.ArrayList(Process),
    pid: u32,
) !void {
    var comm_path_buf: [fs.path_buffer_len]u8 = undefined;
    const comm_path = try fs.commPath(&comm_path_buf, pid);

    var name_buf: [fs.name_buffer_len]u8 = undefined;
    const name = fs.readProcessName(io, comm_path, &name_buf) catch return;

    var status_path_buf: [fs.path_buffer_len]u8 = undefined;
    const status_path = try fs.statusPath(&status_path_buf, pid);
    const ppid = fs.readParentPid(io, status_path) catch 0;

    const owned_name = try allocator.dupe(u8, name);
    errdefer allocator.free(owned_name);

    const owned_flatpak_app_id = try readOwnedFlatpakAppId(io, allocator, pid);
    errdefer {
        if (owned_flatpak_app_id) |app_id| {
            allocator.free(app_id);
        }
    }

    try processes.append(allocator, .{
        .pid = pid,
        .ppid = ppid,
        .name = owned_name,
        .is_helper = matcher.isHelperProcess(name),
        .flatpak_app_id = owned_flatpak_app_id,
    });
}

fn readOwnedFlatpakAppId(
    io: std.Io,
    allocator: std.mem.Allocator,
    pid: u32,
) !?[]const u8 {
    var path_buf: [fs.path_buffer_len]u8 = undefined;
    const path = try fs.flatpakInfoPath(&path_buf, pid);

    var app_id_buf: [fs.name_buffer_len]u8 = undefined;
    const app_id = fs.readFlatpakAppId(io, path, &app_id_buf) catch return null;

    return try allocator.dupe(u8, app_id orelse return null);
}

fn collectMatches(
    allocator: std.mem.Allocator,
    processes: []const Process,
    query: []const u8,
) !std.ArrayList(Match) {
    var matches: std.ArrayList(Match) = .empty;
    errdefer matches.deinit(allocator);

    for (processes) |process| {
        const score = matcher.scoreProcess(process.name, process.flatpak_app_id, query);
        if (score == matcher.Score.none) {
            continue;
        }

        try matches.append(allocator, .{
            .process = process,
            .score = score,
        });
    }

    return matches;
}

fn freeProcesses(
    allocator: std.mem.Allocator,
    processes: *std.ArrayList(Process),
) void {
    for (processes.items) |process| {
        allocator.free(process.name);
        if (process.flatpak_app_id) |app_id| {
            allocator.free(app_id);
        }
    }

    processes.deinit(allocator);
}

fn printTargetList(
    writer: *std.Io.Writer,
    visible_targets: []const DisplayTarget,
) !void {
    for (visible_targets, 1..) |target, index| {
        const match = target.match;
        const process = match.process;

        switch (target.kind) {
            .flatpak_app => |app_id| {
                try writer.print(
                    "{d}. {s}  app={s}  pid={}  sandbox={}  score={}\n",
                    .{
                        index,
                        matcher.flatpakDisplayName(app_id),
                        app_id,
                        process.pid,
                        target.process_count,
                        match.score,
                    },
                );
            },
            .process_tree => {
                try writer.print(
                    "{d}. {s}  pid={}  tree={}  score={}\n",
                    .{ index, process.name, process.pid, target.process_count, match.score },
                );
            },
        }
    }
}

fn printSummary(
    writer: *std.Io.Writer,
    matches: usize,
    shown: usize,
) !void {
    if (matches == 0) {
        try writer.print("No matches.\n", .{});
    } else if (shown < matches) {
        try writer.print(
            "\nShowing {} of {} matches.\n",
            .{ shown, matches },
        );
    }
}

fn parseSelection(input: []const u8, target_count: usize) Selection {
    const trimmed = std.mem.trim(u8, input, " \t\r\n");

    if (trimmed.len == 0) {
        return .cancelled;
    }

    const selected_number = std.fmt.parseInt(usize, trimmed, 10) catch {
        return .{ .invalid = trimmed };
    };

    if (selected_number == 0 or selected_number > target_count) {
        return .{ .out_of_range = selected_number };
    }

    return .{ .selected = selected_number };
}

fn parseConfirmation(input: []const u8) Confirmation {
    const trimmed = std.mem.trim(u8, input, " \t\r\n");

    if (std.ascii.eqlIgnoreCase(trimmed, "y") or std.ascii.eqlIgnoreCase(trimmed, "yes")) {
        return .confirmed;
    }

    return .cancelled;
}

fn promptForSelection(
    io: std.Io,
    allocator: std.mem.Allocator,
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    visible_targets: []const DisplayTarget,
    process_tree: *const tree.ProcessTree,
    force: bool,
) !void {
    if (visible_targets.len == 0) {
        return;
    }

    try writer.print("\nSelect target [Enter cancels]: ", .{});
    try writer.flush();

    var stdin_buffer: [stdin_buffer_len]u8 = undefined;

    const line = (try readLine(reader, &stdin_buffer)) orelse {
        return;
    };

    const selected_number = switch (parseSelection(line, visible_targets.len)) {
        .selected => |number| number,
        .cancelled => {
            try writer.print("Cancelled.\n", .{});
            return;
        },
        .invalid => |value| {
            try writer.print("Invalid selection: {s}\n", .{value});
            return;
        },
        .out_of_range => |number| {
            try writer.print("Selection out of range: {}\n", .{number});
            return;
        },
    };

    const selected = visible_targets[selected_number - 1];
    const root_pid = selected.match.process.pid;

    var target_pids = try process_tree.collectTreePids(allocator, root_pid);
    defer target_pids.deinit(allocator);

    try renderTargetPreview(
        writer,
        selected_number,
        selected,
        process_tree,
        target_pids.items.len,
        force,
    );

    const confirmation = try promptForConfirmation(reader, writer);
    if (confirmation == .cancelled) {
        try writer.print("Cancelled.\n", .{});
        return;
    }

    try yeetTarget(io, allocator, writer, selected, target_pids.items, force);
}

fn renderTargetPreview(
    writer: *std.Io.Writer,
    selected_number: usize,
    selected: DisplayTarget,
    process_tree: *const tree.ProcessTree,
    target_count: usize,
    force: bool,
) !void {
    const root_pid = selected.match.process.pid;
    const process = selected.match.process;

    switch (selected.kind) {
        .flatpak_app => |app_id| {
            try writer.print(
                "\nTarget {d}: {s}  app={s}  pid={}  action=flatpak  sandbox={}\n",
                .{
                    selected_number,
                    matcher.flatpakDisplayName(app_id),
                    app_id,
                    root_pid,
                    target_count,
                },
            );
        },
        .process_tree => {
            try writer.print(
                "\nTarget {d}: {s}  pid={}  signal={s}  processes={}\n",
                .{
                    selected_number,
                    process.name,
                    root_pid,
                    signalName(force),
                    target_count,
                },
            );
        },
    }

    try process_tree.printProcessTree(writer, root_pid);
}

fn promptForConfirmation(reader: *std.Io.Reader, writer: *std.Io.Writer) !Confirmation {
    try writer.print("\nYeet tree? [y/N] ", .{});
    try writer.flush();

    var confirm_buffer: [stdin_buffer_len]u8 = undefined;

    const confirm_line = (try readLine(reader, &confirm_buffer)) orelse {
        return .cancelled;
    };

    return parseConfirmation(confirm_line);
}

fn yeetTarget(
    io: std.Io,
    allocator: std.mem.Allocator,
    writer: *std.Io.Writer,
    selected: DisplayTarget,
    target_pids: []const u32,
    force: bool,
) !void {
    switch (selected.kind) {
        .flatpak_app => |app_id| {
            if (try flatpakKill(allocator, io, app_id)) {
                try writer.print("Killed Flatpak app: {s}\n", .{app_id});
                return;
            }

            try writer.print("Flatpak kill failed; falling back to process tree.\n", .{});
            try signalTargetTree(writer, target_pids, force);
        },
        .process_tree => try signalTargetTree(writer, target_pids, force),
    }
}

fn signalTargetTree(writer: *std.Io.Writer, target_pids: []const u32, force: bool) !void {
    const summary = try yeetPids(writer, target_pids, force);

    if (summary.failed == 0) {
        try writer.print(
            "Sent {s} to {d}/{d} processes.\n",
            .{ signalName(force), summary.sent, target_pids.len },
        );
        return;
    }

    try writer.print(
        "Sent {s} to {d}/{d} processes; {d} failed.\n",
        .{ signalName(force), summary.sent, target_pids.len, summary.failed },
    );
}

fn signalName(force: bool) []const u8 {
    return if (force) "SIGKILL" else "SIGTERM";
}

fn flatpakKill(allocator: std.mem.Allocator, io: std.Io, app_id: []const u8) !bool {
    const result = std.process.run(allocator, io, .{
        .argv = &.{ "flatpak", "kill", app_id },
    }) catch {
        return false;
    };
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);

    return switch (result.term) {
        .exited => |code| code == 0,
        else => false,
    };
}

fn readLine(reader: *std.Io.Reader, buf: []u8) !?[]const u8 {
    var len: usize = 0;

    while (len < buf.len) {
        const byte = reader.takeByte() catch |err| switch (err) {
            error.EndOfStream => {
                if (len == 0) return null;
                break;
            },
            else => |e| return e,
        };

        if (byte == '\n') {
            break;
        }

        buf[len] = byte;
        len += 1;
    }

    if (len == buf.len) return error.InputTooLong;

    return buf[0..len];
}

fn yeetPids(writer: *std.Io.Writer, pids: []const u32, force: bool) !SignalSummary {
    var summary: SignalSummary = .{
        .sent = 0,
        .failed = 0,
    };

    var i = pids.len;
    while (i > 0) {
        i -= 1;
        const pid = pids[i];

        yeetPid(pid, force) catch |err| {
            try writer.print("Failed to yeet PID {}: {}\n", .{ pid, err });
            summary.failed += 1;
            continue;
        };

        summary.sent += 1;
    }

    return summary;
}

fn yeetPid(pid: u32, force: bool) !void {
    const posix_pid: std.posix.pid_t = @intCast(pid);
    const signal = if (force) std.posix.SIG.KILL else std.posix.SIG.TERM;

    try std.posix.kill(posix_pid, signal);
}

test parseSelection {
    const selected = parseSelection(" 2\n", 3);
    try std.testing.expectEqual(.selected, std.meta.activeTag(selected));
    try std.testing.expectEqual(2, selected.selected);

    try std.testing.expectEqual(.cancelled, std.meta.activeTag(parseSelection("\n", 3)));

    const invalid = parseSelection("abc", 3);
    try std.testing.expectEqual(.invalid, std.meta.activeTag(invalid));
    try std.testing.expectEqualStrings("abc", invalid.invalid);

    const out_of_range = parseSelection("4", 3);
    try std.testing.expectEqual(.out_of_range, std.meta.activeTag(out_of_range));
    try std.testing.expectEqual(4, out_of_range.out_of_range);

    const zero = parseSelection("0", 3);
    try std.testing.expectEqual(.out_of_range, std.meta.activeTag(zero));
    try std.testing.expectEqual(0, zero.out_of_range);
}

test parseConfirmation {
    try std.testing.expectEqual(.confirmed, parseConfirmation("y\n"));
    try std.testing.expectEqual(.confirmed, parseConfirmation(" YES \r\n"));
    try std.testing.expectEqual(.cancelled, parseConfirmation(""));
    try std.testing.expectEqual(.cancelled, parseConfirmation("no"));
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
