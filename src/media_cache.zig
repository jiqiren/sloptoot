const std = @import("std");
const util = @import("util.zig");
const http = @import("http.zig");
const base64 = @import("base64.zig");

pub fn dir(alloc: std.mem.Allocator) !?[]const u8 {
    if (util.getenv("XDG_CACHE_HOME")) |xdg| {
        if (xdg.len > 0) return try std.fmt.allocPrint(alloc, "{s}/sloptoot/media", .{xdg});
    }
    if (util.getenv("HOME")) |home| {
        if (home.len > 0) return try std.fmt.allocPrint(alloc, "{s}/.cache/sloptoot/media", .{home});
    }
    return null;
}

pub fn key(alloc: std.mem.Allocator, url: []const u8) ![]u8 {
    var digest: [32]u8 = undefined;
    base64.sha256Once(url, &digest);
    const hex = "0123456789abcdef";
    const out = try alloc.alloc(u8, 64);
    for (digest, 0..) |b, i| {
        out[i * 2] = hex[b >> 4];
        out[i * 2 + 1] = hex[b & 0x0F];
    }
    return out;
}

fn cachePath(alloc: std.mem.Allocator, url: []const u8) !?[]const u8 {
    const d = (try dir(alloc)) orelse return null;
    const k = try key(alloc, url);
    return try std.fmt.allocPrint(alloc, "{s}/{s}", .{ d, k });
}

pub fn load(alloc: std.mem.Allocator, url: []const u8) ?[]u8 {
    const path = (cachePath(alloc, url) catch return null) orelse return null;
    const data = util.readFileAlloc(alloc, path) orelse return null;
    if (data.len == 0) {
        alloc.free(data);
        return null;
    }
    return data;
}

pub fn store(alloc: std.mem.Allocator, url: []const u8, data: []const u8) bool {
    if (data.len == 0) return false;
    const path = (cachePath(alloc, url) catch return false) orelse return false;
    if (!util.ensureDir(alloc, path)) return false;
    return util.writeFileAtomic(alloc, path, data);
}

pub fn fetch(io: std.Io, alloc: std.mem.Allocator, url: []const u8) ?[]u8 {
    if (load(alloc, url)) |data| return data;

    const resp = http.get(io, alloc, url, null) orelse return null;
    if (resp.status < 200 or resp.status >= 300 or resp.body.len == 0) return null;
    _ = store(alloc, url, resp.body);
    return resp.body;
}
