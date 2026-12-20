const std = @import("std");
const util = @import("util.zig");
const config = @import("config.zig");
const http = @import("http.zig");
const cache_mod = @import("cache.zig");
const status_mod = @import("status.zig");
const image_mod = @import("image.zig");
const kitty = @import("kitty.zig");
const media_cache = @import("media_cache.zig");

const Cache = cache_mod.Cache;
const Config = config.Config;
const Status = status_mod.Status;
const MediaAtt = status_mod.MediaAtt;

const PAGE_LIMIT = 40;

pub fn attachmentIsImage(att: MediaAtt) bool {
    if (att.mime_type) |mime| {
        return std.mem.eql(u8, mime, "image/png") or
            std.mem.eql(u8, mime, "image/jpeg") or
            std.mem.eql(u8, mime, "image/jpg") or
            std.mem.eql(u8, mime, "image/gif") or
            std.mem.eql(u8, mime, "image/webp");
    }
    const url = att.url orelse return false;
    const dot = std.mem.lastIndexOfScalar(u8, url, '.') orelse return false;
    const ext = url[dot..];
    return std.ascii.eqlIgnoreCase(ext, ".png") or
        std.ascii.eqlIgnoreCase(ext, ".jpg") or
        std.ascii.eqlIgnoreCase(ext, ".jpeg") or
        std.ascii.eqlIgnoreCase(ext, ".gif") or
        std.ascii.eqlIgnoreCase(ext, ".webp");
}

fn attachmentUrl(att: MediaAtt) ?[]const u8 {
    if (att.preview_url) |u| {
        if (u.len > 0) return u;
    }
    if (att.url) |u| {
        if (u.len > 0) return u;
    }
    return null;
}

fn loadImageUrl(io: std.Io, alloc: std.mem.Allocator, url: []const u8) ?image_mod.Image {
    if (url.len == 0) return null;
    const data = media_cache.fetch(io, alloc, url) orelse return null;
    defer alloc.free(data);
    return image_mod.decode(alloc, data);
}

fn fetchPage(io: std.Io, alloc: std.mem.Allocator, cfg: *const Config, base: []const u8, max_id: ?[]const u8) ?[]Status {
    const url = if (max_id) |m| blk: {
        const e = http.urlencode(alloc, m) catch return null;
        break :blk std.fmt.allocPrint(alloc, "{s}?limit={d}&max_id={s}", .{ base, PAGE_LIMIT, e }) catch return null;
    } else std.fmt.allocPrint(alloc, "{s}?limit={d}", .{ base, PAGE_LIMIT }) catch return null;

    const resp = http.get(io, alloc, url, cfg.access_token) orelse {
        util.errPrint("error: network request failed\n", .{});
        return null;
    };
    if (resp.status < 200 or resp.status >= 300) {
        util.errPrint("error: HTTP {d}\n", .{resp.status});
        if (resp.body.len > 0) util.errPrint("{s}\n", .{resp.body});
        return null;
    }
    const root = util.jsonParse(alloc, resp.body) orelse return null;
    if (util.jsonArray(root) == null) return alloc.alloc(Status, 0) catch null;
    return Status.parseArray(alloc, root) catch null;
}

fn statusLines(s: Status) usize {
    return if (s.isBoost()) 2 else 1;
}

fn arrayLines(statuses: []const Status) usize {
    var n: usize = 0;
    for (statuses) |s| n += statusLines(s);
    return n;
}

const Line = struct {
    text: []u8,
    lines: u32,
};

fn makeLine(alloc: std.mem.Allocator, prefix: []const u8, text: []const u8, width: usize) Line {
    const pl = prefix.len;
    const w = if (width > pl) width - pl else 1;
    const tw = cache_mod.wrap(alloc, text, w);
    const out = std.fmt.allocPrint(alloc, "{s}{s}", .{ prefix, tw.text }) catch return .{ .text = "", .lines = 1 };
    var n: u32 = 1;
    for (out) |ch| {
        if (ch == '\n') n += 1;
    }
    return .{ .text = out, .lines = n };
}

