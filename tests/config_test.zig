const std = @import("std");
const slop = @import("sloptoot");
const util = slop.util;
const config = slop.config;

test "config roundtrip and mode" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var dir_buf: [64]u8 = undefined;
    const tmpl = "/tmp/sloptoot-test-XXXXXX";
    @memcpy(dir_buf[0..tmpl.len], tmpl);
    dir_buf[tmpl.len] = 0;
    const p = util.c.mkdtemp(@ptrCast(&dir_buf));
    if (p == null) return error.MkdtempFailed;
    const dir = std.mem.span(@as([*:0]const u8, @ptrCast(p)));
    const dir_z = try util.cstr(alloc, dir);
    _ = util.c.setenv("XDG_CONFIG_HOME", dir_z.ptr, 1);

    const c: config.Config = .{
        .instance = "example.social",
        .client_id = "cid",
        .client_secret = "csecret",
        .access_token = "atok",
        .account_id = "12345",
        .username = "bryan",
    };
    try std.testing.expect(config.save(alloc, c));

    const loaded = config.load(alloc) orelse return error.LoadFailed;
    try std.testing.expectEqualStrings("example.social", loaded.instance.?);
    try std.testing.expectEqualStrings("cid", loaded.client_id.?);
    try std.testing.expectEqualStrings("csecret", loaded.client_secret.?);
    try std.testing.expectEqualStrings("atok", loaded.access_token.?);
    try std.testing.expectEqualStrings("12345", loaded.account_id.?);
    try std.testing.expectEqualStrings("bryan", loaded.username.?);

    const path = (try config.configPath(alloc)).?;
    const path_z = try util.cstr(alloc, path);
    var st: util.c.struct_stat = std.mem.zeroes(util.c.struct_stat);
    try std.testing.expectEqual(@as(c_int, 0), util.c.stat(path_z.ptr, &st));
    try std.testing.expectEqual(@as(u32, 0o600), @as(u32, @intCast(st.st_mode & 0o777)));

    const cmd = try std.fmt.allocPrintSentinel(alloc, "rm -rf '{s}'", .{dir}, 0);
    _ = util.c.system(cmd.ptr);
}
