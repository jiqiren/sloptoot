const std = @import("std");
const util = @import("util.zig");
const status_mod = @import("status.zig");
const c = util.c;

const Status = status_mod.Status;
const MediaAtt = status_mod.MediaAtt;

pub const Cache = struct {
    db: ?*c.sqlite3 = null,
    path: ?[]const u8 = null,
};

fn cachePath(alloc: std.mem.Allocator) !?[]const u8 {
    if (util.getenv("XDG_CACHE_HOME")) |xdg| {
        if (xdg.len > 0) return try std.fmt.allocPrint(alloc, "{s}/sloptoot/cache.db", .{xdg});
    }
    if (util.getenv("HOME")) |home| {
        if (home.len > 0) return try std.fmt.allocPrint(alloc, "{s}/.cache/sloptoot/cache.db", .{home});
    }
    return null;
}

fn legacyCachePath(alloc: std.mem.Allocator) !?[]const u8 {
    if (util.getenv("XDG_CONFIG_HOME")) |xdg| {
        if (xdg.len > 0) return try std.fmt.allocPrint(alloc, "{s}/sloptoot/cache.db", .{xdg});
    }
    if (util.getenv("HOME")) |home| {
        if (home.len > 0) return try std.fmt.allocPrint(alloc, "{s}/.config/sloptoot/cache.db", .{home});
    }
    return null;
}

fn pathExists(alloc: std.mem.Allocator, path: []const u8) bool {
    const p = util.cstr(alloc, path) catch return false;
    defer alloc.free(p);
    return c.access(p.ptr, c.F_OK) == 0;
}

fn migrateCacheDb(alloc: std.mem.Allocator, new_path: []const u8) void {
    const old_path = (legacyCachePath(alloc) catch return) orelse return;
    if (pathExists(alloc, new_path) or !pathExists(alloc, old_path)) return;
    _ = util.ensureDir(alloc, new_path);

    const old_z = util.cstr(alloc, old_path) catch return;
    defer alloc.free(old_z);
    const new_z = util.cstr(alloc, new_path) catch return;
    defer alloc.free(new_z);

    if (c.rename(old_z.ptr, new_z.ptr) == 0) {
        if (std.mem.lastIndexOfScalar(u8, old_path, '/')) |slash| {
            if (slash > 0) {
                const dir_z = util.cstr(alloc, old_path[0..slash]) catch return;
                defer alloc.free(dir_z);
                _ = c.rmdir(dir_z.ptr);
            }
        }
    } else if (@as(c_int, @intCast(@intFromEnum(std.c.errno(-1)))) == c.EXDEV) {
        if (util.readFileAlloc(alloc, old_path)) |data| {
            if (util.writeFileAtomic(alloc, new_path, data)) {
                _ = c.unlink(old_z.ptr);
            }
        }
    }
}

fn prepare(db: *c.sqlite3, sql: []const u8) ?*c.sqlite3_stmt {
    var st: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, sql.ptr, @intCast(sql.len), &st, null) != c.SQLITE_OK) return null;
    return st;
}

fn bindText(st: *c.sqlite3_stmt, idx: c_int, s: []const u8) void {
    const z: []const u8 = if (s.len == 0) "" else s;
    _ = c.sqlite3_bind_text(st, idx, z.ptr, @intCast(s.len), null);
}

fn bindTextOpt(st: *c.sqlite3_stmt, idx: c_int, s: ?[]const u8) void {
    if (s) |v| {
        bindText(st, idx, v);
    } else {
        _ = c.sqlite3_bind_null(st, idx);
    }
}

fn columnText(st: *c.sqlite3_stmt, col: c_int) []const u8 {
    const p = c.sqlite3_column_text(st, col);
    if (p == null) return "";
    return std.mem.span(@as([*:0]const u8, @ptrCast(p)));
}

fn dupCol(alloc: std.mem.Allocator, st: *c.sqlite3_stmt, col: c_int) []const u8 {
    return alloc.dupe(u8, columnText(st, col)) catch "";
}

fn execSql(db: *c.sqlite3, sql: []const u8) bool {
    return c.sqlite3_exec(db, sql.ptr, null, null, null) == c.SQLITE_OK;
}