fn printLineGutter(alloc: std.mem.Allocator, s: []const u8, gutter: usize) void {
    const n = s.len;
    var line_start: usize = 0;
    while (line_start <= n) {
        var g: usize = 0;
        while (g < gutter) : (g += 1) util.outWrite(" ");
        var end: usize = n;
        var i: usize = line_start;
        while (i < n) : (i += 1) {
            if (s[i] == '\n') {
                end = i;
                break;
            }
        }
        util.outWrite(s[line_start..end]);
        util.outWrite("\n");
        if (end >= n) break;
        line_start = end + 1;
    }
    _ = alloc;
}

const AttState = struct {
    im: ?image_mod.Image = null,
    ok: bool = false,
    cols: u32 = 0,
    rows: u32 = 0,
};

fn lsRenderItems(io: std.Io, alloc: std.mem.Allocator, statuses: []const Status, wrap_lines: bool) void {
    _ = wrap_lines;
    var tcols: u32 = @intCast(cache_mod.terminalCols());
    if (tcols < 8) tcols = 8;

    var rows_target: i32 = cache_mod.terminalRows() - 2;
    if (rows_target < 1) rows_target = 1;
    const rows_target_u: u32 = @intCast(rows_target);
    var used: u32 = 0;

    var cw: u32 = 8;
    var ch: u32 = 16;
    kitty.cellSize(&cw, &ch);

    var gutter: u32 = (2 * ch + cw - 1) / cw + 1;
    if (gutter < 3) gutter = 3;
    if (gutter > tcols - 1) gutter = tcols - 1;
    const text_w: usize = tcols - gutter;

    for (statuses) |s| {
        const is_boost = s.isBoost();
        const detail: *const Status = if (is_boost) s.reblog.? else &s;

        var rel_buf: [16]u8 = undefined;
        const rel: []const u8 = if (s.created_at) |created| cache_mod.relativeTime(created, &rel_buf) else "";

        var prefix1: []u8 = undefined;
        var text1: []u8 = undefined;
        var prefix2: []u8 = undefined;
        var text2: []u8 = undefined;
        if (is_boost) {
            const bhandle = s.accountAcct();
            prefix1 = std.fmt.allocPrint(alloc, "{s}  {s}  \xF0\x9F\x9A\x80 @{s}", .{ s.id orelse "", rel, bhandle }) catch "";
            text1 = "";
            var irel_buf: [16]u8 = undefined;
            const irel: []const u8 = if (detail.created_at) |icreated| cache_mod.relativeTime(icreated, &irel_buf) else "";
            prefix2 = std.fmt.allocPrint(alloc, "  \xE2\x8E\xA3  [{s}] {s}  ", .{ detail.id orelse "", irel }) catch "";
            text2 = cache_mod.plainText(alloc, detail.content orelse "");
        } else {
            prefix1 = std.fmt.allocPrint(alloc, "{s}  {s}  ", .{ s.id orelse "", rel }) catch "";
            text1 = cache_mod.plainText(alloc, detail.content orelse "");
            prefix2 = "";
            text2 = "";
        }

        const line1 = makeLine(alloc, prefix1, text1, text_w);
        const line2 = if (is_boost) makeLine(alloc, prefix2, text2, text_w) else Line{ .text = "", .lines = 0 };
        const text_rows: u32 = line1.lines + line2.lines;

        var av: ?image_mod.Image = null;
        if (s.account) |acct| {
            if (acct.avatarUrl()) |avurl| av = loadImageUrl(io, alloc, avurl);
        }
        const av_ok = av != null;
        const av_rows: u32 = if (av_ok) 2 else 0;

        var nimg: usize = 0;
        for (detail.media) |att| {
            if (attachmentIsImage(att)) nimg += 1;
        }
        const atts: []AttState = if (nimg > 0) (alloc.alloc(AttState, nimg) catch &.{}) else &.{};
        var natt: usize = 0;
        var att_rows: u32 = 0;
        var att_rmax: u32 = @intCast(@divTrunc(rows_target_u * 2, 5));
        if (att_rmax < 4) att_rmax = 4;
        for (detail.media) |att| {
            if (!attachmentIsImage(att)) continue;
            if (natt >= atts.len) break;
            if (attachmentUrl(att)) |u| {
                if (loadImageUrl(io, alloc, u)) |im_val| {
                    atts[natt].im = im_val;
                    image_mod.fitAspect(&atts[natt].im.?, tcols - 1, att_rmax, cw, ch, &atts[natt].cols, &atts[natt].rows);
                    atts[natt].ok = true;
                    if (atts[natt].cols < 1) atts[natt].cols = 1;
                    if (atts[natt].rows < 1) atts[natt].rows = 1;
                    att_rows += atts[natt].rows;
                }
            }
            natt += 1;
        }

        const block: u32 = @max(text_rows, av_rows) + att_rows + 1;
        if (used > 0 and used + block > rows_target_u) {
            if (av) |*a| image_mod.free(alloc, a);
            for (atts) |*st| {
                if (st.im) |*im| image_mod.free(alloc, im);
            }
            break;
        }

        if (av) |*a| {
            var ac: u32 = 0;
            var ar: u32 = 0;
            image_mod.fitAspect(a, if (gutter > 0) gutter - 1 else 1, av_rows, cw, ch, &ac, &ar);
            if (ac < 1) ac = 1;
            _ = kitty.render(alloc, a, ac, ar, true);
        }
        printLineGutter(alloc, line1.text, gutter);
        if (is_boost) printLineGutter(alloc, line2.text, gutter);
        if (av_rows > text_rows) {
            var k: u32 = text_rows;
            while (k < av_rows) : (k += 1) util.outWrite("\n");
        }
        for (atts) |*st| {
            if (!st.ok) continue;
            if (st.im) |*im| _ = kitty.render(alloc, im, st.cols, st.rows, false);
        }
        util.outWrite("\n");

        used += block;
        if (av) |*a| image_mod.free(alloc, a);
        for (atts) |*st| {
            if (st.im) |*im| image_mod.free(alloc, im);
        }
    }
    util.flushOut();
}

