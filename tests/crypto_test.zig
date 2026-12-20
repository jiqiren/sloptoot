const std = @import("std");
const slop = @import("sloptoot");
const base64 = slop.base64;

test "sha256 abc and verifier" {
    var out: [32]u8 = undefined;
    base64.sha256Once("abc", &out);
    const hex = "0123456789abcdef";
    var hex_buf: [64]u8 = undefined;
    for (out, 0..) |b, i| {
        hex_buf[i * 2] = hex[b >> 4];
        hex_buf[i * 2 + 1] = hex[b & 0x0F];
    }
    try std.testing.expectEqualStrings(
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        &hex_buf,
    );

    const alloc = std.testing.allocator;
    const v = try base64.randomVerifier(std.testing.io, alloc, 32);
    defer alloc.free(v);
    try std.testing.expectEqual(@as(usize, 43), v.len);
}
