const std = @import("std");
const util = @import("util.zig");
const cache_mod = @import("cache.zig");
const config = @import("config.zig");
const http = @import("http.zig");
const image_mod = @import("image.zig");
const kitty = @import("kitty.zig");
const media_cache = @import("media_cache.zig");
const toot = @import("toot.zig");
const status_mod = @import("status.zig");
const timeline = @import("timeline.zig");

const Cache = cache_mod.Cache;
const Status = status_mod.Status;
const MediaAtt = status_mod.MediaAtt;

const SPLIT_MIN_COLS: u32 = 92;
const TEXT_MIN_COLS: u32 = 40;
const IMAGE_MIN_COLS: u32 = 30;

const ImgEnt = struct {
    att_idx: usize = 0,
    im: ?image_mod.Image = null,
    ok: bool = false,
    px_w: u32 = 0,
    px_h: u32 = 0,
};

fn loadAttachment(io: std.Io, alloc: std.mem.Allocator, att: MediaAtt) ?image_mod.Image {
    if (!timeline.attachmentIsImage(att)) return null;
    const url = att.url orelse return null;
    if (url.len == 0) return null;
    const data = media_cache.fetch(io, alloc, url) orelse return null;
    defer alloc.free(data);
    return image_mod.decode(alloc, data);
}

fn terminalSize(cols: *u32, rows: *u32) void {
    cols.* = 80;
    rows.* = 24;
    var ws: util.c.struct_winsize = std.mem.zeroes(util.c.struct_winsize);
    if (util.c.ioctl(util.c.STDOUT_FILENO, util.c.TIOCGWINSZ, &ws) == 0) {
        if (ws.ws_col > 0) cols.* = ws.ws_col;
        if (ws.ws_row > 0) rows.* = ws.ws_row;
    }
}

fn printTrunc(alloc: std.mem.Allocator, s: []const u8, width: u32) void {
    const line = cache_mod.truncate(alloc, s, width);
    util.outWrite(line);
    util.outWrite("\n");
}

fn printWrappedCaption(alloc: std.mem.Allocator, prefix: []const u8, text: []const u8, width: u32) u32 {
    const pl = prefix.len;
    const w: usize = if (width > pl) width - pl else 1;
    const wrapped = cache_mod.wrap(alloc, text, w);
    const lines: u32 = if (wrapped.lines == 0) 1 else @intCast(wrapped.lines);
    var first = true;
    var p: []const u8 = wrapped.text;
    while (true) {
        if (!first) {
            var k: usize = 0;
            while (k < pl) : (k += 1) util.outWrite(" ");
        }
        if (std.mem.indexOfScalar(u8, p, '\n')) |nl| {
            util.outWrite(p[0..nl]);
            util.outWrite("\n");
            p = p[nl + 1 ..];
        } else {
            util.outWrite(p);
            util.outWrite("\n");
            break;
        }
        first = false;
    }
    return lines;
}