pub fn lsStatuses(io: std.Io, alloc: std.mem.Allocator, cfg: *const Config, db: *Cache, type_: ?[]const u8, mobile: bool, wrap_lines: bool) i32 {
    if (cfg.instance == null or cfg.access_token == null) {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        return 2;
    }
    const t = type_ orelse "profile";
    const is_tag = t.len > 0 and t[0] == '#';
    const is_home = std.mem.eql(u8, t, "home");
    const cache_type: []const u8 = if (is_tag) t[1..] else if (is_home) "home" else "profile";

    if (mobile) {
        if (kitty.supported()) {
            if (cache_mod.listStatuses(alloc, db, cache_type)) |cached| {
                lsRenderItems(io, alloc, cached, wrap_lines);
                return 0;
            }
        }
        cache_mod.list(db, cache_type, wrap_lines);
        return 0;
    }

    const base = if (is_home)
        (std.fmt.allocPrint(alloc, "{s}/api/v1/timelines/home", .{cfg.instance.?}) catch return 3)
    else if (is_tag) blk: {
        const enc = http.urlencode(alloc, t[1..]) catch return 3;
        break :blk std.fmt.allocPrint(alloc, "{s}/api/v1/timelines/tag/{s}", .{ cfg.instance.?, enc }) catch return 3;
    } else blk: {
        if (cfg.account_id == null) {
            util.errPrint("error: account id missing from config\n", .{});
            return 2;
        }
        break :blk std.fmt.allocPrint(alloc, "{s}/api/v1/accounts/{s}/statuses", .{ cfg.instance.?, cfg.account_id.? }) catch return 3;
    };

    const target_rows = cache_mod.terminalRows();
    const target_lines: usize = if (target_rows - 2 > 0) @intCast(target_rows - 2) else 1;

    var all: std.ArrayList(Status) = .empty;
    defer all.deinit(alloc);
    var max_id: ?[]const u8 = null;
    var guard: usize = 0;
    while (arrayLines(all.items) < target_lines) {
        const page = fetchPage(io, alloc, cfg, base, max_id) orelse return 3;
        if (page.len == 0) break;
        all.appendSlice(alloc, page) catch return 3;
        const last_id = page[page.len - 1].id;
        const next_id = last_id orelse break;
        max_id = next_id;
        guard += 1;
        if (guard > 100) break;
    }

    if (all.items.len == 0) {
        util.errPrint("no posts found\n", .{});
        return 0;
    }

    while (arrayLines(all.items) > target_lines) {
        _ = all.pop();
    }

    cache_mod.storeStatuses(db, all.items, cache_type);
    cache_mod.setLastType(db, cache_type);

    if (kitty.supported()) {
        lsRenderItems(io, alloc, all.items, wrap_lines);
    } else {
        cache_mod.listItems(db, all.items, wrap_lines);
    }
    return 0;
}
