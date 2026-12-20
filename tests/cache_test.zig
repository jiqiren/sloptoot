const std = @import("std");
const slop = @import("sloptoot");
const util = slop.util;
const cache_mod = slop.cache;
const status_mod = slop.status;

const Status = status_mod.Status;
const MediaAtt = status_mod.MediaAtt;
const c = util.c;

fn tempDir(alloc: std.mem.Allocator, tmpl: []const u8) ![]const u8 {
    var buf: [96]u8 = undefined;
    @memcpy(buf[0..tmpl.len], tmpl);
    buf[tmpl.len] = 0;
    const p = c.mkdtemp(@ptrCast(&buf));
    if (p == null) return error.MkdtempFailed;
    return alloc.dupe(u8, std.mem.span(@as([*:0]const u8, @ptrCast(p))));
}

fn setEnv(alloc: std.mem.Allocator, name: [*:0]const u8, val: []const u8) !void {
    const z = try util.cstr(alloc, val);
    _ = c.setenv(name, z.ptr, 1);
}

fn cleanup(alloc: std.mem.Allocator, dir: []const u8) void {
    const cmd = std.fmt.allocPrintSentinel(alloc, "rm -rf '{s}'", .{dir}, 0) catch return;
    _ = c.system(cmd.ptr);
}

fn queryInt(db: *c.sqlite3, sql: []const u8, col: c_int) c_int {
    var st: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, sql.ptr, @intCast(sql.len), &st, null) != c.SQLITE_OK) return -1;
    defer _ = c.sqlite3_finalize(st);
    if (c.sqlite3_step(st) == c.SQLITE_ROW) return c.sqlite3_column_int(st, col);
    return -1;
}

fn queryText(alloc: std.mem.Allocator, db: *c.sqlite3, sql: []const u8, col: c_int) ?[]const u8 {
    var st: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, sql.ptr, @intCast(sql.len), &st, null) != c.SQLITE_OK) return null;
    defer _ = c.sqlite3_finalize(st);
    if (c.sqlite3_step(st) != c.SQLITE_ROW) return null;
    const p = c.sqlite3_column_text(st, col);
    if (p == null) return null;
    return alloc.dupe(u8, std.mem.span(@as([*:0]const u8, @ptrCast(p)))) catch null;
}

test "cache store list boost media" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const dir = try tempDir(alloc, "/tmp/sloptoot-cache-test-XXXXXX");
    defer cleanup(alloc, dir);
    try setEnv(alloc, "XDG_CONFIG_HOME", dir);
    try setEnv(alloc, "XDG_CACHE_HOME", dir);

    var cache = cache_mod.open(alloc) orelse return error.OpenFailed;
    defer cache_mod.close(&cache);
    try std.testing.expect(cache_mod.lastPostId(alloc, &cache) == null);

    const media = try alloc.alloc(MediaAtt, 1);
    media[0] = .{
        .type = "image",
        .mime_type = "image/png",
        .url = "https://cdn/1.png",
        .preview_url = "https://cdn/1_small.png",
        .description = "a picture",
    };
    const s1: Status = .{
        .id = "1",
        .created_at = "2024-01-01T00:00:00.000Z",
        .content = "<p>hello &amp; goodbye</p>",
        .account = .{ .acct = "alice", .avatar_static = "https://cdn/a.png" },
        .media = media,
    };
    const s2: Status = .{
        .id = "2",
        .created_at = "2024-01-02T00:00:00.000Z",
        .content = "<p>second</p>",
        .account = .{ .acct = "bob" },
    };
    cache_mod.storeStatuses(&cache, &[_]Status{ s1, s2 }, "profile");
    cache_mod.setLastPostId(&cache, "42");

    var inner: Status = .{
        .id = "10",
        .created_at = "2024-01-03T00:00:00.000Z",
        .content = "<p>original</p>",
        .account = .{ .acct = "carol" },
    };
    const wrap: Status = .{
        .id = "50",
        .created_at = "2024-01-04T00:00:00.000Z",
        .content = "",
        .account = .{ .acct = "bob" },
        .reblog = &inner,
    };
    cache_mod.storeStatuses(&cache, &[_]Status{wrap}, "profile");
    cache_mod.close(&cache);

    var c2 = cache_mod.open(alloc) orelse return error.OpenFailed;
    defer cache_mod.close(&c2);
    const last = cache_mod.lastPostId(alloc, &c2) orelse return error.MissingLast;
    try std.testing.expectEqualStrings("42", last);

    const acct2 = queryText(alloc, c2.db.?, "SELECT account FROM statuses WHERE id='2';", 0) orelse return error.MissingRow;
    try std.testing.expectEqualStrings("bob", acct2);
    const content2 = queryText(alloc, c2.db.?, "SELECT content FROM statuses WHERE id='2';", 0) orelse return error.MissingRow;
    try std.testing.expect(content2.len > 0);

    const boost_acct = queryText(alloc, c2.db.?, "SELECT account FROM statuses WHERE id='50' AND reblog_of='10';", 0) orelse return error.MissingBoost;
    try std.testing.expectEqualStrings("bob", boost_acct);
    try std.testing.expectEqual(@as(c_int, 0), queryInt(c2.db.?, "SELECT COUNT(*) FROM timeline_statuses WHERE id='10';", 0));

    const avatar = queryText(alloc, c2.db.?, "SELECT s.avatar FROM statuses s JOIN status_media m ON s.id = m.status_id WHERE s.id='1' AND m.pos=0;", 0) orelse return error.MissingMedia;
    try std.testing.expectEqualStrings("https://cdn/a.png", avatar);
    const murl = queryText(alloc, c2.db.?, "SELECT m.url FROM statuses s JOIN status_media m ON s.id = m.status_id WHERE s.id='1' AND m.pos=0;", 0) orelse return error.MissingMedia;
    try std.testing.expectEqualStrings("https://cdn/1.png", murl);
    const mprev = queryText(alloc, c2.db.?, "SELECT m.preview FROM statuses s JOIN status_media m ON s.id = m.status_id WHERE s.id='1' AND m.pos=0;", 0) orelse return error.MissingMedia;
    try std.testing.expectEqualStrings("https://cdn/1_small.png", mprev);
    const mdesc = queryText(alloc, c2.db.?, "SELECT m.description FROM statuses s JOIN status_media m ON s.id = m.status_id WHERE s.id='1' AND m.pos=0;", 0) orelse return error.MissingMedia;
    try std.testing.expectEqualStrings("a picture", mdesc);

    const rebuilt = cache_mod.listStatuses(alloc, &c2, "profile") orelse return error.RebuildFailed;
    var found = false;
    for (rebuilt) |st| {
        if (st.id) |id| {
            if (std.mem.eql(u8, id, "1")) {
                const av = st.account.?.avatar orelse "";
                try std.testing.expectEqualStrings("https://cdn/a.png", av);
                try std.testing.expect(st.media.len == 1);
                try std.testing.expectEqualStrings("https://cdn/1.png", st.media[0].url.?);
                found = true;
            }
        }
    }
    try std.testing.expect(found);
}