fn execBind(db: *c.sqlite3, sql: []const u8, v: []const u8) void {
    const st = prepare(db, sql) orelse return;
    defer _ = c.sqlite3_finalize(st);
    bindText(st, 1, v);
    _ = c.sqlite3_step(st);
}

fn openOnce(alloc: std.mem.Allocator, path: []const u8) ?*c.sqlite3 {
    const pz = util.cstr(alloc, path) catch return null;
    defer alloc.free(pz);

    var db: ?*c.sqlite3 = null;
    if (c.sqlite3_open(pz.ptr, &db) != c.SQLITE_OK or db == null) {
        if (db != null) _ = c.sqlite3_close(db);
        return null;
    }
    const handle = db.?;

    const schema =
        "CREATE TABLE IF NOT EXISTS statuses(" ++
        " id TEXT PRIMARY KEY," ++
        " created_at TEXT, account TEXT, content TEXT," ++
        " reblog_of TEXT);" ++
        "CREATE TABLE IF NOT EXISTS status_media(" ++
        " status_id TEXT NOT NULL, pos INTEGER NOT NULL," ++
        " mime TEXT, url TEXT, preview TEXT, description TEXT, type TEXT," ++
        " PRIMARY KEY(status_id, pos));" ++
        "CREATE TABLE IF NOT EXISTS timeline_statuses(" ++
        " type TEXT NOT NULL, id TEXT NOT NULL," ++
        " PRIMARY KEY(type, id));" ++
        "CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT);";
    if (!execSql(handle, schema)) {
        _ = c.sqlite3_close(handle);
        return null;
    }

    var has_avatar = false;
    if (prepare(handle, "PRAGMA table_info(statuses);")) |st| {
        defer _ = c.sqlite3_finalize(st);
        while (c.sqlite3_step(st) == c.SQLITE_ROW) {
            if (std.mem.eql(u8, columnText(st, 1), "avatar")) has_avatar = true;
        }
    }
    if (!has_avatar) {
        _ = execSql(handle, "ALTER TABLE statuses ADD COLUMN avatar TEXT;");
    }
    return handle;
}

pub fn open(alloc: std.mem.Allocator) ?Cache {
    const path = (cachePath(alloc) catch return null) orelse return null;
    migrateCacheDb(alloc, path);
    _ = util.ensureDir(alloc, path);

    var db = openOnce(alloc, path);
    if (db == null) {
        if (util.cstr(alloc, path)) |pz| {
            defer alloc.free(pz);
            _ = c.unlink(pz.ptr);
        } else |_| {}
        db = openOnce(alloc, path);
    }
    const handle = db orelse return null;
    return .{ .db = handle, .path = path };
}

pub fn close(cache: *Cache) void {
    if (cache.db) |db| _ = c.sqlite3_close(db);
    cache.db = null;
    cache.path = null;
}

fn storeStatusRow(cache: *Cache, s: Status, reblog_of: ?[]const u8, avatar: []const u8) void {
    const db = cache.db orelse return;
    const st = prepare(db, "INSERT OR REPLACE INTO statuses(id, created_at, account, content, reblog_of, avatar) VALUES(?1,?2,?3,?4,?5,?6);") orelse return;
    defer _ = c.sqlite3_finalize(st);
    bindText(st, 1, s.id orelse "");
    bindText(st, 2, s.created_at orelse "");
    bindText(st, 3, s.accountAcct());
    bindText(st, 4, s.content orelse "");
    bindTextOpt(st, 5, reblog_of);
    bindText(st, 6, avatar);
    _ = c.sqlite3_step(st);
}

fn storeMedia(cache: *Cache, s: Status) void {
    const db = cache.db orelse return;
    const id = s.id orelse "";
    if (id.len == 0) return;
    execBind(db, "DELETE FROM status_media WHERE status_id=?1;", id);
    if (s.media.len == 0) return;
    for (s.media, 0..) |att, i| {
        const st = prepare(db, "INSERT OR REPLACE INTO status_media(status_id, pos, mime, url, preview, description, type) VALUES(?1,?2,?3,?4,?5,?6,?7);") orelse continue;
        defer _ = c.sqlite3_finalize(st);
        bindText(st, 1, id);
        _ = c.sqlite3_bind_int(st, 2, @intCast(i));
        bindText(st, 3, att.mime_type orelse "");
        bindText(st, 4, att.url orelse "");
        bindText(st, 5, att.preview_url orelse "");
        bindText(st, 6, att.description orelse "");
        bindText(st, 7, att.type orelse "");
        _ = c.sqlite3_step(st);
    }
}

