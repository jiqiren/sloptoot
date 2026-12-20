const std = @import("std");
const util = @import("util.zig");
const c = util.c;

pub const Result = struct {
    code: ?[]const u8 = null,
    err: ?[]const u8 = null,
    ok: bool = false,
};

fn hexVal(ch: u8) u8 {
    if (ch >= '0' and ch <= '9') return ch - '0';
    if (ch >= 'a' and ch <= 'f') return ch - 'a' + 10;
    if (ch >= 'A' and ch <= 'F') return ch - 'A' + 10;
    return 0;
}

fn urlDecode(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    const out = try alloc.alloc(u8, s.len + 1);
    var j: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '%' and i + 2 < s.len) {
            out[j] = (hexVal(s[i + 1]) << 4) | hexVal(s[i + 2]);
            j += 1;
            i += 2;
        } else if (s[i] == '+') {
            out[j] = ' ';
            j += 1;
        } else {
            out[j] = s[i];
            j += 1;
        }
    }
    return out[0..j];
}

fn findQueryParam(query: []const u8, key: []const u8) ?[]const u8 {
    var p: usize = 0;
    while (p < query.len) {
        const amp = std.mem.indexOfScalarPos(u8, query, p, '&') orelse query.len;
        const seg = query[p..amp];
        if (seg.len > key.len and seg[key.len] == '=' and std.mem.startsWith(u8, seg, key)) {
            return seg[key.len + 1 ..];
        }
        if (amp >= query.len) break;
        p = amp + 1;
    }
    return null;
}

fn extractParam(alloc: std.mem.Allocator, query: []const u8, key: []const u8) !?[]u8 {
    const v = findQueryParam(query, key) orelse return null;
    return try urlDecode(alloc, v);
}

const html_ok =
    "HTTP/1.1 200 OK\r\n" ++
    "Content-Type: text/html; charset=utf-8\r\n" ++
    "Connection: close\r\n" ++
    "\r\n" ++
    "<!doctype html><html><head><title>sloptoot</title></head>" ++
    "<body><h2>Authorized. You can close this tab.</h2></body></html>\r\n";

const html_err =
    "HTTP/1.1 400 Bad Request\r\n" ++
    "Content-Type: text/html; charset=utf-8\r\n" ++
    "Connection: close\r\n" ++
    "\r\n" ++
    "<!doctype html><html><head><title>sloptoot</title></head>" ++
    "<body><h2>Authorization failed (state mismatch).</h2></body></html>\r\n";

pub fn listen(port_out: *u16, fd_out: *c_int) bool {
    const s = c.socket(c.AF_INET, c.SOCK_STREAM, 0);
    if (s < 0) return false;

    var yes: c_int = 1;
    _ = c.setsockopt(s, c.SOL_SOCKET, c.SO_REUSEADDR, @ptrCast(&yes), @sizeOf(c_int));

    var addr: c.struct_sockaddr_in = std.mem.zeroes(c.struct_sockaddr_in);
    addr.sin_family = c.AF_INET;
    addr.sin_addr.s_addr = c.htonl(c.INADDR_LOOPBACK);
    addr.sin_port = 0;

    if (c.bind(s, @ptrCast(&addr), @sizeOf(c.struct_sockaddr_in)) != 0) {
        _ = c.close(s);
        return false;
    }

    var alen: c.socklen_t = @sizeOf(c.struct_sockaddr_in);
    if (c.getsockname(s, @ptrCast(&addr), &alen) != 0) {
        _ = c.close(s);
        return false;
    }
    port_out.* = @intCast(c.ntohs(addr.sin_port));

    if (c.listen(s, 1) != 0) {
        _ = c.close(s);
        return false;
    }

    fd_out.* = s;
    return true;
}

pub fn acceptOnce(
    alloc: std.mem.Allocator,
    fd: c_int,
    state: []const u8,
    timeout_seconds: c_int,
    out: *Result,
) bool {
    out.* = .{};

    if (timeout_seconds > 0) {
        var tv: c.struct_timeval = std.mem.zeroes(c.struct_timeval);
        tv.tv_sec = timeout_seconds;
        tv.tv_usec = 0;
        _ = c.setsockopt(fd, c.SOL_SOCKET, c.SO_RCVTIMEO, @ptrCast(&tv), @sizeOf(c.struct_timeval));
        _ = c.setsockopt(fd, c.SOL_SOCKET, c.SO_SNDTIMEO, @ptrCast(&tv), @sizeOf(c.struct_timeval));
    }

    const cfd = c.accept(fd, null, null);
    if (cfd < 0) return false;

    var buf: [4096]u8 = undefined;
    const n = c.read(cfd, @ptrCast(&buf), buf.len - 1);
    if (n <= 0) {
        _ = c.close(cfd);
        return false;
    }
    const req = buf[0..@intCast(n)];

    if (util.getenv("SLOPTOOT_DEBUG") != null) {
        util.errPrint("[debug] loopback raw request:\n{s}\n", .{req});
    }

    const sp = std.mem.indexOfScalar(u8, req, ' ') orelse {
        _ = c.write(cfd, html_err.ptr, html_err.len);
        _ = c.close(cfd);
        return false;
    };
    const path_start = sp + 1;
    const path_end = std.mem.indexOfScalarPos(u8, req, path_start, ' ') orelse req.len;
    const path = req[path_start..path_end];

    const qmark = std.mem.indexOfScalar(u8, path, '?') orelse {
        _ = c.write(cfd, html_err.ptr, html_err.len);
        _ = c.close(cfd);
        return false;
    };
    const query = path[qmark + 1 ..];

    const got_state = extractParam(alloc, query, "state") catch null;
    const code = extractParam(alloc, query, "code") catch null;
    const err = extractParam(alloc, query, "error") catch null;

    const state_ok = got_state != null and std.mem.eql(u8, got_state.?, state);

    if (!state_ok or (code == null and err == null)) {
        _ = c.write(cfd, html_err.ptr, html_err.len);
        _ = c.close(cfd);
        return false;
    }

    _ = c.write(cfd, html_ok.ptr, html_ok.len);
    _ = c.close(cfd);

    out.code = code;
    out.err = err;
    out.ok = true;
    return true;
}

pub fn redirectUri(alloc: std.mem.Allocator, port: u16) ![]u8 {
    return try std.fmt.allocPrint(alloc, "http://127.0.0.1:{d}/callback", .{port});
}
