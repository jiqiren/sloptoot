const std = @import("std");
const builtin = @import("builtin");
const util = @import("util.zig");
const c = util.c;

pub fn openBrowser(alloc: std.mem.Allocator, url: []const u8) bool {
    const url_z = util.cstr(alloc, url) catch return false;
    defer alloc.free(url_z);
    const cmd = if (builtin.os.tag == .macos) "open" else "xdg-open";

    const pid = c.fork();
    if (pid < 0) return false;
    if (pid == 0) {
        _ = c.execlp(cmd, cmd, url_z.ptr, @as(?[*:0]const u8, null));
        c._exit(127);
    }

    var status: c_int = 0;
    while (true) {
        const rc = c.waitpid(pid, &status, 0);
        if (rc < 0) {
            if (std.c.errno(rc) == .INTR) continue;
            return false;
        }
        break;
    }
    return c.WIFEXITED(status) and c.WEXITSTATUS(status) == 0;
}