fn writeTimelineMember(cache: *Cache, id: []const u8, type_: []const u8) void {
    const db = cache.db orelse return;
    const st = prepare(db, "INSERT OR IGNORE INTO timeline_statuses(type,id) VALUES(?1,?2);") orelse return;
    defer _ = c.sqlite3_finalize(st);
    bindText(st, 1, type_);
    bindText(st, 2, id);
    _ = c.sqlite3_step(st);
}

fn writeStatus(cache: *Cache, s: Status, type_: []const u8) void {
    storeStatusRow(cache, s, null, s.accountAvatar());
    storeMedia(cache, s);
    writeTimelineMember(cache, s.id orelse "", type_);
}

fn statusToDb(cache: *Cache, s: Status, type_: []const u8) void {
    if (s.reblog) |inner| {
        storeStatusRow(cache, inner.*, null, inner.accountAvatar());
        storeMedia(cache, inner.*);
        const inner_id = inner.id orelse "";
        storeStatusRow(cache, s, if (inner_id.len > 0) inner_id else null, s.accountAvatar());
        writeTimelineMember(cache, s.id orelse "", type_);
    } else {
        writeStatus(cache, s, type_);
    }
}

pub fn storeStatuses(cache: *Cache, statuses: []const Status, type_: []const u8) void {
    for (statuses) |s| statusToDb(cache, s, type_);
}

pub fn storeStatus(cache: *Cache, s: Status) void {
    const db = cache.db orelse return;
    _ = db;
    if (s.reblog) |inner| {
        storeStatusRow(cache, inner.*, null, inner.accountAvatar());
        storeMedia(cache, inner.*);
        const inner_id = inner.id orelse "";
        storeStatusRow(cache, s, if (inner_id.len > 0) inner_id else null, s.accountAvatar());
    } else {
        storeStatusRow(cache, s, null, s.accountAvatar());
        storeMedia(cache, s);
    }
}

pub fn plainText(alloc: std.mem.Allocator, src: []const u8) []u8 {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    var in_tag = false;
    var i: usize = 0;
    while (i < src.len) {
        const ch = src[i];
        if (ch == '<') {
            in_tag = true;
            i += 1;
            continue;
        }
        if (ch == '>') {
            in_tag = false;
            i += 1;
            continue;
        }
        if (in_tag) {
            i += 1;
            continue;
        }
        if (ch == '&') {
            if (std.mem.startsWith(u8, src[i..], "&amp;")) {
                out.append(alloc, '&') catch return "";
                i += 5;
                continue;
            }
            if (std.mem.startsWith(u8, src[i..], "&lt;")) {
                out.append(alloc, '<') catch return "";
                i += 4;
                continue;
            }
            if (std.mem.startsWith(u8, src[i..], "&gt;")) {
                out.append(alloc, '>') catch return "";
                i += 4;
                continue;
            }
            if (std.mem.startsWith(u8, src[i..], "&quot;")) {
                out.append(alloc, '"') catch return "";
                i += 6;
                continue;
            }
            if (std.mem.startsWith(u8, src[i..], "&apos;")) {
                out.append(alloc, '\'') catch return "";
                i += 6;
                continue;
            }
            if (std.mem.startsWith(u8, src[i..], "&#39;")) {
                out.append(alloc, '\'') catch return "";
                i += 5;
                continue;
            }
        }
        out.append(alloc, ch) catch return "";
        i += 1;
    }
    return out.toOwnedSlice(alloc) catch "";
}

pub fn terminalRows() i32 {
    var ws: c.struct_winsize = std.mem.zeroes(c.struct_winsize);
    if (c.ioctl(c.STDOUT_FILENO, c.TIOCGWINSZ, &ws) == 0 and ws.ws_row > 0) return @intCast(ws.ws_row);
    return 24;
}