test "cache delete clears anchor" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const dir = try tempDir(alloc, "/tmp/sloptoot-cache-del-XXXXXX");
    defer cleanup(alloc, dir);
    try setEnv(alloc, "XDG_CONFIG_HOME", dir);
    try setEnv(alloc, "XDG_CACHE_HOME", dir);

    var cache = cache_mod.open(alloc) orelse return error.OpenFailed;
    defer cache_mod.close(&cache);

    const s: Status = .{
        .id = "99",
        .created_at = "2024-03-01T00:00:00.000Z",
        .content = "<p>obsolete</p>",
        .account = .{ .acct = "alice" },
    };
    cache_mod.storeStatuses(&cache, &[_]Status{s}, "profile");
    cache_mod.setLastPostId(&cache, "99");
    cache_mod.deleteStatus(&cache, "99");

    try std.testing.expectEqual(@as(c_int, 0), queryInt(cache.db.?, "SELECT COUNT(*) FROM statuses WHERE id='99';", 0));
    try std.testing.expect(cache_mod.lastPostId(alloc, &cache) == null);
}

test "cache migrates legacy db" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const root = try tempDir(alloc, "/tmp/sloptoot-cache-migrate-XXXXXX");
    defer cleanup(alloc, root);
    const cfg_dir = try std.fmt.allocPrint(alloc, "{s}/config", .{root});
    const cch_dir = try std.fmt.allocPrint(alloc, "{s}/cache", .{root});
    const legacy = try std.fmt.allocPrint(alloc, "{s}/sloptoot/cache.db", .{cfg_dir});
    const newpath = try std.fmt.allocPrint(alloc, "{s}/sloptoot/cache.db", .{cch_dir});
    try std.testing.expect(util.ensureDir(alloc, legacy));

    const legacy_z = try util.cstr(alloc, legacy);
    var db: ?*c.sqlite3 = null;
    try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(legacy_z.ptr, &db));
    const schema = "CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT);INSERT INTO meta VALUES('last_post_id','123');";
    try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, schema.ptr, null, null, null));
    _ = c.sqlite3_close(db);

    try setEnv(alloc, "XDG_CONFIG_HOME", cfg_dir);
    try setEnv(alloc, "XDG_CACHE_HOME", cch_dir);

    var cache = cache_mod.open(alloc) orelse return error.OpenFailed;
    defer cache_mod.close(&cache);
    const last = cache_mod.lastPostId(alloc, &cache) orelse return error.MissingLast;
    try std.testing.expectEqualStrings("123", last);

    const legacy_z2 = try util.cstr(alloc, legacy);
    const new_z = try util.cstr(alloc, newpath);
    try std.testing.expect(c.access(legacy_z2.ptr, c.F_OK) != 0);
    try std.testing.expect(c.access(new_z.ptr, c.F_OK) == 0);
}

test "cache wrap and truncate" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var w = cache_mod.wrap(alloc, "aaa bbb ccc ddd", 8);
    try std.testing.expectEqual(@as(usize, 2), w.lines);
    try std.testing.expectEqualStrings("aaa bbb\nccc ddd", w.text);

    w = cache_mod.wrap(alloc, "aa bb cccccc", 7);
    try std.testing.expectEqual(@as(usize, 2), w.lines);
    try std.testing.expectEqualStrings("aa bb\ncccccc", w.text);

    w = cache_mod.wrap(alloc, "one\ntwo", 80);
    try std.testing.expectEqual(@as(usize, 2), w.lines);
    try std.testing.expectEqualStrings("one\ntwo", w.text);

    w = cache_mod.wrap(alloc, "supercalifragilistic", 4);
    try std.testing.expectEqual(@as(usize, 1), w.lines);

    const t1 = cache_mod.truncate(alloc, "ab\xEF\x80\x80 def", 80);
    try std.testing.expectEqualStrings("ab\xEF\x80\x80 def", t1);
    const t2 = cache_mod.truncate(alloc, "hello world", 6);
    try std.testing.expectEqualStrings("hell\xE2\x80\xA6", t2);
    const t3 = cache_mod.truncate(alloc, "short", 80);
    try std.testing.expectEqualStrings("short", t3);
}
