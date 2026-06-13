const std = @import("std");
const types = @import("proc_types.zig");

pub const Process = types.Process;
pub const Match = types.Match;
pub const DisplayTarget = types.DisplayTarget;

pub const ProcessTree = struct {
    allocator: std.mem.Allocator,
    processes: []const Process,
    matches: []const Match,
    pid_to_index: std.AutoHashMap(u32, usize),
    matched_pids: std.AutoHashMap(u32, void),
    children_by_index: []std.ArrayList(usize),

    pub fn init(
        allocator: std.mem.Allocator,
        processes: []const Process,
        matches: []const Match,
    ) !ProcessTree {
        var pid_to_index = std.AutoHashMap(u32, usize).init(allocator);
        errdefer pid_to_index.deinit();

        var matched_pids = std.AutoHashMap(u32, void).init(allocator);
        errdefer matched_pids.deinit();

        const children_by_index = try allocator.alloc(std.ArrayList(usize), processes.len);
        errdefer allocator.free(children_by_index);

        for (children_by_index) |*children| {
            children.* = .empty;
        }
        errdefer {
            for (children_by_index) |*children| {
                children.deinit(allocator);
            }
        }

        for (processes, 0..) |process, index| {
            try pid_to_index.put(process.pid, index);
        }

        for (processes, 0..) |process, index| {
            if (pid_to_index.get(process.ppid)) |parent_index| {
                try children_by_index[parent_index].append(allocator, index);
            }
        }

        for (matches) |match| {
            try matched_pids.put(match.process.pid, {});
        }

        return .{
            .allocator = allocator,
            .processes = processes,
            .matches = matches,
            .pid_to_index = pid_to_index,
            .matched_pids = matched_pids,
            .children_by_index = children_by_index,
        };
    }

    pub fn deinit(self: *ProcessTree) void {
        for (self.children_by_index) |*children| {
            children.deinit(self.allocator);
        }
        self.allocator.free(self.children_by_index);
        self.matched_pids.deinit();
        self.pid_to_index.deinit();
    }

    pub fn collectVisibleTargets(
        self: *const ProcessTree,
        allocator: std.mem.Allocator,
        show_all: bool,
        max_targets: usize,
    ) !std.ArrayList(DisplayTarget) {
        var targets: std.ArrayList(DisplayTarget) = .empty;
        errdefer targets.deinit(allocator);

        const hide_helpers = !show_all and self.hasNonHelperTopLevelMatch();

        for (self.matches) |match| {
            if (self.hasMatchingAncestor(match.process.ppid)) {
                continue;
            }

            if (hide_helpers and match.process.is_helper) {
                continue;
            }

            if (targets.items.len >= max_targets) {
                break;
            }

            try targets.append(allocator, .{
                .match = match,
                .kind = types.targetKindForProcess(match.process),
                .process_count = self.countDescendants(match.process.pid) + 1,
            });
        }

        return targets;
    }

    pub fn countDescendants(self: *const ProcessTree, parent_pid: u32) usize {
        const parent_index = self.pid_to_index.get(parent_pid) orelse return 0;

        var count: usize = 0;
        for (self.children_by_index[parent_index].items) |child_index| {
            count += 1;
            count += self.countDescendants(self.processes[child_index].pid);
        }

        return count;
    }

    pub fn collectTreePids(
        self: *const ProcessTree,
        allocator: std.mem.Allocator,
        root_pid: u32,
    ) !std.ArrayList(u32) {
        var pids: std.ArrayList(u32) = .empty;
        errdefer pids.deinit(allocator);

        try self.appendTreePids(allocator, &pids, root_pid);

        return pids;
    }

    pub fn printProcessTree(
        self: *const ProcessTree,
        writer: *std.Io.Writer,
        root_pid: u32,
    ) !void {
        try self.printProcessTreeAtDepth(writer, root_pid, 0);
    }

    fn hasNonHelperTopLevelMatch(self: *const ProcessTree) bool {
        for (self.matches) |match| {
            if (match.process.is_helper) {
                continue;
            }

            if (self.hasMatchingAncestor(match.process.ppid)) {
                continue;
            }

            return true;
        }

        return false;
    }

    fn hasMatchingAncestor(self: *const ProcessTree, starting_pid: u32) bool {
        var current_pid = starting_pid;

        while (self.pid_to_index.get(current_pid)) |process_index| {
            const process = self.processes[process_index];
            if (self.matched_pids.contains(process.pid)) {
                return true;
            }

            current_pid = process.ppid;
        }

        return false;
    }

    fn appendTreePids(
        self: *const ProcessTree,
        allocator: std.mem.Allocator,
        pids: *std.ArrayList(u32),
        root_pid: u32,
    ) !void {
        const root_index = self.pid_to_index.get(root_pid) orelse return;

        try pids.append(allocator, root_pid);

        for (self.children_by_index[root_index].items) |child_index| {
            try self.appendTreePids(allocator, pids, self.processes[child_index].pid);
        }
    }

    fn printProcessTreeAtDepth(
        self: *const ProcessTree,
        writer: *std.Io.Writer,
        root_pid: u32,
        depth: usize,
    ) !void {
        const root_index = self.pid_to_index.get(root_pid) orelse return;
        const process = self.processes[root_index];

        try printIndent(writer, depth);
        try writer.print("{} {s}\n", .{ process.pid, process.name });

        for (self.children_by_index[root_index].items) |child_index| {
            try self.printProcessTreeAtDepth(writer, self.processes[child_index].pid, depth + 1);
        }
    }
};