pub fn terminalCols() usize {
    var ws: c.struct_winsize = std.mem.zeroes(c.struct_winsize);
    if (c.ioctl(c.STDOUT_FILENO, c.TIOCGWINSZ, &ws) == 0 and ws.ws_col > 0) return @intCast(ws.ws_col);
    return 80;
}

fn utf8Decode(s: []const u8, len: *usize) u32 {
    const c0 = s[0];
    if (c0 < 0x80) {
        len.* = 1;
        return c0;
    }
    var n: usize = 1;
    var cp: u32 = 0;
    if ((c0 & 0xE0) == 0xC0) {
        n = 2;
        cp = c0 & 0x1F;
    } else if ((c0 & 0xF0) == 0xE0) {
        n = 3;
        cp = c0 & 0x0F;
    } else if ((c0 & 0xF8) == 0xF0) {
        n = 4;
        cp = c0 & 0x07;
    } else {
        len.* = 1;
        return c0;
    }
    var i: usize = 1;
    while (i < n) : (i += 1) {
        if (i >= s.len) {
            len.* = 1;
            return c0;
        }
        const cont = s[i];
        if ((cont & 0xC0) != 0x80) {
            len.* = 1;
            return c0;
        }
        cp = (cp << 6) | (cont & 0x3F);
    }
    len.* = n;
    return cp;
}

fn charDispWidth(cp: u32) u32 {
    if (cp == 0) return 0;
    if (cp >= 0x0300 and cp <= 0x036F) return 0;
    if (cp >= 0x1AB0 and cp <= 0x1AFF) return 0;
    if (cp >= 0x1DC0 and cp <= 0x1DFF) return 0;
    if (cp >= 0x20D0 and cp <= 0x20FF) return 0;
    if (cp >= 0xFE20 and cp <= 0xFE2F) return 0;
    if ((cp >= 0x1100 and cp <= 0x115F) or
        (cp >= 0x2E80 and cp <= 0x303E) or
        (cp >= 0x3041 and cp <= 0x33FF) or
        (cp >= 0x3400 and cp <= 0x4DBF) or
        (cp >= 0x4E00 and cp <= 0x9FFF) or
        (cp >= 0xA000 and cp <= 0xA4CF) or
        (cp >= 0xA960 and cp <= 0xA97F) or
        (cp >= 0xAC00 and cp <= 0xD7A3) or
        (cp >= 0xF900 and cp <= 0xFAFF) or
        (cp == 0x2026) or
        (cp >= 0xFE30 and cp <= 0xFE4F) or
        (cp >= 0xFF00 and cp <= 0xFF60) or
        (cp >= 0xFFE0 and cp <= 0xFFE6) or
        (cp >= 0x1F000 and cp <= 0x1FAFF) or
        (cp >= 0x20000 and cp <= 0x3FFFD))
    {
        return 2;
    }
    return 1;
}

const ELLIPSIS = "\xE2\x80\xA6";

pub fn truncate(alloc: std.mem.Allocator, s: []const u8, cols: usize) []u8 {
    var total: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        var n: usize = 0;
        const cp = utf8Decode(s[i..], &n);
        total += charDispWidth(cp);
        i += n;
    }

    var cut = total > cols;
    const budget: usize = if (cut) (if (cols >= 2) cols - 2 else 0) else cols;

    var col: usize = 0;
    var end: usize = 0;
    i = 0;
    while (i < s.len) {
        var n: usize = 0;
        const cp = utf8Decode(s[i..], &n);
        const w = charDispWidth(cp);
        if (col + w > budget) break;
        col += w;
        i += n;
        end = i;
    }
    cut = cut or (col < total);

    const extra: usize = if (cut) ELLIPSIS.len else 0;
    const out = alloc.alloc(u8, end + extra) catch return "";
    @memcpy(out[0..end], s[0..end]);
    if (cut) @memcpy(out[end..][0..ELLIPSIS.len], ELLIPSIS);
    return out;
}

pub const Wrapped = struct {
    text: []u8,
    lines: usize,
};

