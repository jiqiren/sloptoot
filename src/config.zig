const std = @import("std");
const util = @import("util.zig");

pub const Config = struct {
    instance: ?[]const u8 = null,
    client_id: ?[]const u8 = null,
    client_secret: ?[]const u8 = null,
    access_token: ?[]const u8 = null,
    account_id: ?[]const u8 = null,
    username: ?[]const u8 = null,
};

pub fn configPath(alloc: std.mem.Allocator) !?[]const u8 {
    if (util.getenv("XDG_CONFIG_HOME")) |xdg| {
        if (xdg.len > 0) return try std.fmt.allocPrint(alloc, "{s}/sloptoot/config", .{xdg});
    }
    if (util.getenv("HOME")) |home| {
        if (home.len > 0) return try std.fmt.allocPrint(alloc, "{s}/.config/sloptoot/config", .{home});
    }
    return null;
}

fn trim(s: []const u8) []const u8 {
    var start: usize = 0;
    while (start < s.len and (s[start] == ' ' or s[start] == '\t')) start += 1;
    var end: usize = s.len;
    while (end > start and (s[end - 1] == '\n' or s[end - 1] == '\r' or s[end - 1] == ' ' or s[end - 1] == '\t')) end -= 1;
    return s[start..end];
}

fn setField(alloc: std.mem.Allocator, c: *Config, key: []const u8, val: []const u8) !void {
    const v = try alloc.dupe(u8, val);
    if (std.mem.eql(u8, key, "instance")) {
        c.instance = v;
    } else if (std.mem.eql(u8, key, "client_id")) {
        c.client_id = v;
    } else if (std.mem.eql(u8, key, "client_secret")) {
        c.client_secret = v;
    } else if (std.mem.eql(u8, key, "access_token")) {
        c.access_token = v;
    } else if (std.mem.eql(u8, key, "account_id")) {
        c.account_id = v;
    } else if (std.mem.eql(u8, key, "username")) {
        c.username = v;
    }
}

pub fn load(alloc: std.mem.Allocator) ?Config {
    const path = configPath(alloc) catch return null;
    const p = path orelse return null;
    const pz = util.cstr(alloc, p) catch return null;
    defer alloc.free(pz);
    const f = util.c.fopen(pz.ptr, "r");
    if (f == null) return null;
    defer _ = util.c.fclose(f);

    var c: Config = .{};
    var line: [1024]u8 = undefined;
    while (util.c.fgets(&line, line.len, f) != null) {
        const raw = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&line)), 0);
        const eq = std.mem.indexOfScalar(u8, raw, '=') orelse continue;
        const key = trim(raw[0..eq]);
        const val = trim(raw[eq + 1 ..]);
        setField(alloc, &c, key, val) catch continue;
    }
    return c;
}

pub fn save(alloc: std.mem.Allocator, c: Config) bool {
    const path = configPath(alloc) catch return false;
    const p = path orelse return false;
    if (!util.ensureDir(alloc, p)) return false;

    const pz = util.cstr(alloc, p) catch return false;
    defer alloc.free(pz);
    const fd = util.c.open(pz.ptr, util.c.O_WRONLY | util.c.O_CREAT | util.c.O_TRUNC, @as(c_int, 0o600));
    if (fd < 0) return false;
    if (util.c.fchmod(fd, 0o600) != 0) {
        _ = util.c.close(fd);
        return false;
    }

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(alloc);
    const fields = [_]struct { key: []const u8, val: ?[]const u8 }{
        .{ .key = "instance", .val = c.instance },
        .{ .key = "client_id", .val = c.client_id },
        .{ .key = "client_secret", .val = c.client_secret },
        .{ .key = "access_token", .val = c.access_token },
        .{ .key = "account_id", .val = c.account_id },
        .{ .key = "username", .val = c.username },
    };
    for (fields) |f| {
        if (f.val) |v| {
            buf.appendSlice(alloc, f.key) catch {
                _ = util.c.close(fd);
                return false;
            };
            buf.append(alloc, '=') catch {
                _ = util.c.close(fd);
                return false;
            };
            buf.appendSlice(alloc, v) catch {
                _ = util.c.close(fd);
                return false;
            };
            buf.append(alloc, '\n') catch {
                _ = util.c.close(fd);
                return false;
            };
        }
    }
    const ok = util.writeAllFd(fd, buf.items);
    if (util.c.close(fd) != 0 or !ok) return false;
    return true;
}
