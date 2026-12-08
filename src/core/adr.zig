const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const ids = @import("ids.zig");

pub const Adr = struct {
    number: u32,
    title: []const u8,
    status: []const u8,
    date: ids.Id.Date,
    deciders: ?[]const []const u8,
    context: []const u8,
    decision: []const u8,
    consequences: ?[]const u8,
};

/// Build an ADR markdown document.
pub fn build(
    allocator: Allocator,
    number: u32,
    title: []const u8,
    status: []const u8,
    date: ids.Id.Date,
    deciders: ?[]const []const u8,
    context: []const u8,
    decision: []const u8,
    consequences: ?[]const u8,
) Allocator.Error![]const u8 {
    var buf = std.ArrayList(u8).empty;
    errdefer buf.deinit(allocator);

    // Frontmatter
    var date_buf: [10]u8 = undefined;
    const date_str = formatDate(&date_buf, date);

    try buf.print(allocator, "---\nadr: {d}\ntitle: \"{s}\"\ndate: {s}\nstatus: {s}\n", .{
        number, title, date_str, status,
    });
    if (deciders) |d| {
        try buf.appendSlice(allocator, "deciders:\n");
        for (d) |person| {
            try buf.print(allocator, "  - {s}\n", .{person});
        }
    }
    try buf.appendSlice(allocator, "tags:\n  - adr\n---\n\n");

    // Body
    try buf.print(allocator, "# ADR-{d}: {s}\n\n", .{ number, title });
    try buf.print(allocator, "## Status\n\n{s}\n\n", .{status});
    try buf.print(allocator, "## Context\n\n{s}\n\n", .{context});
    try buf.print(allocator, "## Decision\n\n{s}\n\n", .{decision});
    if (consequences) |c| {
        try buf.print(allocator, "## Consequences\n\n{s}\n", .{c});
    }

    return try buf.toOwnedSlice(allocator);
}

/// Format an ADR filename: ADR-001.md
pub fn formatFilename(number: u32, buf: *[12]u8) []const u8 {
    return std.fmt.bufPrint(buf, "ADR-{d:0>3}.md", .{number}) catch unreachable;
}

/// Parse an ADR number from a filename like "ADR-001.md"
pub fn parseFilenameNumber(filename: []const u8) ?u32 {
    if (!std.mem.startsWith(u8, filename, "ADR-")) return null;
    const rest = filename[4..];
    // Find the .md extension
    if (std.mem.indexOfScalar(u8, rest, '.')) |dot_pos| {
        return std.fmt.parseInt(u32, rest[0..dot_pos], 10) catch null;
    }
    return null;
}

/// Parse an ADR number from an id given on the command line. Accepts "1",
/// "001", "ADR-1", "ADR-001", "ADR-1.md", "ADR-001.md". Returns null for
/// anything that is not a plausible ADR identifier.
pub fn parseIdNumber(id: []const u8) ?u32 {
    // Strip a leading "ADR-" and trailing ".md" if present.
    var s = id;
    if (std.mem.startsWith(u8, s, "ADR-")) s = s[4..];
    if (std.mem.endsWith(u8, s, ".md")) s = s[0 .. s.len - 3];
    if (s.len == 0) return null;
    return std.fmt.parseInt(u32, s, 10) catch null;
}

fn formatDate(buf: *[10]u8, date: ids.Id.Date) []const u8 {
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{
        date.year, date.month, date.day,
    }) catch unreachable;
}

/// Given a list of filenames (e.g. from a directory listing), find the highest
/// ADR number and return the next one. Returns 1 if no ADRs exist.
/// Only considers filenames matching ADR-NNN.md pattern.
pub fn nextNumber(filenames: []const []const u8) u32 {
    var max_num: u32 = 0;
    for (filenames) |fname| {
        if (parseFilenameNumber(fname)) |num| {
            if (num > max_num) max_num = num;
        }
    }
    return max_num + 1;
}

/// Format an ADR number as it appears in `adr` CLI arguments and output
/// ("42", "ADR-42" and "042" all describe the same ADR).
pub fn formatNumber(allocator: Allocator, number: u32) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(allocator, "{d:0>3}", .{number});
}