pub fn wrap(alloc: std.mem.Allocator, text: []const u8, cols: usize) Wrapped {
    if (cols == 0) return .{ .text = "", .lines = 0 };
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);

    var wl: usize = 0;
    var lines: usize = 1;
    var any = false;
    var ws: ?usize = null;
    var ww: usize = 0;

    var i: usize = 0;
    while (i < text.len) {
        var n: usize = 0;
        const cp = utf8Decode(text[i..], &n);
        if (cp == ' ' or cp == '\t' or cp == '\n') {
            if (ws) |start| {
                if (wl > 0) {
                    if (wl + 1 + ww > cols) {
                        out.append(alloc, '\n') catch return .{ .text = "", .lines = 0 };
                        wl = 0;
                        lines += 1;
                    } else {
                        out.append(alloc, ' ') catch return .{ .text = "", .lines = 0 };
                        wl += 1;
                    }
                }
                out.appendSlice(alloc, text[start..i]) catch return .{ .text = "", .lines = 0 };
                wl += ww;
                any = true;
                ws = null;
                ww = 0;
            }
            if (cp == '\n') {
                out.append(alloc, '\n') catch return .{ .text = "", .lines = 0 };
                wl = 0;
                lines += 1;
            }
            i += n;
            continue;
        }
        if (ws == null) ws = i;
        ww += charDispWidth(cp);
        i += n;
    }

    if (ws) |start| {
        if (wl > 0) {
            if (wl + 1 + ww > cols) {
                out.append(alloc, '\n') catch return .{ .text = "", .lines = 0 };
                wl = 0;
                lines += 1;
            } else {
                out.append(alloc, ' ') catch return .{ .text = "", .lines = 0 };
                wl += 1;
            }
        }
        out.appendSlice(alloc, text[start..i]) catch return .{ .text = "", .lines = 0 };
        any = true;
    }

    if (!any) return .{ .text = "", .lines = 0 };
    const slice = out.toOwnedSlice(alloc) catch return .{ .text = "", .lines = 0 };
    return .{ .text = slice, .lines = lines };
}

fn parseIso8601(s: []const u8) i64 {
    var idx: usize = 0;
    const y = parseDigits(s, &idx) orelse return 0;
    if (idx >= s.len or s[idx] != '-') return 0;
    idx += 1;
    const mo = parseDigits(s, &idx) orelse return 0;
    if (idx >= s.len or s[idx] != '-') return 0;
    idx += 1;
    const d = parseDigits(s, &idx) orelse return 0;
    if (idx >= s.len or s[idx] != 'T') return 0;
    idx += 1;
    const h = parseDigits(s, &idx) orelse return 0;
    if (idx >= s.len or s[idx] != ':') return 0;
    idx += 1;
    const mi = parseDigits(s, &idx) orelse return 0;
    if (idx >= s.len or s[idx] != ':') return 0;
    idx += 1;
    const sec = parseDigits(s, &idx) orelse return 0;

    var tm: c.struct_tm = std.mem.zeroes(c.struct_tm);
    tm.tm_year = @intCast(y - 1900);
    tm.tm_mon = @intCast(mo - 1);
    tm.tm_mday = @intCast(d);
    tm.tm_hour = @intCast(h);
    tm.tm_min = @intCast(mi);
    tm.tm_sec = @intCast(sec);
    return @intCast(c.timegm(&tm));
}

fn parseDigits(s: []const u8, idx: *usize) ?i64 {
    const start = idx.*;
    var val: i64 = 0;
    while (idx.* < s.len and s[idx.*] >= '0' and s[idx.*] <= '9') {
        val = val * 10 + (s[idx.*] - '0');
        idx.* += 1;
    }
    if (idx.* == start) return null;
    return val;
}

