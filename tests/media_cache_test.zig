const std = @import("std");
const slop = @import("sloptoot");
const util = slop.util;
const media_cache = slop.media_cache;
const c = util.c;

test "media cache key and store/load" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const url = "https://example.test/avatar.png";
    const k = try media_cache.key(alloc, url);
    try std.testing.expectEqual(@as(usize, 64), k.len);

    var buf: [96]u8 = undefined;
    const tmpl = "/tmp/sloptoot_media_test_XXXXXX";
    @memcpy(buf[0..tmpl.len], tmpl);
    buf[tmpl.len] = 0;
    const p = c.mkdtemp(@ptrCast(&buf));
    if (p == null) return error.MkdtempFailed;
    const dir = std.mem.span(@as([*:0]const u8, @ptrCast(p)));
    const dir_z = try util.cstr(alloc, dir);
    _ = c.setenv("XDG_CACHE_HOME", dir_z.ptr, 1);

    try std.testing.expect(media_cache.load(alloc, url) == null);

    const payload = [_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3 };
    try std.testing.expect(media_cache.store(alloc, url, &payload));
    const got = media_cache.load(alloc, url) orelse return error.LoadFailed;
    try std.testing.expectEqualSlices(u8, &payload, got);

    try std.testing.expect(media_cache.load(alloc, "https://example.test/other.png") == null);

    const cmd = try std.fmt.allocPrintSentinel(alloc, "rm -rf '{s}'", .{dir}, 0);
    _ = c.system(cmd.ptr);
}
