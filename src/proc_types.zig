pub const Process = struct {
    pid: u32,
    ppid: u32,
    name: []const u8,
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
