const std = @import("std");
const matcher = @import("proc_match.zig");
const tree = @import("proc_tree.zig");
const types = @import("proc_types.zig");

const DisplayTarget = types.DisplayTarget;
const Process = types.Process;

const TargetTableWidths = struct {
    index: usize = "#".len,
    target: usize = "Target".len,
    pid: usize = "PID".len,
    process_count: usize = "Procs".len,
    memory: usize = "Memory".len,
    state: usize = "State".len,
    show_app: bool = false,
};

pub fn printTargetList(
    writer: *std.Io.Writer,
    visible_targets: []const DisplayTarget,
) !void {
    if (visible_targets.len == 0) return;

    const widths = try targetTableWidths(visible_targets);
    try printTargetTableHeader(writer, widths);

    for (visible_targets, 1..) |target, index| {
        var index_buf: [16]u8 = undefined;
        var pid_buf: [16]u8 = undefined;
        var process_count_buf: [16]u8 = undefined;
        var memory_buf: [32]u8 = undefined;

        const index_text = try std.fmt.bufPrint(&index_buf, "{d}", .{index});
        const pid_text = try std.fmt.bufPrint(&pid_buf, "{}", .{target.match.process.pid});
        const process_count_text = try std.fmt.bufPrint(&process_count_buf, "{}", .{target.process_count});
        const memory_text = try formatMemoryUsage(&memory_buf, target.memory_kib);

        try printTableColumn(writer, index_text, widths.index);
        try printTableColumn(writer, targetName(target), widths.target);
        try printTableColumn(writer, pid_text, widths.pid);
        try printTableColumn(writer, process_count_text, widths.process_count);
        try printTableColumn(writer, memory_text, widths.memory);

        if (widths.show_app) {
            try printTableColumn(writer, targetStateLabel(target), widths.state);
            try writer.print("{s}\n", .{targetAppId(target) orelse "-"});
        } else {
            try writer.print("{s}\n", .{targetStateLabel(target)});
        }
    }
}

pub fn printSummary(writer: *std.Io.Writer, matches: usize, shown: usize) !void {
    if (matches == 0) {
        try writer.print("No matches.\n", .{});
    } else if (shown < matches) {
        try writer.print("\nShowing {} of {} matches.\n", .{ shown, matches });
    }
}

pub fn renderTargetPreview(
    writer: *std.Io.Writer,
    selected_number: usize,
    selected: DisplayTarget,
    process_tree: *const tree.ProcessTree,
    target_count: usize,
    signal_name: []const u8,
) !void {
    const root_pid = selected.match.process.pid;

    switch (selected.kind) {
        .flatpak_app => |app_id| {
            try writer.print(
                "\nTarget {d}: {s}  app={s}  pid={}  action=flatpak  sandbox={}  mem=",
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
                "\nTarget {d}: {s}  pid={}  signal={s}  processes={}  mem=",
                .{
                    selected_number,
                    selected.match.process.name,
                    root_pid,
                    signal_name,
                    target_count,
                },
            );
        },
    }

    try types.printMemoryUsage(writer, selected.memory_kib);
    try printTargetState(writer, selected.notable_state);
    try writer.print("\n", .{});
    try process_tree.printProcessTree(writer, root_pid);
}

fn targetTableWidths(visible_targets: []const DisplayTarget) !TargetTableWidths {
    var widths = TargetTableWidths{};

    for (visible_targets, 1..) |target, index| {
        var index_buf: [16]u8 = undefined;
        var pid_buf: [16]u8 = undefined;
        var process_count_buf: [16]u8 = undefined;
        var memory_buf: [32]u8 = undefined;

        const index_text = try std.fmt.bufPrint(&index_buf, "{d}", .{index});
        const pid_text = try std.fmt.bufPrint(&pid_buf, "{}", .{target.match.process.pid});
        const process_count_text = try std.fmt.bufPrint(&process_count_buf, "{}", .{target.process_count});
        const memory_text = try formatMemoryUsage(&memory_buf, target.memory_kib);

        widths.index = @max(widths.index, index_text.len);
        widths.target = @max(widths.target, targetName(target).len);
        widths.pid = @max(widths.pid, pid_text.len);
        widths.process_count = @max(widths.process_count, process_count_text.len);
        widths.memory = @max(widths.memory, memory_text.len);
        widths.state = @max(widths.state, targetStateLabel(target).len);
        widths.show_app = widths.show_app or targetAppId(target) != null;
    }

    return widths;
}

