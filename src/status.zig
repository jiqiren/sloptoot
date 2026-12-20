const std = @import("std");
const util = @import("util.zig");

pub const MediaAtt = struct {
    mime_type: ?[]const u8 = null,
    url: ?[]const u8 = null,
    preview_url: ?[]const u8 = null,
    description: ?[]const u8 = null,
    type: ?[]const u8 = null,
};

pub const Account = struct {
    acct: ?[]const u8 = null,
    display_name: ?[]const u8 = null,
    avatar_static: ?[]const u8 = null,
    avatar: ?[]const u8 = null,

    pub fn avatarUrl(self: Account) ?[]const u8 {
        if (self.avatar_static) |a| {
            if (a.len > 0) return a;
        }
        if (self.avatar) |a| {
            if (a.len > 0) return a;
        }
        return null;
    }
};

pub const Status = struct {
    id: ?[]const u8 = null,
    created_at: ?[]const u8 = null,
    content: ?[]const u8 = null,
    url: ?[]const u8 = null,
    visibility: ?[]const u8 = null,
    reblogs_count: i64 = 0,
    favourites_count: i64 = 0,
    replies_count: i64 = 0,
    application_name: ?[]const u8 = null,
    account: ?Account = null,
    media: []MediaAtt = &.{},
    reblog: ?*Status = null,

    pub fn isBoost(self: Status) bool {
        return self.reblog != null;
    }

    pub fn accountAcct(self: Status) []const u8 {
        if (self.account) |a| return a.acct orelse "";
        return "";
    }

    pub fn accountAvatar(self: Status) []const u8 {
        if (self.account) |a| return a.avatarUrl() orelse "";
        return "";
    }

    pub fn parse(alloc: std.mem.Allocator, v: std.json.Value) !Status {
        const obj = util.jsonObj(v) orelse return error.InvalidStatus;
        var s: Status = .{};
        s.id = util.jsonStr(obj, "id");
        s.created_at = util.jsonStr(obj, "created_at");
        s.content = util.jsonStr(obj, "content");
        s.url = util.jsonStr(obj, "url");
        s.visibility = util.jsonStr(obj, "visibility");
        s.reblogs_count = util.jsonInt(obj, "reblogs_count");
        s.favourites_count = util.jsonInt(obj, "favourites_count");
        s.replies_count = util.jsonInt(obj, "replies_count");

        if (obj.get("account")) |av| {
            if (util.jsonObj(av)) |ao| {
                s.account = .{
                    .acct = util.jsonStr(ao, "acct"),
                    .display_name = util.jsonStr(ao, "display_name"),
                    .avatar_static = util.jsonStr(ao, "avatar_static"),
                    .avatar = util.jsonStr(ao, "avatar"),
                };
            }
        }

        if (obj.get("application")) |appv| {
            if (util.jsonObj(appv)) |appo| {
                s.application_name = util.jsonStr(appo, "name");
            }
        }

        if (obj.get("media_attachments")) |mv| {
            if (util.jsonArray(mv)) |arr| {
                const list = try alloc.alloc(MediaAtt, arr.len);
                for (arr, 0..) |item, i| {
                    if (util.jsonObj(item)) |mo| {
                        list[i] = .{
                            .mime_type = util.jsonStr(mo, "mime_type"),
                            .url = util.jsonStr(mo, "url"),
                            .preview_url = util.jsonStr(mo, "preview_url"),
                            .description = util.jsonStr(mo, "description"),
                            .type = util.jsonStr(mo, "type"),
                        };
                    } else {
                        list[i] = .{};
                    }
                }
                s.media = list;
            }
        }

        if (obj.get("reblog")) |rv| {
            if (util.jsonObj(rv) != null) {
                const inner = try alloc.create(Status);
                inner.* = try Status.parse(alloc, rv);
                s.reblog = inner;
            }
        }
        return s;
    }

    pub fn parseArray(alloc: std.mem.Allocator, root: std.json.Value) ![]Status {
        const arr = util.jsonArray(root) orelse return error.NotArray;
        const list = try alloc.alloc(Status, arr.len);
        for (arr, 0..) |item, i| {
            list[i] = try Status.parse(alloc, item);
        }
        return list;
    }
};