pub fn viewStatus(io: std.Io, alloc: std.mem.Allocator, ref: ?[]const u8, mobile: bool) i32 {
    const id = toot.normalizeStatusId(alloc, ref) orelse {
        util.errPrint("error: invalid status reference: {s}\n", .{ref orelse "(null)"});
        return 1;
    };

    var db: Cache = .{};
    const have_db = cache_mod.open(alloc) orelse null;
    if (have_db) |opened| db = opened;

    if (mobile and db.db != null and cache_mod.view(&db, id)) {
        cache_mod.close(&db);
        return 0;
    }

    const cfg = config.load(alloc) orelse {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        cache_mod.close(&db);
        return 2;
    };
    if (cfg.access_token == null or cfg.instance == null) {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        cache_mod.close(&db);
        return 2;
    }

    const url = std.fmt.allocPrint(alloc, "{s}/api/v1/statuses/{s}", .{ cfg.instance.?, id }) catch {
        cache_mod.close(&db);
        return 3;
    };
    const resp = http.get(io, alloc, url, cfg.access_token) orelse {
        util.errPrint("error: network request failed\n", .{});
        cache_mod.close(&db);
        return 3;
    };
    if (resp.status < 200 or resp.status >= 300) {
        util.errPrint("error: HTTP {d}\n", .{resp.status});
        if (resp.body.len > 0) util.errPrint("{s}\n", .{resp.body});
        cache_mod.close(&db);
        return 3;
    }
    const root_val = util.jsonParse(alloc, resp.body) orelse {
        util.errPrint("error: could not parse response\n", .{});
        cache_mod.close(&db);
        return 3;
    };
    const root = Status.parse(alloc, root_val) catch {
        util.errPrint("error: could not parse response\n", .{});
        cache_mod.close(&db);
        return 3;
    };

    if (db.db != null) cache_mod.storeStatus(&db, root);

    const is_boost = root.reblog != null;
    const detail: *const Status = if (is_boost) root.reblog.? else &root;

    var display: []const u8 = "";
    var handle: []const u8 = "";
    if (detail.account) |acct| {
        display = acct.display_name orelse "";
        handle = acct.acct orelse "";
    }
    if (display.len == 0) display = handle;

    const text = cache_mod.plainText(alloc, detail.content orelse "");
    const created: ?[]const u8 = detail.created_at;
    var rel_buf: [16]u8 = undefined;
    const rel: []const u8 = if (created) |c| cache_mod.relativeTime(c, &rel_buf) else "";

    const media = detail.media;
    const nmedia = media.len;

    var ents: []ImgEnt = &.{};
    var nents: usize = 0;
    var nok: usize = 0;
    var gfx = false;
    if (nmedia > 0) {
        var any_img = false;
        for (media) |att| {
            if (timeline.attachmentIsImage(att)) {
                any_img = true;
                break;
            }
        }
        gfx = any_img and kitty.supported();
        if (gfx) {
            ents = alloc.alloc(ImgEnt, nmedia) catch blk: {
                gfx = false;
                break :blk &.{};
            };
        }
        if (gfx) {
            for (media, 0..) |att, i| {
                if (!timeline.attachmentIsImage(att)) continue;
                ents[nents].att_idx = i;
                if (loadAttachment(io, alloc, att)) |im_val| {
                    ents[nents].im = im_val;
                    ents[nents].ok = true;
                    ents[nents].px_w = im_val.frames[0].width;
                    ents[nents].px_h = im_val.frames[0].height;
                    nok += 1;
                }
                nents += 1;
            }
        }
    }

    var tcols: u32 = 80;
    var trows: u32 = 24;
    terminalSize(&tcols, &trows);

    const side = gfx and nmedia == 1 and nok == 1 and tcols >= SPLIT_MIN_COLS;
    var tw: u32 = tcols;
    if (side) {
        var e: usize = 0;
        while (e < nents and !ents[e].ok) : (e += 1) {}
        const img_w: u32 = if (ents[e].px_w > 0) ents[e].px_w else 1;
        const img_h: u32 = if (ents[e].px_h > 0) ents[e].px_h else 1;
        var cw: u32 = 8;
        var ch: u32 = 16;
        kitty.cellSize(&cw, &ch);
        const full_h = @as(f64, @floatFromInt(trows)) * (@as(f64, @floatFromInt(img_w)) * @as(f64, @floatFromInt(ch))) /
            (@as(f64, @floatFromInt(img_h)) * @as(f64, @floatFromInt(cw)));
        var right: u32 = @intFromFloat(full_h + 0.5);
        const right_max: u32 = if (tcols > TEXT_MIN_COLS) tcols - TEXT_MIN_COLS else (if (tcols > 6) tcols - 6 else 1);
        if (right > right_max) right = right_max;
        if (right < IMAGE_MIN_COLS) right = IMAGE_MIN_COLS;
        tw = tcols - right;
    }

    var used: u32 = 0;

    if (is_boost) {
        const bhandle = root.accountAcct();
        const bcreated = root.created_at;
        var brel_buf: [16]u8 = undefined;
        const brel: []const u8 = if (bcreated) |c| cache_mod.relativeTime(c, &brel_buf) else "";
        util.outPrint(alloc, "\xF0\x9F\x9A\x80 boosted {s}\n", .{bhandle});
        if (bcreated) |c| util.outPrint(alloc, "Boosted: {s} ({s})\n", .{ c, brel });
        util.outWrite("\n");
        used += 3;
    }

    util.outPrint(alloc, "{s} @{s}\n", .{ display, handle });
    used += 1;

    {
        const wrapped = cache_mod.wrap(alloc, text, tw);
        util.outWrite(wrapped.text);
        util.outWrite("\n");
        used += if (wrapped.lines > 0) @intCast(wrapped.lines) else 1;
    }

    util.outWrite("\n");
    used += 1;

    if (created) |c| {
        const line = std.fmt.allocPrint(alloc, "Posted: {s} ({s})", .{ c, rel }) catch "";
        printTrunc(alloc, line, tw);
        used += 1;
    }
    {
        const line = std.fmt.allocPrint(alloc, "ID:     {s}", .{detail.id orelse ""}) catch "";
        printTrunc(alloc, line, tw);
        used += 1;
    }
    if (detail.url) |post_url| {
        const line = std.fmt.allocPrint(alloc, "URL:    {s}", .{post_url}) catch "";
        printTrunc(alloc, line, tw);
        used += 1;
    }
    {
        const visibility = detail.visibility orelse "?";
        const line = std.fmt.allocPrint(alloc, "Visibility: {s}", .{visibility}) catch "";
        printTrunc(alloc, line, tw);
        used += 1;
    }
    {
        const client = detail.application_name orelse "";
        const shown = if (client.len > 0) client else "-";
        const line = std.fmt.allocPrint(alloc, "Client:   {s}", .{shown}) catch "";
        printTrunc(alloc, line, tw);
        used += 1;
    }
    {
        const line = std.fmt.allocPrint(alloc, "Boosts: {d}  Likes: {d}  Replies: {d}", .{
            detail.reblogs_count,
            detail.favourites_count,
            detail.replies_count,
        }) catch "";
        printTrunc(alloc, line, tw);
        used += 1;
    }

    if (nmedia > 0) {
        const line = std.fmt.allocPrint(alloc, "Attachments: {d}", .{nmedia}) catch "";
        printTrunc(alloc, line, tw);
        used += 1;
        for (media, 0..) |att, i| {
            const desc = att.description orelse "";
            const alt = cache_mod.plainText(alloc, desc);
            var rendered = false;
            if (gfx and timeline.attachmentIsImage(att)) {
                var e: usize = 0;
                while (e < nents) : (e += 1) {
                    if (ents[e].att_idx == i and ents[e].ok) {
                        rendered = true;
                        break;
                    }
                }
            }
            const cap: []const u8 = if (alt.len > 0)
                alt
            else if (rendered)
                "(no description)"
            else blk: {
                const typ = att.type orelse "?";
                break :blk std.fmt.allocPrint(alloc, "<{s}>", .{typ}) catch "";
            };
            const pfx = std.fmt.allocPrint(alloc, "  [{d}] ", .{i + 1}) catch "";
            used += printWrappedCaption(alloc, pfx, cap, tw);
        }
    }

    if (gfx and nok > 0) {
        var cw: u32 = 8;
        var ch: u32 = 16;
        kitty.cellSize(&cw, &ch);
        if (side and nok == 1) {
            var e: usize = 0;
            while (e < nents and !ents[e].ok) : (e += 1) {}
            var cols: u32 = 0;
            var rows: u32 = 0;
            image_mod.fitAspect(&ents[e].im.?, tcols - tw, trows, cw, ch, &cols, &rows);
            util.outPrint(alloc, "\x1b[1;{d}H", .{tw + 1});
            _ = kitty.render(alloc, &ents[e].im.?, cols, rows, true);
            var erow: u32 = used + 1;
            if (erow < rows + 1) erow = rows + 1;
            if (erow > trows) erow = trows;
            util.outPrint(alloc, "\x1b[{d};1H", .{erow});
            util.flushOut();
        } else {
            var budget: i32 = @as(i32, @intCast(trows)) - @as(i32, @intCast(used)) - 2;
            if (budget < 6) budget = 6;
            var sum: f64 = 0;
            for (ents[0..nents]) |ent| {
                if (ent.ok and ent.px_w > 0) {
                    sum += @as(f64, @floatFromInt(ent.px_h)) / @as(f64, @floatFromInt(ent.px_w));
                }
            }
            var row: u32 = used + 1;
            for (ents[0..nents]) |*ent| {
                if (!ent.ok) continue;
                if (row > trows) break;
                var alloc_rows: u32 = @intCast(budget);
                if (sum > 0 and ent.px_w > 0) {
                    alloc_rows = @intFromFloat(@as(f64, @floatFromInt(budget)) *
                        (@as(f64, @floatFromInt(ent.px_h)) / @as(f64, @floatFromInt(ent.px_w))) / sum);
                }
                if (alloc_rows < 6) alloc_rows = 6;
                var cols: u32 = 0;
                var rows: u32 = 0;
                image_mod.fitAspect(&ent.im.?, tcols - 1, alloc_rows, cw, ch, &cols, &rows);
                util.outPrint(alloc, "\x1b[{d};1H", .{row});
                _ = kitty.render(alloc, &ent.im.?, cols, rows, false);
                row += rows + 1;
            }
            const park = if (row > trows) trows else row;
            util.outPrint(alloc, "\x1b[{d};1H", .{park});
            util.flushOut();
        }
    }

    for (ents[0..nents]) |*ent| {
        if (ent.im) |*im| image_mod.free(alloc, im);
    }
    cache_mod.close(&db);
    return 0;
}