/// Replace the Context/Decision/Consequences sections of an ADR body with the
/// given text. Sections after the first replaced section are kept verbatim,
/// as is any trailing content after the last section (an epilogue). If
/// `consequences` is null the existing Consequences section (if any) is left
/// untouched.
///
/// Returns the new document, or null if the document has no `## Context` /
/// `## Decision` headings to anchor on (not an ADR body we understand).
pub fn replaceSections(
    allocator: Allocator,
    content: []const u8,
    context: []const u8,
    decision: []const u8,
    consequences: ?[]const u8,
) Allocator.Error!?[]const u8 {
    const context_pos = std.mem.indexOf(u8, content, "## Context") orelse return null;
    const decision_pos = std.mem.indexOf(u8, content, "## Decision") orelse return null;
    if (decision_pos < context_pos) return null;

    // "## Consequences" must follow Decision to be considered part of this ADR.
    const consequences_pos: ?usize = if (std.mem.indexOfPos(u8, content, decision_pos, "## Consequences")) |p| p else null;

    var buf = std.ArrayList(u8).empty;
    errdefer buf.deinit(allocator);

    // Everything up to and including the "## Context" heading line.
    try buf.appendSlice(allocator, content[0..context_pos]);
    try buf.appendSlice(allocator, "## Context\n\n");
    try buf.appendSlice(allocator, context);
    try buf.appendSlice(allocator, "\n\n");

    try buf.appendSlice(allocator, "## Decision\n\n");
    try buf.appendSlice(allocator, decision);
    try buf.appendSlice(allocator, "\n\n");

    if (consequences) |c| {
        try buf.appendSlice(allocator, "## Consequences\n\n");
        try buf.appendSlice(allocator, c);
        try buf.appendSlice(allocator, "\n\n");
        if (consequences_pos) |p| {
            // Keep any epilogue past the old Consequences section.
            const ends = sectionEndEx(content, p);
            try buf.appendSlice(allocator, content[ends.trailing_start..]);
        }
    } else if (consequences_pos) |p| {
        // Untouched: keep the whole Consequences section verbatim.
        const ends = sectionEndEx(content, p);
        try buf.appendSlice(allocator, content[p..ends.body_end]);
        try buf.appendSlice(allocator, content[ends.trailing_start..]);
    } else {
        // No Consequences section: keep whatever trails Decision.
        const ends = sectionEndEx(content, decision_pos);
        try buf.appendSlice(allocator, content[ends.trailing_start..]);
    }

    return try buf.toOwnedSlice(allocator);
}

/// Replace the body of a single named section ("context", "decision" or
/// "consequences", case-insensitive), leaving the rest of the document
/// untouched. Returns null when the section heading is not present.
pub fn replaceSection(
    allocator: Allocator,
    content: []const u8,
    section: []const u8,
    body: []const u8,
) Allocator.Error!?[]const u8 {
    // Normalise the section name to match the heading's capitalisation
    // ("## Context", "## Decision", "## Consequences").
    var norm_buf: [64]u8 = undefined;
    if (section.len == 0 or section.len > norm_buf.len - 3) return null;
    norm_buf[0] = '#';
    norm_buf[1] = '#';
    norm_buf[2] = ' ';
    for (section, 0..) |c, i| {
        norm_buf[3 + i] = if (i == 0) std.ascii.toUpper(c) else std.ascii.toLower(c);
    }
    const heading = norm_buf[0 .. 3 + section.len];

    // Match "## Context" etc. at line starts only.
    var start: ?usize = null;
    var search_from: usize = 0;
    while (std.mem.indexOfPos(u8, content, search_from, heading)) |pos| {
        const at_line_start = pos == 0 or content[pos - 1] == '\n';
        const end = pos + heading.len;
        const heading_done = end == content.len or content[end] == '\n';
        if (at_line_start and heading_done) {
            start = pos;
            break;
        }
        search_from = pos + 1;
    }
    const heading_pos = start orelse return null;

    const body_start = heading_pos + heading.len;
    const ends = sectionEndEx(content, heading_pos);

    var buf = std.ArrayList(u8).empty;
    errdefer buf.deinit(allocator);
    try buf.appendSlice(allocator, content[0..body_start]);
    try buf.appendSlice(allocator, "\n\n");
    try buf.appendSlice(allocator, body);
    try buf.appendSlice(allocator, "\n\n");
    try buf.appendSlice(allocator, content[ends.trailing_start..]);
    return try buf.toOwnedSlice(allocator);
}

