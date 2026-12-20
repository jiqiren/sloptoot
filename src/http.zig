const std = @import("std");
const util = @import("util.zig");

const HTTP_MAX_BODY: usize = 128 * 1024 * 1024;
const CONNECT_TIMEOUT_MS: u64 = 15_000;

pub const Response = struct {
    body: []u8 = &.{},
    status: u16 = 0,
};

pub const Field = struct {
    key: []const u8,
    value: []const u8,
};

pub fn urlencode(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    const hex = "0123456789ABCDEF";
    const out = try alloc.alloc(u8, s.len * 3 + 1);
    var j: usize = 0;
    for (s) |ch| {
        if ((ch >= 'A' and ch <= 'Z') or (ch >= 'a' and ch <= 'z') or
            (ch >= '0' and ch <= '9') or ch == '-' or ch == '_' or ch == '.' or ch == '~')
        {
            out[j] = ch;
            j += 1;
        } else {
            out[j] = '%';
            out[j + 1] = hex[ch >> 4];
            out[j + 2] = hex[ch & 0x0F];
            j += 3;
        }
    }
    return out[0..j];
}

fn perform(
    io: std.Io,
    alloc: std.mem.Allocator,
    method: std.http.Method,
    url: []const u8,
    payload: ?[]const u8,
    bearer: ?[]const u8,
    content_type: ?[]const u8,
) ?Response {
    const uri = std.Uri.parse(url) catch return null;
    if (!std.mem.eql(u8, uri.scheme, "http") and !std.mem.eql(u8, uri.scheme, "https")) return null;
    const protocol = std.http.Client.Protocol.fromUri(uri) orelse return null;

    var client: std.http.Client = .{
        .allocator = std.heap.c_allocator,
        .io = io,
    };
    defer client.deinit();

    if (protocol == .tls) {
        var bundle: std.crypto.Certificate.Bundle = .empty;
        defer bundle.deinit(client.allocator);
        const now = std.Io.Clock.real.now(io);
        bundle.rescan(client.allocator, io, now) catch return null;
        std.mem.swap(std.crypto.Certificate.Bundle, &client.ca_bundle, &bundle);
        client.now = now;
    }

    var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const host = std.Io.net.HostName.fromUri(uri, &host_buf) catch return null;
    const port: u16 = uri.port orelse switch (protocol) {
        .plain => 80,
        .tls => 443,
    };
    const conn = client.connectTcpOptions(.{
        .host = host,
        .port = port,
        .protocol = protocol,
        .timeout = .{ .duration = .{ .raw = .fromMilliseconds(@intCast(CONNECT_TIMEOUT_MS)), .clock = .awake } },
    }) catch return null;

    const auth_value: ?[]const u8 = if (bearer) |b|
        (std.fmt.allocPrint(alloc, "Bearer {s}", .{b}) catch return null)
    else
        null;

    var headers: std.http.Client.Request.Headers = .{
        .user_agent = .{ .override = "sloptoot/0.1.0" },
        .accept_encoding = .omit,
    };
    if (auth_value) |a| headers.authorization = .{ .override = a };
    if (content_type) |ct| headers.content_type = .{ .override = ct };

    var req = client.request(method, uri, .{
        .redirect_behavior = std.http.Client.Request.RedirectBehavior.init(10),
        .headers = headers,
        .connection = conn,
    }) catch return null;
    defer req.deinit();

    if (payload) |p| {
        req.transfer_encoding = .{ .content_length = p.len };
        var empty: [0]u8 = .{};
        var body = req.sendBodyUnflushed(empty[0..]) catch return null;
        body.writer.writeAll(p) catch return null;
        body.end() catch return null;
        req.connection.?.flush() catch return null;
    } else {
        req.sendBodiless() catch return null;
    }

    var redirect_buffer: [8192]u8 = undefined;
    var response = req.receiveHead(&redirect_buffer) catch return null;

    var transfer_buffer: [64]u8 = undefined;
    var decompress: std.http.Decompress = undefined;
    const decompress_buffer: []u8 = switch (response.head.content_encoding) {
        .identity => &.{},
        .zstd => alloc.alloc(u8, std.compress.zstd.default_window_len) catch return null,
        .deflate, .gzip => alloc.alloc(u8, std.compress.flate.max_window_len) catch return null,
        .compress => return null,
    };
    defer if (decompress_buffer.len > 0) alloc.free(decompress_buffer);

    const reader = response.readerDecompressing(&transfer_buffer, &decompress, decompress_buffer);
    const body = reader.allocRemaining(alloc, .limited(HTTP_MAX_BODY)) catch return null;

    return .{
        .body = body,
        .status = @intCast(@intFromEnum(response.head.status)),
    };
}

pub fn postForm(
    io: std.Io,
    alloc: std.mem.Allocator,
    url: []const u8,
    fields: []const Field,
    bearer: ?[]const u8,
) ?Response {
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(alloc);
    for (fields, 0..) |f, i| {
        if (i != 0) body.append(alloc, '&') catch return null;
        body.appendSlice(alloc, f.key) catch return null;
        body.append(alloc, '=') catch return null;
        const enc = urlencode(alloc, f.value) catch return null;
        defer alloc.free(enc);
        body.appendSlice(alloc, enc) catch return null;
    }
    return perform(io, alloc, .POST, url, body.items, bearer, "application/x-www-form-urlencoded");
}

pub fn postJson(
    io: std.Io,
    alloc: std.mem.Allocator,
    url: []const u8,
    body: []const u8,
    bearer: ?[]const u8,
) ?Response {
    return perform(io, alloc, .POST, url, body, bearer, "application/json");
}

pub fn get(
    io: std.Io,
    alloc: std.mem.Allocator,
    url: []const u8,
    bearer: ?[]const u8,
) ?Response {
    return perform(io, alloc, .GET, url, null, bearer, null);
}

pub fn delete(
    io: std.Io,
    alloc: std.mem.Allocator,
    url: []const u8,
    bearer: ?[]const u8,
) ?Response {
    return perform(io, alloc, .DELETE, url, null, bearer, null);
}

pub fn postEmpty(
    io: std.Io,
    alloc: std.mem.Allocator,
    url: []const u8,
    bearer: ?[]const u8,
) ?Response {
    return perform(io, alloc, .POST, url, "", bearer, null);
}