fn printIndent(writer: *std.Io.Writer, depth: usize) !void {
    var i: usize = 0;
    while (i < depth) : (i += 1) {
        try writer.print("  ", .{});
    }
}

test "ProcessTree counts descendants" {
    const processes = [_]Process{
        .{ .pid = 10, .ppid = 1, .name = "app", .is_helper = false },
        .{ .pid = 11, .ppid = 10, .name = "worker", .is_helper = false },
        .{ .pid = 12, .ppid = 11, .name = "worker-child", .is_helper = false },
        .{ .pid = 20, .ppid = 1, .name = "other", .is_helper = false },
    };
    const matches = [_]Match{};

    var process_tree = try ProcessTree.init(std.testing.allocator, &processes, &matches);
    defer process_tree.deinit();

    try std.testing.expectEqual(2, process_tree.countDescendants(10));
    try std.testing.expectEqual(0, process_tree.countDescendants(20));
}

test "ProcessTree collects visible targets" {
    const processes = [_]Process{
        .{ .pid = 10, .ppid = 1, .name = "app", .is_helper = false },
        .{ .pid = 11, .ppid = 10, .name = "app-helper", .is_helper = true },
        .{ .pid = 20, .ppid = 1, .name = "app-helper", .is_helper = true },
    };
    const matches = [_]Match{
        .{ .process = processes[0], .score = 100 },
        .{ .process = processes[1], .score = 80 },
        .{ .process = processes[2], .score = 60 },
    };

    var process_tree = try ProcessTree.init(std.testing.allocator, &processes, &matches);
    defer process_tree.deinit();

    var default_targets = try process_tree.collectVisibleTargets(std.testing.allocator, false, 10);
    defer default_targets.deinit(std.testing.allocator);

    try std.testing.expectEqual(1, default_targets.items.len);
    try std.testing.expectEqual(10, default_targets.items[0].match.process.pid);
    try std.testing.expectEqual(.process_tree, default_targets.items[0].kind);
    try std.testing.expectEqual(2, default_targets.items[0].process_count);

    var all_targets = try process_tree.collectVisibleTargets(std.testing.allocator, true, 10);
    defer all_targets.deinit(std.testing.allocator);

    try std.testing.expectEqual(2, all_targets.items.len);
}

test "collectVisibleTargets uses full topology" {
    const processes = [_]Process{
        .{ .pid = 10, .ppid = 1, .name = "app", .is_helper = false },
        .{ .pid = 11, .ppid = 10, .name = "middle", .is_helper = false },
        .{ .pid = 12, .ppid = 11, .name = "app-worker", .is_helper = false },
        .{ .pid = 13, .ppid = 12, .name = "leaf", .is_helper = false },
    };
    const matches = [_]Match{
        .{ .process = processes[0], .score = 100 },
        .{ .process = processes[2], .score = 80 },
    };

    var process_tree = try ProcessTree.init(std.testing.allocator, &processes, &matches);
    defer process_tree.deinit();

    var targets = try process_tree.collectVisibleTargets(std.testing.allocator, false, 10);
    defer targets.deinit(std.testing.allocator);

    try std.testing.expectEqual(1, targets.items.len);
    try std.testing.expectEqual(10, targets.items[0].match.process.pid);
    try std.testing.expectEqual(.process_tree, targets.items[0].kind);
    try std.testing.expectEqual(4, targets.items[0].process_count);
}

test "ProcessTree marks Flatpak targets explicitly" {
    const processes = [_]Process{
        .{
            .pid = 10,
            .ppid = 1,
            .name = "com.discordapp.",
            .is_helper = false,
            .flatpak_app_id = "com.discordapp.Discord",
        },
    };
    const matches = [_]Match{
        .{ .process = processes[0], .score = 100 },
    };

    var process_tree = try ProcessTree.init(std.testing.allocator, &processes, &matches);
    defer process_tree.deinit();

    var targets = try process_tree.collectVisibleTargets(std.testing.allocator, false, 10);
    defer targets.deinit(std.testing.allocator);

    try std.testing.expectEqual(1, targets.items.len);
    try std.testing.expectEqual(.flatpak_app, std.meta.activeTag(targets.items[0].kind));
    try std.testing.expectEqualStrings("com.discordapp.Discord", targets.items[0].kind.flatpak_app);
    try std.testing.expectEqual(1, targets.items[0].process_count);
}

test "ProcessTree collects tree pids" {
    const processes = [_]Process{
        .{ .pid = 10, .ppid = 1, .name = "app", .is_helper = false },
        .{ .pid = 11, .ppid = 10, .name = "worker-a", .is_helper = false },
        .{ .pid = 12, .ppid = 10, .name = "worker-b", .is_helper = false },
        .{ .pid = 13, .ppid = 11, .name = "leaf", .is_helper = false },
        .{ .pid = 20, .ppid = 1, .name = "other", .is_helper = false },
    };
    const matches = [_]Match{};

    var process_tree = try ProcessTree.init(std.testing.allocator, &processes, &matches);
    defer process_tree.deinit();

    var pids = try process_tree.collectTreePids(std.testing.allocator, 10);
    defer pids.deinit(std.testing.allocator);

    try std.testing.expectEqualSlices(u32, &.{ 10, 11, 13, 12 }, pids.items);
}