pub fn relativeTime(iso: ?[]const u8, buf: []u8) []const u8 {
    const epoch = parseIso8601(iso orelse "");
    var t: c.time_t = 0;
    const now: i64 = @intCast(c.time(&t));
    var diff = now - epoch;
    if (diff < 0) diff = 0;
    if (diff < 60) {
        return std.fmt.bufPrint(buf, "now", .{}) catch "";
    } else if (diff < 3600) {
        return std.fmt.bufPrint(buf, "{d}m", .{@divTrunc(diff, 60)}) catch "";
    } else if (diff < 86400) {
        return std.fmt.bufPrint(buf, "{d}h", .{@divTrunc(diff, 3600)}) catch "";
    } else if (diff < 604800) {
        return std.fmt.bufPrint(buf, "{d}d", .{@divTrunc(diff, 86400)}) catch "";
    } else {
        return std.fmt.bufPrint(buf, "{d}w", .{@divTrunc(diff, 604800)}) catch "";
    }
}

fn emitRow(alloc: std.mem.Allocator, row: []const u8, wrap_lines: bool) void {
    if (wrap_lines) {
        util.outWrite(row);
        util.outWrite("\n");
        return;
    }
    const cols = terminalCols();
    const out = truncate(alloc, row, cols);
    util.outWrite(out);
    util.outWrite("\n");
}

fn printRow(alloc: std.mem.Allocator, id: []const u8, created: []const u8, content: []const u8, wrap_lines: bool) void {
    const plain = plainText(alloc, content);
    var rel_buf: [16]u8 = undefined;
    const rel = relativeTime(created, &rel_buf);
    const row = std.fmt.allocPrint(alloc, "{s}  {s}  {s}", .{ id, rel, plain }) catch return;
    emitRow(alloc, row, wrap_lines);
}

const RowData = struct {
    rel: []const u8,
    text: []const u8,
};

fn fetchRow(alloc: std.mem.Allocator, cache: *const Cache, id: []const u8) ?RowData {
    const db = cache.db orelse return null;
    const st = prepare(db, "SELECT created_at, content FROM statuses WHERE id=?1;") orelse return null;
    defer _ = c.sqlite3_finalize(st);
    bindText(st, 1, id);
    if (c.sqlite3_step(st) != c.SQLITE_ROW) return null;
    const created = columnText(st, 0);
    const content = columnText(st, 1);
    var rel_buf: [16]u8 = undefined;
    const rel = relativeTime(created, &rel_buf);
    const rel_dup = alloc.dupe(u8, rel) catch "";
    const text = plainText(alloc, content);
    return .{ .rel = rel_dup, .text = text };
}

fn printBoost(alloc: std.mem.Allocator, cache: *const Cache, id: []const u8, created: []const u8, account: []const u8, reblog_of: []const u8, wrap_lines: bool) void {
    var rel_buf: [16]u8 = undefined;
    const rel = relativeTime(created, &rel_buf);
    const row = std.fmt.allocPrint(alloc, "{s}  {s}  \xF0\x9F\x9A\x80 @{s}", .{ id, rel, account }) catch return;
    emitRow(alloc, row, wrap_lines);

    if (reblog_of.len > 0) {
        if (fetchRow(alloc, cache, reblog_of)) |rd| {
            const sub = std.fmt.allocPrint(alloc, "  \xE2\x8E\xA3  [{s}] {s}  {s}", .{ reblog_of, rd.rel, rd.text }) catch return;
            emitRow(alloc, sub, wrap_lines);
        }
    }
}

pub fn listItems(cache: *const Cache, statuses: []const Status, wrap_lines: bool) void {
    const alloc = std.heap.c_allocator;
    for (statuses) |s| {
        if (s.reblog) |inner| {
            printBoost(alloc, cache, s.id orelse "", s.created_at orelse "", s.accountAcct(), inner.id orelse "", wrap_lines);
        } else {
            printRow(alloc, s.id orelse "", s.created_at orelse "", s.content orelse "", wrap_lines);
        }
    }
}

