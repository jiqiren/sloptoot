const std = @import("std");

pub const c = @import("deps");
pub const Allocator = std.mem.Allocator;

pub fn cstr(alloc: Allocator, s: []const u8) ![:0]const u8 {
    return alloc.dupeSentinel(u8, s, 0);
}

pub fn getenv(name: [*:0]const u8) ?[]const u8 {
    const p = c.getenv(name);
    if (p == null) return null;
    return std.mem.span(@as([*:0]const u8, @ptrCast(p)));
}

pub fn stdoutFile() [*c]c.FILE {
    if (@hasDecl(c, "stdout")) {
        if (comptime @typeInfo(@TypeOf(c.stdout)) == .@"fn") return c.stdout();
        return c.stdout;
    }
    return c.__stdoutp;
}

pub fn stderrFile() [*c]c.FILE {
    if (@hasDecl(c, "stderr")) {
        if (comptime @typeInfo(@TypeOf(c.stderr)) == .@"fn") return c.stderr();
        return c.stderr;
    }
    return c.__stderrp;
}

pub fn stdinFile() [*c]c.FILE {
    if (@hasDecl(c, "stdin")) {
        if (comptime @typeInfo(@TypeOf(c.stdin)) == .@"fn") return c.stdin();
        return c.stdin;
    }
    return c.__stdinp;
}

pub fn outWrite(bytes: []const u8) void {
    if (bytes.len == 0) return;
    _ = c.fwrite(bytes.ptr, 1, bytes.len, stdoutFile());
}

pub fn outPrint(alloc: Allocator, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.allocPrint(alloc, fmt, args) catch return;
    defer alloc.free(s);
    outWrite(s);
}

pub fn flushOut() void {
    _ = c.fflush(stdoutFile());
}

pub fn errPrint(comptime fmt: []const u8, args: anytype) void {
    std.debug.print(fmt, args);
}

pub fn ensureDir(alloc: Allocator, path: []const u8) bool {
    const copy = alloc.allocSentinel(u8, path.len, 0) catch return false;
    defer alloc.free(copy);
    @memcpy(copy[0..path.len], path);

    const slash = std.mem.lastIndexOfScalar(u8, path, '/') orelse return true;
    if (slash == 0) return true;
    copy[slash] = 0;

    var i: usize = 1;
    while (i < slash) : (i += 1) {
        if (copy[i] == '/') {
            copy[i] = 0;
            const rc = c.mkdir(copy.ptr, 0o700);
            if (rc != 0 and std.c.errno(rc) != .EXIST) return false;
            copy[i] = '/';
        }
    }
    const rc = c.mkdir(copy.ptr, 0o700);
    return rc == 0 or std.c.errno(rc) == .EXIST;
}

pub fn readFileAlloc(alloc: Allocator, path: []const u8) ?[]u8 {
    const p = cstr(alloc, path) catch return null;
    defer alloc.free(p);
    const fd = c.open(p.ptr, c.O_RDONLY);
    if (fd < 0) return null;
    defer _ = c.close(fd);

    var st: c.struct_stat = std.mem.zeroes(c.struct_stat);
    if (c.fstat(fd, &st) != 0 or st.st_size < 0) return null;
    const len: usize = @intCast(st.st_size);
    const buf = alloc.alloc(u8, len) catch return null;
    var off: usize = 0;
    while (off < len) {
        const got = c.read(fd, buf.ptr + off, len - off);
        if (got <= 0) {
            alloc.free(buf);
            return null;
        }
        off += @intCast(got);
    }
    return buf;
}

pub fn writeAllFd(fd: c_int, data: []const u8) bool {
    var off: usize = 0;
    while (off < data.len) {
        const w = c.write(fd, data.ptr + off, data.len - off);
        if (w <= 0) return false;
        off += @intCast(w);
    }
    return true;
}

pub fn writeFileAtomic(alloc: Allocator, path: []const u8, data: []const u8) bool {
    const tmp = std.fmt.allocPrint(alloc, "{s}.tmp", .{path}) catch return false;
    defer alloc.free(tmp);
    const tmp_z = cstr(alloc, tmp) catch return false;
    defer alloc.free(tmp_z);

    const fd = c.open(tmp_z.ptr, c.O_WRONLY | c.O_CREAT | c.O_TRUNC, @as(c_int, 0o600));
    if (fd < 0) return false;
    if (c.fchmod(fd, 0o600) != 0) {
        _ = c.close(fd);
        _ = c.unlink(tmp_z.ptr);
        return false;
    }
    const ok = writeAllFd(fd, data);
    if (c.close(fd) != 0 or !ok) {
        _ = c.unlink(tmp_z.ptr);
        return false;
    }
    const path_z = cstr(alloc, path) catch {
        _ = c.unlink(tmp_z.ptr);
        return false;
    };
    defer alloc.free(path_z);
    if (c.rename(tmp_z.ptr, path_z.ptr) != 0) {
        _ = c.unlink(tmp_z.ptr);
        return false;
    }
    return true;
}

pub fn jsonParse(alloc: Allocator, body: []const u8) ?std.json.Value {
    if (body.len == 0) return null;
    return std.json.parseFromSliceLeaky(std.json.Value, alloc, body, .{}) catch null;
}

pub fn jsonObj(v: std.json.Value) ?std.json.ObjectMap {
    return switch (v) {
        .object => |o| o,
        else => null,
    };
}

pub fn jsonStr(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

pub fn jsonInt(obj: std.json.ObjectMap, key: []const u8) i64 {
    const v = obj.get(key) orelse return 0;
    return switch (v) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        .number_string => |s| std.fmt.parseInt(i64, s, 10) catch 0,
        else => 0,
    };
}

pub fn jsonArray(v: std.json.Value) ?[]std.json.Value {
    return switch (v) {
        .array => |a| a.items,
        else => null,
    };
}
