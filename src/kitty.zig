const std = @import("std");
const util = @import("util.zig");
const image = @import("image.zig");
const base64 = @import("base64.zig");
const c = util.c;

const PROBE_TIMEOUT_MS: c_int = 800;
const QUERY_TIMEOUT_MS: c_int = 200;
const MAX_REPLY = 4096;
const CHUNK = 4092;

var g_support: i8 = -1;
var g_next_id: u32 = 1;
var g_cell_w: u32 = 0;
var g_cell_h: u32 = 0;

fn ttyQuery(cmd: []const u8, timeout_ms: c_int, buf: []u8) usize {
    var old: c.struct_termios = undefined;
    if (c.tcgetattr(c.STDIN_FILENO, &old) != 0) return 0;
    var raw = old;
    raw.c_lflag &= ~@as(c.tcflag_t, @intCast(c.ICANON | c.ECHO | c.ISIG | c.IXON));
    raw.c_cc[@intCast(c.VMIN)] = 0;
    raw.c_cc[@intCast(c.VTIME)] = 0;
    _ = c.tcsetattr(c.STDIN_FILENO, c.TCSAFLUSH, &raw);

    if (cmd.len > 0) {
        util.outWrite(cmd);
        util.flushOut();
    }

    var pfd: c.struct_pollfd = .{ .fd = c.STDIN_FILENO, .events = c.POLLIN };
    var n: usize = 0;
    var remaining: c_int = timeout_ms;
    while (n < buf.len - 1 and remaining > 0) {
        const pr = c.poll(&pfd, 1, remaining);
        if (pr <= 0 or (pfd.revents & c.POLLIN) == 0) break;
        const r = c.read(c.STDIN_FILENO, @ptrCast(buf.ptr + n), buf.len - 1 - n);
        if (r <= 0) break;
        n += @intCast(r);
        remaining = 40;
    }

    _ = c.tcsetattr(c.STDIN_FILENO, c.TCSANOW, &old);
    _ = c.tcflush(c.STDIN_FILENO, c.TCIFLUSH);
    buf[n] = 0;
    return n;
}

fn terminalUsable() bool {
    if (c.isatty(c.STDIN_FILENO) == 0 or c.isatty(c.STDOUT_FILENO) == 0) return false;
    const term = util.getenv("TERM") orelse return false;
    if (term.len == 0 or std.mem.eql(u8, term, "dumb")) return false;
    return true;
}

fn envKittyCapable() bool {
    const terms = [_][]const u8{ "kitty", "ghostty", "wezterm", "foot" };
    if (util.getenv("TERM")) |term| {
        for (terms) |t| {
            if (std.mem.indexOf(u8, term, t) != null) return true;
        }
    }
    if (util.getenv("TERM_PROGRAM")) |tp| {
        if (std.mem.eql(u8, tp, "kitty") or std.mem.eql(u8, tp, "ghostty") or std.mem.eql(u8, tp, "WezTerm")) return true;
    }
    if (util.getenv("KITTY_WINDOW_ID") != null) return true;
    if (util.getenv("GHOSTTY_RESOURCES_DIR") != null) return true;
    if (util.getenv("WEZTERM_EXECUTABLE") != null) return true;
    if (util.getenv("ITERM_SESSION_ID") != null) return true;
    if (util.getenv("KONSOLE_VERSION") != null) return true;
    return false;
}

fn probeSupport() bool {
    if (util.getenv("SLOPTOOT_FORCE_GFX") != null) return true;
    if (!envKittyCapable()) return false;

    const probe = "\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\";
    var buf: [MAX_REPLY]u8 = undefined;
    const n = ttyQuery(probe, PROBE_TIMEOUT_MS, &buf);
    return std.mem.indexOf(u8, buf[0..n], "i=31;OK") != null;
}

pub fn supported() bool {
    if (g_support == -1) {
        g_support = if (terminalUsable() and probeSupport()) 1 else 0;
    }
    return g_support == 1;
}