/// Return the index just past the end of the section whose heading starts at
/// `heading_pos`, and the start of any trailing document content that is not
/// part of any section body (e.g. an epilogue after the last section). When
/// there is no trailing content both values are `content.len`.
fn sectionEndEx(content: []const u8, heading_pos: usize) struct { body_end: usize, trailing_start: usize } {
    // Next heading after this one marks the end of this section's body.
    const next_heading: ?usize = if (std.mem.indexOfPos(u8, content, heading_pos + 1, "\n## ")) |p| p + 1 else null;

    // Is this the last section heading in the document?
    const last_heading_line = std.mem.lastIndexOf(u8, content, "\n## ");
    const is_last = (last_heading_line orelse content.len) + 1 <= heading_pos + 1 or
        (last_heading_line == null and std.mem.startsWith(u8, content, "## "));

    if (is_last) {
        // Epilogue: for the last section in the document, everything past its
        // body is trailing content. Scan forward from just after this heading:
        // the body runs until the first line that is not part of the body —
        // concretely, the first blank line followed by a non-blank line that
        // is not a `## ` heading is where the epilogue starts. For simplicity
        // and predictability we treat the first top-level `# ` heading or
        // `---` fence after the body as the epilogue start, and if none is
        // found the body runs to EOF.
        if (sectionBodyTrailingStart(content, heading_pos + 1)) |ts| {
            return .{ .body_end = ts, .trailing_start = ts };
        }
        return .{ .body_end = content.len, .trailing_start = content.len };
    }

    const body_end = next_heading orelse content.len;
    return .{ .body_end = body_end, .trailing_start = body_end };
}

/// Find where the epilogue after the last section body begins: the first
/// closing `---` fence or heading (`# ` top-level, but NOT `## ` sections) at
/// a line start strictly after the heading that starts at `content[start..]`.
/// Returns null when there is no such marker (body runs to EOF).
fn sectionBodyTrailingStart(content: []const u8, start: usize) ?usize {
    // Skip past the rest of the heading line itself.
    const heading_nl = std.mem.indexOfScalarPos(u8, content, start, '\n') orelse return null;
    var line_start = heading_nl + 1;
    while (line_start < content.len) {
        const nl = std.mem.indexOfScalarPos(u8, content, line_start, '\n') orelse content.len;
        const line = content[line_start..nl];
        if (std.mem.eql(u8, line, "---")) return line_start;
        if (std.mem.startsWith(u8, line, "# ")) return line_start;
        if (nl == content.len) break;
        line_start = nl + 1;
    }
    return null;
}

// ==================== TESTS ====================

test "build ADR document" {
    const adr = try build(
        testing.allocator,
        1,
        "Use Zig for CLI tool",
        "accepted",
        .{ .year = 2026, .month = 8, .day = 9 },
        null,
        "Need a compiled language for cross-platform CLI.",
        "Use Zig for its cross-compilation and zero dependencies.",
        null,
    );
    defer testing.allocator.free(adr);

    try testing.expect(std.mem.indexOf(u8, adr, "adr: 1") != null);
    try testing.expect(std.mem.indexOf(u8, adr, "title: \"Use Zig for CLI tool\"") != null);
    try testing.expect(std.mem.indexOf(u8, adr, "date: 2026-08-09") != null);
    try testing.expect(std.mem.indexOf(u8, adr, "status: accepted") != null);
    try testing.expect(std.mem.indexOf(u8, adr, "- adr") != null);
    try testing.expect(std.mem.indexOf(u8, adr, "# ADR-1: Use Zig for CLI tool") != null);
    try testing.expect(std.mem.indexOf(u8, adr, "## Context") != null);
    try testing.expect(std.mem.indexOf(u8, adr, "## Decision") != null);
}

test "build ADR with deciders and consequences" {
    const deciders = [_][]const u8{ "Alice", "Bob" };
    const adr = try build(
        testing.allocator,
        42,
        "Use TOML for config",
        "proposed",
        .{ .year = 2026, .month = 8, .day = 9 },
        &deciders,
        "Need a simple config format.",
        "Use TOML.",
        "Users must learn TOML syntax.",
    );
    defer testing.allocator.free(adr);

    try testing.expect(std.mem.indexOf(u8, adr, "  - Alice") != null);
    try testing.expect(std.mem.indexOf(u8, adr, "  - Bob") != null);
    try testing.expect(std.mem.indexOf(u8, adr, "## Consequences") != null);
    try testing.expect(std.mem.indexOf(u8, adr, "Users must learn TOML syntax.") != null);
}