pub fn list(cache: *const Cache, type_: []const u8, wrap_lines: bool) void {
    const db = cache.db orelse return;
    const alloc = std.heap.c_allocator;
    const st = prepare(db, "SELECT s.id, s.created_at, s.account, s.reblog_of, s.content FROM timeline_statuses t JOIN statuses s ON t.id = s.id WHERE t.type = ?1 ORDER BY s.created_at DESC;") orelse return;
    defer _ = c.sqlite3_finalize(st);
    bindText(st, 1, type_);
    while (c.sqlite3_step(st) == c.SQLITE_ROW) {
        const id = columnText(st, 0);
        const created = columnText(st, 1);
        const account = columnText(st, 2);
        const reblog_of = columnText(st, 3);
        const content = columnText(st, 4);
        if (reblog_of.len > 0) {
            printBoost(alloc, cache, id, created, account, reblog_of, wrap_lines);
        } else {
            printRow(alloc, id, created, content, wrap_lines);
        }
    }
}

const CachedRow = struct {
    created: []const u8,
    account: []const u8,
    reblog_of: []const u8,
    text: []const u8,
};

fn cachedRow(alloc: std.mem.Allocator, cache: *const Cache, id: []const u8) ?CachedRow {
    const db = cache.db orelse return null;
    const st = prepare(db, "SELECT created_at, account, content, reblog_of FROM statuses WHERE id=?1;") orelse return null;
    defer _ = c.sqlite3_finalize(st);
    bindText(st, 1, id);
    if (c.sqlite3_step(st) != c.SQLITE_ROW) return null;
    return .{
        .created = dupCol(alloc, st, 0),
        .account = dupCol(alloc, st, 1),
        .reblog_of = dupCol(alloc, st, 3),
        .text = plainText(alloc, columnText(st, 2)),
    };
}

pub fn view(cache: *const Cache, id: []const u8) bool {
    const alloc = std.heap.c_allocator;
    const row = cachedRow(alloc, cache, id) orelse return false;
    var rel_buf: [16]u8 = undefined;
    const rel = relativeTime(row.created, &rel_buf);

    if (row.reblog_of.len > 0) {
        util.outPrint(alloc, "\xF0\x9F\x9A\x80 @{s} boosted\n", .{row.account});
        if (row.created.len > 0) util.outPrint(alloc, "Boosted: {s} ({s})\n", .{ row.created, rel });
        util.outWrite("\n");
        const inner = cachedRow(alloc, cache, row.reblog_of) orelse {
            util.outWrite("(the boosted post isn't in the cache)\n");
            return true;
        };
        var irel_buf: [16]u8 = undefined;
        const irel = relativeTime(inner.created, &irel_buf);
        util.outPrint(alloc, "@{s}\n", .{inner.account});
        util.outPrint(alloc, "{s}\n", .{inner.text});
        util.outWrite("\n");
        if (inner.created.len > 0) util.outPrint(alloc, "Posted: {s} ({s})\n", .{ inner.created, irel });
        util.outPrint(alloc, "ID:     {s}\n", .{row.reblog_of});
        return true;
    }

    util.outPrint(alloc, "@{s}\n", .{row.account});
    util.outPrint(alloc, "{s}\n", .{row.text});
    util.outWrite("\n");
    if (row.created.len > 0) util.outPrint(alloc, "Posted: {s} ({s})\n", .{ row.created, rel });
    util.outPrint(alloc, "ID:     {s}\n", .{id});
    return true;
}

fn loadMedia(alloc: std.mem.Allocator, db: *c.sqlite3, id: []const u8) []MediaAtt {
    const st = prepare(db, "SELECT mime, url, preview, description, type FROM status_media WHERE status_id=?1 ORDER BY pos;") orelse return &.{};
    defer _ = c.sqlite3_finalize(st);
    bindText(st, 1, id);
    var media_list: std.ArrayList(MediaAtt) = .empty;
    defer media_list.deinit(alloc);
    while (c.sqlite3_step(st) == c.SQLITE_ROW) {
        media_list.append(alloc, .{
            .mime_type = dupCol(alloc, st, 0),
            .url = dupCol(alloc, st, 1),
            .preview_url = dupCol(alloc, st, 2),
            .description = dupCol(alloc, st, 3),
            .type = dupCol(alloc, st, 4),
        }) catch break;
    }
    return media_list.toOwnedSlice(alloc) catch &.{};
}

