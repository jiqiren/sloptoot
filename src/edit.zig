const std = @import("std");
const util = @import("util.zig");
const c = util.c;

pub const EditorResult = struct {
    text: ?[]const u8 = null,
    cancelled: bool = false,
};

fn shellQuote(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    try out.append(alloc, '\'');
    for (s) |ch| {
        if (ch == '\'') {
            try out.appendSlice(alloc, "'\\''");
        } else {
            try out.append(alloc, ch);
        }
    }
    try out.append(alloc, '\'');
    return try out.toOwnedSlice(alloc);
}

fn isBlank(s: []const u8) bool {
    for (s) |ch| {
        if (ch != ' ' and ch != '\t' and ch != '\n' and ch != '\r') return false;
    }
    return true;
}

pub fn editOpen(alloc: std.mem.Allocator) ?EditorResult {
    var editor: []const u8 = "vi";
    if (util.getenv("EDITOR")) |e| {
        if (e.len > 0) editor = e;
    }
    if (util.getenv("VISUAL")) |v| {
        if (v.len > 0 and (util.getenv("EDITOR") == null or util.getenv("EDITOR").?.len == 0)) editor = v;
    }

    var tmp: []const u8 = "/tmp";
    if (util.getenv("TMPDIR")) |t| {
        if (t.len > 0) tmp = t;
    }

    const path = std.fmt.allocPrint(alloc, "{s}/sloptoot-XXXXXX", .{tmp}) catch return null;
    const path_z = alloc.allocSentinel(u8, path.len, 0) catch return null;
    @memcpy(path_z[0..path.len], path);

    const fd = c.mkstemp(path_z.ptr);
    if (fd < 0) return null;
    _ = c.close(fd);

    const quoted = shellQuote(alloc, path_z[0..path.len]) catch {
        _ = c.unlink(path_z.ptr);
        return null;
    };
    const cmd = std.fmt.allocPrint(alloc, "{s} {s}", .{ editor, quoted }) catch {
        _ = c.unlink(path_z.ptr);
        return null;
    };
    const cmd_z = util.cstr(alloc, cmd) catch {
        _ = c.unlink(path_z.ptr);
        return null;
    };

    const rc = c.system(cmd_z.ptr);
    if (rc != 0) {
        _ = c.unlink(path_z.ptr);
        return null;
    }

    const text = util.readFileAlloc(alloc, path_z[0..path.len]);
    _ = c.unlink(path_z.ptr);
    if (text == null) return null;

    if (isBlank(text.?)) {
        return .{ .text = null, .cancelled = true };
    }
    return .{ .text = text, .cancelled = false };
}
