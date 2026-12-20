const std = @import("std");
const util = @import("util.zig");
const config = @import("config.zig");
const http = @import("http.zig");
const cache_mod = @import("cache.zig");

const Cache = cache_mod.Cache;

pub fn normalizeStatusId(alloc: std.mem.Allocator, ref: ?[]const u8) ?[]const u8 {
    const r = ref orelse return null;
    if (r.len == 0) return null;
    const slash = std.mem.lastIndexOfScalar(u8, r, '/');
    const start: usize = if (slash) |i| i + 1 else 0;
    if (start >= r.len) return null;
    const s = r[start..];
    for (s) |ch| {
        if (!((ch >= '0' and ch <= '9') or (ch >= 'A' and ch <= 'Z') or
            (ch >= 'a' and ch <= 'z') or ch == '-' or ch == '_')) return null;
    }
    return alloc.dupe(u8, s) catch null;
}

pub fn postStatus(io: std.Io, alloc: std.mem.Allocator, text: []const u8, in_reply_to_id: ?[]const u8, db: *Cache) i32 {
    const cfg = config.load(alloc) orelse {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        return 2;
    };
    if (cfg.access_token == null or cfg.instance == null) {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        return 2;
    }
    const url = std.fmt.allocPrint(alloc, "{s}/api/v1/statuses", .{cfg.instance.?}) catch return 3;

    const fields = [_]http.Field{
        .{ .key = "status", .value = text },
        .{ .key = "visibility", .value = "public" },
        .{ .key = "in_reply_to_id", .value = in_reply_to_id orelse "" },
    };
    const nfields: usize = if (in_reply_to_id != null) 3 else 2;
    const resp = http.postForm(io, alloc, url, fields[0..nfields], cfg.access_token) orelse {
        util.errPrint("error: network request failed\n", .{});
        return 3;
    };
    if (resp.status < 200 or resp.status >= 300) {
        util.errPrint("error: HTTP {d}\n", .{resp.status});
        if (resp.body.len > 0) util.errPrint("{s}\n", .{resp.body});
        return 3;
    }
    const root = util.jsonParse(alloc, resp.body) orelse {
        util.errPrint("error: could not parse response\n", .{});
        return 3;
    };
    const obj = util.jsonObj(root) orelse {
        util.errPrint("error: could not parse response\n", .{});
        return 3;
    };
    const post_url = util.jsonStr(obj, "url");
    if (post_url) |u| util.outPrint(alloc, "{s}\n", .{u});
    const new_id = util.jsonStr(obj, "id");
    if (new_id != null and db.db != null) cache_mod.setLastPostId(db, new_id.?);
    if (post_url != null) return 0;
    util.errPrint("posted (no URL returned)\n", .{});
    return 0;
}

pub fn deleteStatus(io: std.Io, alloc: std.mem.Allocator, ref: ?[]const u8, db: *Cache) i32 {
    const id = normalizeStatusId(alloc, ref) orelse {
        util.errPrint("error: invalid status reference: {s}\n", .{ref orelse "(null)"});
        return 1;
    };
    const cfg = config.load(alloc) orelse {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        return 2;
    };
    if (cfg.access_token == null or cfg.instance == null) {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        return 2;
    }
    const url = std.fmt.allocPrint(alloc, "{s}/api/v1/statuses/{s}", .{ cfg.instance.?, id }) catch return 3;
    const resp = http.delete(io, alloc, url, cfg.access_token) orelse {
        util.errPrint("error: network request failed\n", .{});
        return 3;
    };
    if (resp.status < 200 or resp.status >= 300) {
        util.errPrint("error: HTTP {d}\n", .{resp.status});
        if (resp.body.len > 0) util.errPrint("{s}\n", .{resp.body});
        return 3;
    }
    if (db.db != null) cache_mod.deleteStatus(db, id);
    util.outPrint(alloc, "deleted {s}\n", .{id});
    return 0;
}

pub fn resolveStatusId(io: std.Io, alloc: std.mem.Allocator, ref: ?[]const u8) ?[]const u8 {
    const id = normalizeStatusId(alloc, ref) orelse return null;
    const cfg = config.load(alloc) orelse return id;
    if (cfg.access_token == null or cfg.instance == null) return id;

    const url = std.fmt.allocPrint(alloc, "{s}/api/v1/statuses/{s}", .{ cfg.instance.?, id }) catch return id;
    const resp = http.get(io, alloc, url, cfg.access_token) orelse return id;
    if (resp.status < 200 or resp.status >= 300) return id;
    const root = util.jsonParse(alloc, resp.body) orelse return id;
    const obj = util.jsonObj(root) orelse return id;
    if (obj.get("reblog")) |rv| {
        if (util.jsonObj(rv)) |ro| {
            if (util.jsonStr(ro, "id")) |iid| {
                return alloc.dupe(u8, iid) catch id;
            }
        }
    }
    return id;
}

pub fn statusAction(io: std.Io, alloc: std.mem.Allocator, ref: ?[]const u8, action: []const u8) i32 {
    const id = resolveStatusId(io, alloc, ref) orelse {
        util.errPrint("error: invalid status reference: {s}\n", .{ref orelse "(null)"});
        return 1;
    };
    const cfg = config.load(alloc) orelse {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        return 2;
    };
    if (cfg.access_token == null or cfg.instance == null) {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        return 2;
    }
    const url = std.fmt.allocPrint(alloc, "{s}/api/v1/statuses/{s}/{s}", .{ cfg.instance.?, id, action }) catch return 3;
    const resp = http.postEmpty(io, alloc, url, cfg.access_token) orelse {
        util.errPrint("error: network request failed\n", .{});
        return 3;
    };
    if (resp.status < 200 or resp.status >= 300) {
        util.errPrint("error: HTTP {d}\n", .{resp.status});
        if (resp.body.len > 0) util.errPrint("{s}\n", .{resp.body});
        return 3;
    }
    util.outPrint(alloc, "{s}\n", .{action});
    return 0;
}
