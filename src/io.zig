const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = Io.Dir;
const File = Io.File;

/// Whether file-provider hydration is attempted on this platform.
/// `brctl download` only exists on macOS (Apple file providers: iCloud Drive).
pub const hydration_supported = builtin.os.tag == .macos;

/// How long to wait for `brctl download` to report back before killing it.
/// A wedged CloudDocs daemon must never hang the CLI.
const hydration_timeout_ns = 10 * std.time.ns_per_s;

/// How many times a read is attempted while waiting for a queued
/// `brctl download` to materialize the file (first attempt is immediate).
const hydration_retry_attempts: usize = 6;

/// Delay between materialization read attempts. iCloud typically lands the
/// content within a second or two of the download request.
const hydration_retry_delay: Io.Timeout = .{ .duration = .{ .raw = .fromNanoseconds(500 * std.time.ns_per_ms), .clock = .awake } };

// Error types inferred from function bodies

/// Read a file's content and capture its mtime.
pub const ReadResult = struct {
    content: []const u8,
    mtime: Io.Timestamp,
    allocator: Allocator,

    pub fn deinit(self: *const ReadResult) void {
        self.allocator.free(self.content);
    }
};

/// Read a file relative to a directory.
///
/// If the first read fails (a file-provider may have evicted the content — a
/// *dataless* iCloud file), asks the file provider to materialize the file
/// (`brctl download`), waits for the materialization to land, and retries the
/// read. Callers read successfully instead of erroring out; `error.WouldBlock`
/// only surfaces when the content genuinely cannot be downloaded (offline,
/// non-file-provider path, non-macOS).
pub fn readFromDir(allocator: Allocator, dir: Dir, io: Io, subpath: []const u8) !ReadResult {
    var stat: File.Stat = undefined;

    // First attempt. `allocRemaining` collapses lower-level read errors
    // (including `error.Unexpected` from `posix.unexpectedErrno` for unmapped
    // errnos like EDEADLK=11 from iCloud-evicted dataless files) into
    // `error.ReadFailed`.
    if (readFileOnce(allocator, dir, io, subpath, &stat)) |content| {
        return ReadResult{ .content = content, .mtime = stat.mtime, .allocator = allocator };
    } else |first_err| switch (first_err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {},
    }

    // The read failed: the content is likely not materialized locally. Ask the
    // file provider to download it, then poll the read until the
    // materialization lands.
    if (!hydration_supported) return error.WouldBlock;
    const hydrated = tryHydrate(allocator, dir, io, subpath);

    // `brctl download` reports success as soon as the download is *queued*,
    // not once the bytes have landed — a read immediately after can still hit
    // the dataless file and fail. Give the materialization a bounded window
    // to complete before giving up.
    const attempts: usize = if (hydrated) hydration_retry_attempts else 1;
    for (0..attempts) |attempt| {
        if (attempt != 0) Io.Timeout.sleep(hydration_retry_delay, io) catch {};
        if (readFileOnce(allocator, dir, io, subpath, &stat)) |content| {
            return ReadResult{ .content = content, .mtime = stat.mtime, .allocator = allocator };
        } else |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        }
    }
    // Still unreadable (still dataless, offline, vanished, unexpected errno):
    // degrade to the recoverable error callers know how to report.
    return error.WouldBlock;
}

/// One open-read-close of `subpath`, capturing the file's mtime into `stat_out`.
fn readFileOnce(allocator: Allocator, dir: Dir, io: Io, subpath: []const u8, stat_out: *File.Stat) ![]u8 {
    const file = try dir.openFile(io, subpath, .{});
    defer file.close(io);

    stat_out.* = try file.stat(io);
    var read_buf: [4096]u8 = undefined;
    var reader = file.reader(io, &read_buf);
    return reader.interface.allocRemaining(allocator, .unlimited);
}