test "formatFilename produces ADR-NNN.md" {
    var buf: [12]u8 = undefined;
    try testing.expectEqualStrings("ADR-001.md", formatFilename(1, &buf));
    try testing.expectEqualStrings("ADR-042.md", formatFilename(42, &buf));
    try testing.expectEqualStrings("ADR-999.md", formatFilename(999, &buf));
}

test "parseFilenameNumber extracts number" {
    try testing.expectEqual(@as(?u32, 1), parseFilenameNumber("ADR-001.md"));
    try testing.expectEqual(@as(?u32, 42), parseFilenameNumber("ADR-042.md"));
    try testing.expect(parseFilenameNumber("overview.md") == null);
    try testing.expect(parseFilenameNumber("ADR-.md") == null);
}

test "parseIdNumber accepts varied id forms" {
    try testing.expectEqual(@as(?u32, 1), parseIdNumber("1"));
    try testing.expectEqual(@as(?u32, 1), parseIdNumber("001"));
    try testing.expectEqual(@as(?u32, 7), parseIdNumber("ADR-7"));
    try testing.expectEqual(@as(?u32, 7), parseIdNumber("ADR-007"));
    try testing.expectEqual(@as(?u32, 7), parseIdNumber("ADR-007.md"));
    try testing.expect(parseIdNumber("") == null);
    try testing.expect(parseIdNumber("ADR-") == null);
    try testing.expect(parseIdNumber("abc") == null);
    try testing.expect(parseIdNumber("ADR-abc.md") == null);
}

test "build ADR then verify frontmatter parseable" {
    const adr = try build(
        testing.allocator,
        5,
        "Test ADR",
        "accepted",
        .{ .year = 2026, .month = 8, .day = 9 },
        null,
        "Some context.",
        "Some decision.",
        null,
    );
    defer testing.allocator.free(adr);

    const frontmatter = @import("frontmatter.zig");
    const parsed = (try frontmatter.parseFrontmatter(testing.allocator, adr)).?;
    defer parsed.deinit();
    try testing.expectEqualStrings("accepted", parsed.getString("status").?);
}

test "nextNumber returns 1 when no ADRs exist" {
    const filenames = [_][]const u8{ "overview.md", "backlog.md" };
    try testing.expectEqual(@as(u32, 1), nextNumber(&filenames));
}

test "nextNumber returns 1 for empty list" {
    try testing.expectEqual(@as(u32, 1), nextNumber(&.{}));
}

test "nextNumber returns next after highest" {
    const filenames = [_][]const u8{ "ADR-001.md", "ADR-005.md", "ADR-003.md" };
    try testing.expectEqual(@as(u32, 6), nextNumber(&filenames));
}

test "nextNumber ignores non-ADR files" {
    const filenames = [_][]const u8{ "ADR-001.md", "overview.md", "ADR-010.md", "notes.md" };
    try testing.expectEqual(@as(u32, 11), nextNumber(&filenames));
}

test "nextNumber handles malformed ADR filenames" {
    const filenames = [_][]const u8{ "ADR-.md", "ADR-abc.md", "ADR-002.md" };
    try testing.expectEqual(@as(u32, 3), nextNumber(&filenames));
}

test "formatNumber pads to three digits" {
    const s = try formatNumber(testing.allocator, 7);
    defer testing.allocator.free(s);
    try testing.expectEqualStrings("007", s);
}

test "replaceSections rewrites all three sections" {
    const doc =
        \\---
        \\adr: 1
        \\---
        \\
        \\# ADR-1: Title
        \\
        \\## Status
        \\
        \\proposed
        \\
        \\## Context
        \\
        \\(TODO: describe the context)
        \\
        \\## Decision
        \\
        \\(TODO: describe the decision)
        \\
        \\## Consequences
        \\
        \\(TODO)
        \\
        \\---
        \\
        \\Epilogue
        \\
    ;
    const out = (try replaceSections(testing.allocator, doc, "Real context.", "Real decision.", "Real consequences.")).?;
    defer testing.allocator.free(out);

    try testing.expect(std.mem.indexOf(u8, out, "## Context\n\nReal context.") != null);
    try testing.expect(std.mem.indexOf(u8, out, "## Decision\n\nReal decision.") != null);
    try testing.expect(std.mem.indexOf(u8, out, "## Consequences\n\nReal consequences.") != null);
    try testing.expect(std.mem.indexOf(u8, out, "TODO") == null);
    try testing.expect(std.mem.indexOf(u8, out, "Epilogue") != null);
    try testing.expect(std.mem.indexOf(u8, out, "## Status") != null);
}