fn printTargetTableHeader(writer: *std.Io.Writer, widths: TargetTableWidths) !void {
    try printTableColumn(writer, "#", widths.index);
    try printTableColumn(writer, "Target", widths.target);
    try printTableColumn(writer, "PID", widths.pid);
    try printTableColumn(writer, "Procs", widths.process_count);
    try printTableColumn(writer, "Memory", widths.memory);

    if (widths.show_app) {
        try printTableColumn(writer, "State", widths.state);
        try writer.print("App\n", .{});
    } else {
        try writer.print("State\n", .{});
    }
}

fn printTableColumn(writer: *std.Io.Writer, value: []const u8, width: usize) !void {
    try writer.print("{s}", .{value});
    try writer.splatByteAll(' ', width - value.len + 2);
}

fn targetName(target: DisplayTarget) []const u8 {
    return switch (target.kind) {
        .flatpak_app => |app_id| matcher.flatpakDisplayName(app_id),
        .process_tree => target.match.process.name,
    };
}

fn targetAppId(target: DisplayTarget) ?[]const u8 {
    return switch (target.kind) {
        .flatpak_app => |app_id| app_id,
        .process_tree => null,
    };
}

fn targetStateLabel(target: DisplayTarget) []const u8 {
    const state = target.notable_state orelse return "-";
    return state.label();
}

fn printTargetState(writer: *std.Io.Writer, maybe_state: ?types.ProcessState) !void {
    const state = maybe_state orelse return;
    try writer.print("  state={s}", .{state.label()});
}

fn formatMemoryUsage(buffer: []u8, kib: u64) ![]const u8 {
    var memory_writer: std.Io.Writer = .fixed(buffer);
    try types.printMemoryUsage(&memory_writer, kib);
    return memory_writer.buffered();
}

test printTargetList {
    const process = Process{
        .pid = 10,
        .ppid = 1,
        .name = "app",
        .rss_kib = 512,
        .state = .blocked,
        .is_helper = false,
    };
    const targets = [_]DisplayTarget{
        .{
            .match = .{ .process = process, .score = 80 },
            .kind = .process_tree,
            .process_count = 1,
            .memory_kib = 512,
            .notable_state = .blocked,
        },
    };

    var buffer: [128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);

    try printTargetList(&writer, &targets);
    try std.testing.expectEqualStrings(
        "#  Target  PID  Procs  Memory   State\n" ++
            "1  app     10   1      512 KiB  blocked\n",
        writer.buffered(),
    );
}

test "printTargetList includes App column and unavailable state" {
    const process = Process{
        .pid = 10,
        .ppid = 1,
        .name = "com.discordapp.",
        .rss_kib = 2048,
        .is_helper = false,
        .flatpak_app_id = "com.discordapp.Discord",
    };
    const targets = [_]DisplayTarget{
        .{
            .match = .{ .process = process, .score = 100 },
            .kind = .{ .flatpak_app = "com.discordapp.Discord" },
            .process_count = 3,
            .memory_kib = 2048,
        },
    };

    var buffer: [192]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);

    try printTargetList(&writer, &targets);
    try std.testing.expectEqualStrings(
        "#  Target   PID  Procs  Memory   State  App\n" ++
            "1  Discord  10   3      2.0 MiB  -      com.discordapp.Discord\n",
        writer.buffered(),
    );
}

test "printTargetList displays unknown kernel state" {
    const process = Process{
        .pid = 10,
        .ppid = 1,
        .name = "app",
        .state = .unknown,
        .is_helper = false,
    };
    const targets = [_]DisplayTarget{
        .{
            .match = .{ .process = process, .score = 100 },
            .kind = .process_tree,
            .process_count = 1,
            .memory_kib = 0,
            .notable_state = .unknown,
        },
    };

    var buffer: [128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);

    try printTargetList(&writer, &targets);
    try std.testing.expect(std.mem.endsWith(u8, writer.buffered(), "unknown\n"));
}