/// Ask the macOS file provider (`brctl download`) to materialize `subpath`.
/// Returns true if the download was reported successful. Best-effort: any
/// failure simply means the read will surface `error.WouldBlock` as usual.
///
/// The real path is used rather than `subpath` as given because the file
/// provider wants the absolute, symlink-free path within its library.
fn tryHydrate(allocator: Allocator, dir: Dir, io: Io, subpath: []const u8) bool {
    if (!hydration_supported) return false;

    const abs = dir.realPathFileAlloc(io, subpath, allocator) catch return false;
    defer allocator.free(abs);

    const argv: []const []const u8 = &.{ "brctl", "download", abs };
    // A bounded timeout so a wedged CloudDocs daemon cannot hang the CLI:
    // `run` kills the child and reports `error.Timeout`, which we treat as a
    // failed hydration.
    const result = std.process.run(allocator, io, .{
        .argv = argv,
        .stdout_limit = .limited(4096),
        .stderr_limit = .limited(4096),
        .timeout = .{ .duration = .{ .raw = .fromNanoseconds(hydration_timeout_ns), .clock = .awake } },
    }) catch return false;
    defer {
        allocator.free(result.stdout);
        allocator.free(result.stderr);
    }

    return result.term.success();
}

/// Whether a failed read is a file-provider materialization problem (iCloud
/// evicted/offline content) that `readFromDir` already tried — and failed — to
/// recover from. Callers use this to pick their message: no manual `brctl`
/// steps to suggest, since we run those ourselves.
pub fn isDatalessError(err: anyerror) bool {
    return err == error.WouldBlock;
}

/// Proactively materialize `subpath` via the file provider, without reading it.
/// Useful before operations that walk a tree (search, dashboard) or when the
/// caller wants to warm a known-needed file. Blocks until the materialization
/// has landed (bounded by `hydration_retry_attempts`) so a subsequent read is
/// likely to succeed. No-op on non-macOS or when the file provider is
/// unavailable.
pub fn hydrate(allocator: Allocator, dir: Dir, io: Io, subpath: []const u8) void {
    if (!hydration_supported) return;
    if (!tryHydrate(allocator, dir, io, subpath)) return;
    materializeWait(allocator, dir, io, subpath);
}

/// Poll-read `subpath` (discarding the content) until it succeeds or the
/// bounded window expires. Assumes the file exists and is expected to become
/// readable; purely a wait for materialization.
fn materializeWait(allocator: Allocator, dir: Dir, io: Io, subpath: []const u8) void {
    var stat: File.Stat = undefined;
    for (0..hydration_retry_attempts) |attempt| {
        if (attempt != 0) Io.Timeout.sleep(hydration_retry_delay, io) catch {};
        if (readFileOnce(allocator, dir, io, subpath, &stat)) |content| {
            allocator.free(content);
            return;
        } else |_| {}
    }
}

/// Write content atomically using temp-file-then-rename.
/// If mtime_guard is provided, checks the file's current mtime before writing.
pub fn writeToDir(dir: Dir, io: Io, subpath: []const u8, content: []const u8, mtime_guard: ?Io.Timestamp) !void {
    if (mtime_guard) |expected_mtime| {
        const file = dir.openFile(io, subpath, .{}) catch return error.FileNotFound;
        defer file.close(io);
        const stat = try file.stat(io);
        if (stat.mtime.nanoseconds != expected_mtime.nanoseconds) {
            return error.MtimeConflict;
        }
    }

    // Write to temp file, then rename (atomic on POSIX)
    var tmp_buf: [256]u8 = undefined;
    const tmp_path = std.fmt.bufPrint(&tmp_buf, "{s}.tmp", .{subpath}) catch return error.OutOfMemory;

    {
        const tmp_file = try dir.createFile(io, tmp_path, .{});
        defer tmp_file.close(io);
        var write_buf: [4096]u8 = undefined;
        var writer = tmp_file.writer(io, &write_buf);
        try writer.interface.writeAll(content);
        try writer.interface.flush();
    }

    try dir.rename(tmp_path, dir, subpath, io);
}

/// Ensure a directory exists, creating it and all parents if needed.
pub fn ensureDir(dir: Dir, io: Io, subpath: []const u8) !void {
    dir.createDirPath(io, subpath) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return error.Unexpected,
    };
}

/// Check if a file exists.
pub fn fileExists(dir: Dir, io: Io, subpath: []const u8) bool {
    dir.access(io, subpath, .{}) catch return false;
    return true;
}

/// Check if a directory exists.
pub fn dirExists(dir: Dir, io: Io, subpath: []const u8) bool {
    const d = dir.openDir(io, subpath, .{}) catch return false;
    d.close(io);
    return true;
}