test "replaceSections keeps Consequences when not provided" {
    const doc =
        \\## Context
        \\
        \\old ctx
        \\
        \\## Decision
        \\
        \\old dec
        \\
        \\## Consequences
        \\
        \\keep me
        \\
    ;
    const out = (try replaceSections(testing.allocator, doc, "new ctx", "new dec", null)).?;
    defer testing.allocator.free(out);

    try testing.expect(std.mem.indexOf(u8, out, "new ctx") != null);
    try testing.expect(std.mem.indexOf(u8, out, "new dec") != null);
    try testing.expect(std.mem.indexOf(u8, out, "## Consequences\n\nkeep me") != null);
}

test "replaceSections returns null without Context/Decision headings" {
    const doc = "# Just a note\n\nSome text.\n";
    try testing.expect((try replaceSections(testing.allocator, doc, "x", "y", null)) == null);
}

test "replaceSection rewrites only the named section" {
    const doc =
        \\## Context
        \\
        \\old ctx
        \\
        \\## Decision
        \\
        \\old dec
        \\
    ;
    const out = (try replaceSection(testing.allocator, doc, "Decision", "new dec")).?;
    defer testing.allocator.free(out);

    try testing.expect(std.mem.indexOf(u8, out, "## Decision\n\nnew dec\n\n") != null);
    try testing.expect(std.mem.indexOf(u8, out, "old dec") == null);
    try testing.expect(std.mem.indexOf(u8, out, "## Context\n\nold ctx") != null);
}

test "replaceSection is case-insensitive on section name" {
    const doc =
        \\## Consequences
        \\
        \\old cons
        \\
    ;
    const out = (try replaceSection(testing.allocator, doc, "consequences", "new cons")).?;
    defer testing.allocator.free(out);

    try testing.expect(std.mem.indexOf(u8, out, "## Consequences\n\nnew cons") != null);
    try testing.expect(std.mem.indexOf(u8, out, "old cons") == null);
}

test "replaceSection does not match heading text in body" {
    const doc =
        \\## Context
        \\
        \\mentions ## Decision inline
        \\
        \\## Decision
        \\
        \\real dec
        \\
    ;
    const out = (try replaceSection(testing.allocator, doc, "Decision", "new")).?;
    defer testing.allocator.free(out);

    try testing.expect(std.mem.indexOf(u8, out, "mentions ## Decision inline") != null);
    try testing.expect(std.mem.indexOf(u8, out, "## Decision\n\nnew") != null);
}

test "replaceSection returns null for missing section" {
    const doc = "## Context\n\nctx\n";
    try testing.expect((try replaceSection(testing.allocator, doc, "Consequences", "x")) == null);
}

test "replaceSections preserves epilogue after last section" {
    const doc =
        \\## Context
        \\
        \\old ctx
        \\
        \\## Decision
        \\
        \\old dec
        \\
        \\# Epilogue
        \\
        \\Epilogue text
        \\
    ;
    const out = (try replaceSections(testing.allocator, doc, "new ctx", "new dec", null)).?;
    defer testing.allocator.free(out);

    try testing.expect(std.mem.indexOf(u8, out, "new ctx") != null);
    try testing.expect(std.mem.indexOf(u8, out, "new dec") != null);
    try testing.expect(std.mem.indexOf(u8, out, "# Epilogue") != null);
    try testing.expect(std.mem.indexOf(u8, out, "Epilogue text") != null);
    try testing.expect(std.mem.indexOf(u8, out, "old dec") == null);
}

test "replaceSection preserves epilogue after last section" {
    const doc =
        \\## Decision
        \\
        \\old dec
        \\
        \\---
        \\
        \\Epilogue
        \\
    ;
    const out = (try replaceSection(testing.allocator, doc, "Decision", "new dec")).?;
    defer testing.allocator.free(out);

    try testing.expect(std.mem.indexOf(u8, out, "## Decision\n\nnew dec") != null);
    try testing.expect(std.mem.indexOf(u8, out, "Epilogue") != null);
    try testing.expect(std.mem.indexOf(u8, out, "old dec") == null);
}