pub fn cellSize(w: ?*u32, h: ?*u32) void {
    if (g_cell_w == 0) {
        var buf: [MAX_REPLY]u8 = undefined;
        _ = ttyQuery("\x1b[16t", QUERY_TIMEOUT_MS, &buf);
        var ch: c_uint = 0;
        var cw: c_uint = 0;
        if (c.sscanf(buf[0..].ptr, "\x1b[6;%u;%ut", &ch, &cw) == 2 and ch > 0 and cw > 0) {
            g_cell_w = cw;
            g_cell_h = ch;
        }
        if (g_cell_w == 0) {
            _ = ttyQuery("\x1b[14t", QUERY_TIMEOUT_MS, &buf);
            var ph: c_uint = 0;
            var pw: c_uint = 0;
            if (c.sscanf(buf[0..].ptr, "\x1b[4;%u;%ut", &ph, &pw) == 2 and ph > 0 and pw > 0) {
                var cols: c_uint = 80;
                var rows: c_uint = 24;
                var ws: c.struct_winsize = std.mem.zeroes(c.struct_winsize);
                if (c.ioctl(c.STDOUT_FILENO, c.TIOCGWINSZ, &ws) == 0) {
                    if (ws.ws_col > 0) cols = ws.ws_col;
                    if (ws.ws_row > 0) rows = ws.ws_row;
                }
                g_cell_w = if (cols > 0) pw / cols else 0;
                g_cell_h = if (rows > 0) ph / rows else 0;
            }
        }
        if (g_cell_w == 0) g_cell_w = 8;
        if (g_cell_h == 0) g_cell_h = 16;
    }
    if (w) |p| p.* = g_cell_w;
    if (h) |p| p.* = g_cell_h;
}

fn chunkedSend(anim: bool, first_kv: []const u8, b64: []const u8) void {
    var off: usize = 0;
    var first = true;
    while (off < b64.len or first) {
        const take = @min(b64.len - off, CHUNK);
        const more: c_int = if (off + take < b64.len) 1 else 0;
        if (first) {
            _ = c.fprintf(util.stdoutFile(), "\x1b_G%.*s,m=%d;%.*s\x1b\\", @as(c_int, @intCast(first_kv.len)), first_kv.ptr, more, @as(c_int, @intCast(take)), b64.ptr + off);
        } else if (anim) {
            _ = c.fprintf(util.stdoutFile(), "\x1b_Ga=f,m=%d;%.*s\x1b\\", more, @as(c_int, @intCast(take)), b64.ptr + off);
        } else {
            _ = c.fprintf(util.stdoutFile(), "\x1b_Gm=%d;%.*s\x1b\\", more, @as(c_int, @intCast(take)), b64.ptr + off);
        }
        first = false;
        off += take;
        if (more == 0) break;
    }
}

fn sendPng(alloc: std.mem.Allocator, id: u32, anim: bool, delay_ms: u32, png: []const u8) bool {
    const b64 = base64.base64Encode(alloc, png) catch return false;
    defer alloc.free(b64);
    var kv_buf: [80]u8 = undefined;
    const kv = if (anim)
        std.fmt.bufPrint(&kv_buf, "a=f,i={d},f=100,q=2,z={d}", .{ id, delay_ms }) catch return false
    else
        std.fmt.bufPrint(&kv_buf, "a=t,i={d},f=100,q=2", .{id}) catch return false;
    chunkedSend(anim, kv, b64);
    return true;
}

pub fn render(alloc: std.mem.Allocator, im: *const image.Image, cols: u32, rows: u32, hold_cursor: bool) bool {
    if (im.frames.len == 0) return false;
    if (im.frames[0].width == 0 or im.frames[0].height == 0) return false;
    if (!supported()) return false;
    const ccols = if (cols < 1) 1 else cols;
    const crows = if (rows < 1) 1 else rows;

    const id = g_next_id;
    g_next_id += 1;

    const png = image.encodePng(alloc, im.frames[0]) orelse return false;
    defer alloc.free(png);
    if (!sendPng(alloc, id, false, 0, png)) return false;

    if (im.frames.len > 1) {
        var ok = true;
        var i: usize = 1;
        while (i < im.frames.len) : (i += 1) {
            const fp = image.encodePng(alloc, im.frames[i]) orelse {
                ok = false;
                break;
            };
            defer alloc.free(fp);
            ok = sendPng(alloc, id, true, im.frames[i].delay_ms, fp);
            if (!ok) break;
        }
        if (ok) {
            if (im.frames[0].delay_ms > 0) {
                _ = c.fprintf(util.stdoutFile(), "\x1b_Ga=a,i=%u,r=1,z=%u,q=2\x1b\\", @as(c_uint, id), @as(c_uint, im.frames[0].delay_ms));
            }
            const loops: u32 = if (im.loop_count > 0) im.loop_count else 1;
            _ = c.fprintf(util.stdoutFile(), "\x1b_Ga=a,i=%u,s=3,v=%u,q=2\x1b\\", @as(c_uint, id), @as(c_uint, loops));
        }
        if (!ok) return true;
    }

    if (hold_cursor) {
        _ = c.fprintf(util.stdoutFile(), "\x1b_Ga=p,i=%u,c=%u,r=%u,q=2,C=1\x1b\\", @as(c_uint, id), @as(c_uint, ccols), @as(c_uint, crows));
    } else {
        _ = c.fprintf(util.stdoutFile(), "\x1b_Ga=p,i=%u,c=%u,r=%u,q=2\x1b\\", @as(c_uint, id), @as(c_uint, ccols), @as(c_uint, crows));
    }
    util.flushOut();
    return true;
}