/// Resolve `subpath` to an absolute, symlink-free path. Returns null when the
/// path cannot be resolved (e.g. it does not exist).
///
/// The returned slice is sentinel-terminated (`[:0]const u8`), matching the
/// allocation made by `realPathFileAlloc`; free it as such.
pub fn realPathAlloc(allocator: Allocator, dir: Dir, io: Io, subpath: []const u8) ?[:0]const u8 {
    return dir.realPathFileAlloc(io, subpath, allocator) catch null;
}

// ==================== TESTS ====================

test "writeToDir and readFromDir roundtrip" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try writeToDir(tmp.dir, testing.io, "test.txt", "hello world", null);

    const result = try readFromDir(testing.allocator, tmp.dir, testing.io, "test.txt");
    defer result.deinit();
    try testing.expectEqualStrings("hello world", result.content);
}

test "writeToDir atomic - no partial tmp file left" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try writeToDir(tmp.dir, testing.io, "test.txt", "content", null);
    // Verify the .tmp file does not exist (renamed away)
    try testing.expect(!fileExists(tmp.dir, testing.io, "test.txt.tmp"));
}

test "mtime guard passes when mtime matches" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try writeToDir(tmp.dir, testing.io, "test.txt", "original", null);

    const read = try readFromDir(testing.allocator, tmp.dir, testing.io, "test.txt");
    defer read.deinit();

    try writeToDir(tmp.dir, testing.io, "test.txt", "updated", read.mtime);

    const result = try readFromDir(testing.allocator, tmp.dir, testing.io, "test.txt");
    defer result.deinit();
    try testing.expectEqualStrings("updated", result.content);
}

test "mtime guard fails when mtime differs" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try writeToDir(tmp.dir, testing.io, "test.txt", "original", null);

    try testing.expectError(
        error.MtimeConflict,
        writeToDir(tmp.dir, testing.io, "test.txt", "updated", .{ .nanoseconds = 0 }),
    );

    const result = try readFromDir(testing.allocator, tmp.dir, testing.io, "test.txt");
    defer result.deinit();
    try testing.expectEqualStrings("original", result.content);
}

test "ensureDir creates nested directories" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try ensureDir(tmp.dir, testing.io, "a/b/c");
    try testing.expect(dirExists(tmp.dir, testing.io, "a/b/c"));
}

test "fileExists returns false for missing file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try testing.expect(!fileExists(tmp.dir, testing.io, "nope.txt"));
}

test "readFromDir reports WouldBlock for missing file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    // Missing file fails at open, before any read. Callers still get the
    // recoverable error rather than a crash.
    try testing.expectError(error.WouldBlock, readFromDir(testing.allocator, tmp.dir, testing.io, "ghost.md"));
}

test "realPathAlloc resolves a file to an absolute path" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try ensureDir(tmp.dir, testing.io, "notes");
    try writeToDir(tmp.dir, testing.io, "notes/hi.md", "hi", null);

    const abs = realPathAlloc(testing.allocator, tmp.dir, testing.io, "notes/hi.md") orelse
        return error.TestUnexpectedResult;
    defer testing.allocator.free(abs);

    try testing.expect(std.fs.path.isAbsolute(abs));
    try testing.expect(std.mem.endsWith(u8, abs, "notes/hi.md"));
}

test "realPathAlloc returns null for missing file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try testing.expect(realPathAlloc(testing.allocator, tmp.dir, testing.io, "nope.md") == null);
}

test "hydrate is a no-op when file provider is unavailable" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try writeToDir(tmp.dir, testing.io, "a.md", "x", null);
    // Must not panic or hang; on non-macOS it is a hard no-op.
    hydrate(testing.allocator, tmp.dir, testing.io, "a.md");
}

test "isDatalessError matches the recoverable hydration error" {
    try testing.expect(isDatalessError(error.WouldBlock));
    try testing.expect(!isDatalessError(error.FileNotFound));
    try testing.expect(!isDatalessError(error.OutOfMemory));
}

test "hydration retry constants are sane" {
    // The retry loop must give the file provider a real window to land the
    // download without hanging the CLI: at least one retry after the initial
    // attempt, delays and timeouts strictly positive and bounded.
    try testing.expect(hydration_retry_attempts >= 2);
    try testing.expect(hydration_retry_delay.duration.raw.nanoseconds > 0);
    try testing.expect(hydration_retry_delay.duration.raw.nanoseconds < hydration_timeout_ns);
    try testing.expect(hydration_timeout_ns <= 60 * std.time.ns_per_s);
}
