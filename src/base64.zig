const std = @import("std");

pub fn base64Encode(alloc: std.mem.Allocator, data: []const u8) ![]u8 {
    const enc = std.base64.standard.Encoder;
    const out = try alloc.alloc(u8, enc.calcSize(data.len));
    _ = enc.encode(out, data);
    return out;
}

pub fn base64urlEncode(alloc: std.mem.Allocator, data: []const u8) ![]u8 {
    const enc = std.base64.url_safe_no_pad.Encoder;
    const out = try alloc.alloc(u8, enc.calcSize(data.len));
    _ = enc.encode(out, data);
    return out;
}

pub fn randomVerifier(io: std.Io, alloc: std.mem.Allocator, bytes: usize) ![]u8 {
    const buf = try alloc.alloc(u8, bytes);
    defer alloc.free(buf);
    try io.randomSecure(buf);
    return base64urlEncode(alloc, buf);
}

pub fn sha256Once(data: []const u8, out: *[32]u8) void {
    std.crypto.hash.sha2.Sha256.hash(data, out, .{});
}
