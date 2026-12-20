const std = @import("std");
const slop = @import("sloptoot");
const util = slop.util;
const loopback = slop.loopback;

fn sendRequest(port: u16, path: []const u8) bool {
    const c = util.c;
    const s = c.socket(c.AF_INET, c.SOCK_STREAM, 0);
    if (s < 0) return false;
    var addr: c.struct_sockaddr_in = std.mem.zeroes(c.struct_sockaddr_in);
    addr.sin_family = c.AF_INET;
    addr.sin_addr.s_addr = c.htonl(c.INADDR_LOOPBACK);
    addr.sin_port = c.htons(port);
    if (c.connect(s, @ptrCast(&addr), @sizeOf(c.struct_sockaddr_in)) != 0) {
        _ = c.close(s);
        return false;
    }
    var req_buf: [1024]u8 = undefined;
    const req = std.fmt.bufPrint(&req_buf, "GET {s} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", .{path}) catch {
        _ = c.close(s);
        return false;
    };
    const w = c.write(s, req.ptr, req.len);
    _ = c.close(s);
    return w > 0;
}

test "loopback accept once" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var port: u16 = 0;
    var fd: c_int = -1;
    try std.testing.expect(loopback.listen(&port, &fd));

    const pid = util.c.fork();
    try std.testing.expect(pid >= 0);
    if (pid == 0) {
        _ = util.c.usleep(50 * 1000);
        _ = sendRequest(port, "/callback?code=ABCdef&state=xyz123");
        util.c._exit(0);
    }

    var r: loopback.Result = .{};
    try std.testing.expect(loopback.acceptOnce(alloc, fd, "xyz123", 8, &r));
    _ = util.c.close(fd);
    var status: c_int = 0;
    _ = util.c.waitpid(pid, &status, 0);

    try std.testing.expect(r.ok);
    try std.testing.expectEqualStrings("ABCdef", r.code.?);
}