fn loadInner(alloc: std.mem.Allocator, db: *c.sqlite3, id: []const u8) ?Status {
    const st = prepare(db, "SELECT created_at, content, account, avatar FROM statuses WHERE id=?1;") orelse return null;
    defer _ = c.sqlite3_finalize(st);
    bindText(st, 1, id);
    if (c.sqlite3_step(st) != c.SQLITE_ROW) return null;
    var s: Status = .{};
    s.id = alloc.dupe(u8, id) catch "";
    s.created_at = dupCol(alloc, st, 0);
    s.content = dupCol(alloc, st, 1);
    s.account = .{
        .acct = dupCol(alloc, st, 2),
        .avatar = dupCol(alloc, st, 3),
    };
    s.media = loadMedia(alloc, db, id);
    return s;
}

pub fn listStatuses(alloc: std.mem.Allocator, cache: *const Cache, type_: []const u8) ?[]Status {
    const db = cache.db orelse return null;
    const st = prepare(db, "SELECT s.id, s.created_at, s.content, s.reblog_of, s.account, s.avatar FROM timeline_statuses t JOIN statuses s ON t.id = s.id WHERE t.type=?1 ORDER BY s.created_at DESC;") orelse return null;
    defer _ = c.sqlite3_finalize(st);
    bindText(st, 1, type_);
    var status_list: std.ArrayList(Status) = .empty;
    defer status_list.deinit(alloc);
    while (c.sqlite3_step(st) == c.SQLITE_ROW) {
        var s: Status = .{};
        s.id = dupCol(alloc, st, 0);
        s.created_at = dupCol(alloc, st, 1);
        s.content = dupCol(alloc, st, 2);
        const reblog_of = dupCol(alloc, st, 3);
        s.account = .{
            .acct = dupCol(alloc, st, 4),
            .avatar = dupCol(alloc, st, 5),
        };
        if (reblog_of.len > 0) {
            if (loadInner(alloc, db, reblog_of)) |inner_val| {
                const inner = alloc.create(Status) catch break;
                inner.* = inner_val;
                s.reblog = inner;
            }
        } else {
            s.media = loadMedia(alloc, db, s.id orelse "");
        }
        status_list.append(alloc, s) catch break;
    }
    return status_list.toOwnedSlice(alloc) catch null;
}

pub fn deleteStatus(cache: *Cache, id: []const u8) void {
    const db = cache.db orelse return;
    execBind(db, "DELETE FROM timeline_statuses WHERE id=?1;", id);
    execBind(db, "DELETE FROM statuses WHERE id=?1;", id);
    if (lastPostId(std.heap.c_allocator, cache)) |last| {
        if (std.mem.eql(u8, last, id)) {
            if (prepare(db, "DELETE FROM meta WHERE k='last_post_id';")) |st| {
                _ = c.sqlite3_step(st);
                _ = c.sqlite3_finalize(st);
            }
        }
    }
}

fn metaSet(cache: *Cache, k: []const u8, v: []const u8) void {
    const db = cache.db orelse return;
    const st = prepare(db, "REPLACE INTO meta(k,v) VALUES(?1,?2);") orelse return;
    defer _ = c.sqlite3_finalize(st);
    bindText(st, 1, k);
    bindText(st, 2, v);
    _ = c.sqlite3_step(st);
}

fn metaGet(alloc: std.mem.Allocator, cache: *const Cache, k: []const u8) ?[]const u8 {
    const db = cache.db orelse return null;
    const st = prepare(db, "SELECT v FROM meta WHERE k=?1;") orelse return null;
    defer _ = c.sqlite3_finalize(st);
    bindText(st, 1, k);
    if (c.sqlite3_step(st) != c.SQLITE_ROW) return null;
    return alloc.dupe(u8, columnText(st, 0)) catch null;
}

pub fn setLastType(cache: *Cache, type_: []const u8) void {
    metaSet(cache, "last_type", type_);
}

pub fn setLastPostId(cache: *Cache, id: []const u8) void {
    metaSet(cache, "last_post_id", id);
}

pub fn lastPostId(alloc: std.mem.Allocator, cache: *const Cache) ?[]const u8 {
    return metaGet(alloc, cache, "last_post_id");
}

pub fn lastType(alloc: std.mem.Allocator, cache: *const Cache) ?[]const u8 {
    return metaGet(alloc, cache, "last_type");
}
