const std = @import("std");
const util = @import("util.zig");
const config = @import("config.zig");
const cache_mod = @import("cache.zig");
const edit = @import("edit.zig");
const oauth = @import("oauth.zig");
const timeline = @import("timeline.zig");
const toot = @import("toot.zig");
const view = @import("view.zig");

const VERSION = "2.0.0";

fn printUsage(prog: []const u8) void {
    util.errPrint(
        "usage: {s} <command> [args]\n" ++
            "\n" ++
            "commands:\n" ++
            "  login <instance> [--oob] [--unsafe]\n" ++
            "                     authenticate with a Mastodon instance\n" ++
            "                     --oob skips the loopback server and uses\n" ++
            "                     the out-of-band code paste flow\n" ++
            "                     --unsafe allows a cleartext http:// instance\n" ++
            "  toot [\"<text>\"]    post a new status; if no text is given,\n" ++
            "                     $EDITOR opens and the post is written there\n" ++
            "                     flags:\n" ++
            "                       -r, --reply[=<id-or-url>]\n" ++
            "                           reply to a status; bare --reply chains\n" ++
            "                           to your most recent post\n" ++
            "  ls [profile|timeline|home|#tag] [-m] [-l]\n" ++
            "                     list posts. default: your posts\n" ++
            "                     profile   posts/replies from your account\n" ++
            "                     timeline  your home timeline (alias: home)\n" ++
            "                     #tag      posts matching a hashtag\n" ++
            "                     -m, --mobile: serve from the local cache\n" ++
            "                     instead of fetching fresh data; with no\n" ++
            "                     type, uses the last loaded timeline\n" ++
            "                     -l, --long: wrap full text instead of\n" ++
            "                     truncating to the terminal width\n" ++
            "  delete <id-or-url> remove a post from your account\n" ++
            "  view <id-or-url>   show a detailed view of a post\n" ++
            "                     -m, --mobile: serve cached posts from the\n" ++
            "                     local cache; uncached posts are fetched\n" ++
            "                     and stored in the cache\n" ++
            "  boost <id-or-url>  boost (reblog) a post\n" ++
            "  like <id-or-url>   favourite a post\n" ++
            "  bookmark <id-or-url>  bookmark a post\n" ++
            "  whoami             show the logged-in account\n" ++
            "  help               show this help\n" ++
            "  version            show version\n",
        .{prog},
    );
}

fn cmdWhoami(alloc: std.mem.Allocator) i32 {
    const cfg = config.load(alloc) orelse {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        return 2;
    };
    if (cfg.access_token == null or cfg.instance == null or cfg.username == null) {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        return 2;
    }
    const instance = cfg.instance.?;
    const host = if (std.mem.startsWith(u8, instance, "https://"))
        instance[8..]
    else if (std.mem.startsWith(u8, instance, "http://"))
        instance[7..]
    else
        instance;
    util.outPrint(alloc, "@{s}@{s}\n", .{ cfg.username.?, host });
    return 0;
}

fn openCache(alloc: std.mem.Allocator) cache_mod.Cache {
    if (cache_mod.open(alloc)) |db| return db;
    util.errPrint("warning: could not open cache; continuing without it\n", .{});
    return .{};
}

fn looksLikeStatusRef(s: ?[]const u8) bool {
    const str = s orelse return false;
    if (str.len == 0) return false;
    if (std.mem.startsWith(u8, str, "http")) return true;
    var numeric = true;
    var upper_alnum = true;
    for (str) |ch| {
        if (!(ch >= '0' and ch <= '9')) numeric = false;
        if (!((ch >= '0' and ch <= '9') or (ch >= 'A' and ch <= 'Z'))) upper_alnum = false;
    }
    if (numeric) return true;
    return str.len == 26 and upper_alnum;
}

fn cmdToot(io: std.Io, alloc: std.mem.Allocator, args: []const []const u8) i32 {
    var text: ?[]const u8 = null;
    var reply_ref: ?[]const u8 = null;
    var reply_last = false;

    var i: usize = 2;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.startsWith(u8, a, "--reply=")) {
            reply_ref = a[8..];
        } else if (std.mem.eql(u8, a, "--reply")) {
            if (i + 1 < args.len and looksLikeStatusRef(args[i + 1])) {
                i += 1;
                reply_ref = args[i];
            } else {
                reply_last = true;
            }
        } else if (std.mem.startsWith(u8, a, "-r=")) {
            reply_ref = a[3..];
        } else if (std.mem.startsWith(u8, a, "-r") and a.len > 2) {
            reply_ref = a[2..];
        } else if (std.mem.eql(u8, a, "-r")) {
            if (i + 1 < args.len and looksLikeStatusRef(args[i + 1])) {
                i += 1;
                reply_ref = args[i];
            } else {
                reply_last = true;
            }
        } else if (a.len > 0 and a[0] == '-') {
            util.errPrint("error: unknown toot option: {s}\n", .{a});
            return 1;
        } else if (text == null) {
            text = a;
        } else {
            util.errPrint("error: unexpected argument: {s}\n", .{a});
            return 1;
        }
    }

    var db = openCache(alloc);

    var reply_id: ?[]const u8 = null;
    if (reply_ref) |ref| {
        reply_id = toot.resolveStatusId(io, alloc, ref) orelse {
            util.errPrint("error: invalid reply reference: {s}\n", .{ref});
            cache_mod.close(&db);
            return 1;
        };
    } else if (reply_last) {
        reply_id = cache_mod.lastPostId(alloc, &db) orelse {
            util.errPrint("error: no previous post to chain to\n", .{});
            cache_mod.close(&db);
            return 1;
        };
    }

    var editor_text: ?[]const u8 = null;
    if (text == null or text.?.len == 0) {
        const ed = edit.editOpen(alloc) orelse {
            util.errPrint("error: could not run editor\n", .{});
            cache_mod.close(&db);
            return 1;
        };
        if (ed.cancelled) {
            util.errPrint("cancelled: nothing written\n", .{});
            cache_mod.close(&db);
            return 0;
        }
        editor_text = ed.text;
        text = editor_text;
    }

    const rc = toot.postStatus(io, alloc, text.?, reply_id, &db);
    cache_mod.close(&db);
    return rc;
}

fn cmdLs(io: std.Io, alloc: std.mem.Allocator, args: []const []const u8) i32 {
    var type_: ?[]const u8 = null;
    var mobile = false;
    var wrap_lines = false;

    var i: usize = 2;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--mobile") or std.mem.eql(u8, a, "-m")) {
            mobile = true;
        } else if (std.mem.eql(u8, a, "--long") or std.mem.eql(u8, a, "-l")) {
            wrap_lines = true;
        } else if (a.len > 0 and a[0] == '-') {
            util.errPrint("error: unknown ls option: {s}\n", .{a});
            return 1;
        } else if (type_ == null) {
            type_ = a;
        } else {
            util.errPrint("error: unexpected argument: {s}\n", .{a});
            return 1;
        }
    }

    const cfg = config.load(alloc) orelse {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        return 2;
    };
    if (cfg.access_token == null or cfg.instance == null) {
        util.errPrint("error: not logged in. Run `sloptoot login <instance>`.\n", .{});
        return 2;
    }
    var db = openCache(alloc);

    var norm: []const u8 = "profile";
    if (type_ == null) {
        if (mobile) {
            const last_type = cache_mod.lastType(alloc, &db);
            if (last_type) |lt| {
                if (!std.mem.eql(u8, lt, "home") and !std.mem.eql(u8, lt, "profile")) {
                    norm = std.fmt.allocPrint(alloc, "#{s}", .{lt}) catch lt;
                } else {
                    norm = lt;
                }
            } else {
                norm = "profile";
            }
        } else {
            norm = "profile";
        }
    } else if (std.mem.eql(u8, type_.?, "profile")) {
        norm = "profile";
    } else if (std.mem.eql(u8, type_.?, "timeline")) {
        norm = "home";
    } else {
        norm = type_.?;
    }

    const rc = timeline.lsStatuses(io, alloc, &cfg, &db, norm, mobile, wrap_lines);
    cache_mod.close(&db);
    return rc;
}

fn cmdDelete(io: std.Io, alloc: std.mem.Allocator, args: []const []const u8) i32 {
    if (args.len < 3) {
        util.errPrint("usage: sloptoot delete <id-or-url>\n", .{});
        return 1;
    }
    if (args.len > 3) {
        util.errPrint("error: unexpected argument: {s}\n", .{args[3]});
        return 1;
    }
    var db = openCache(alloc);
    const rc = toot.deleteStatus(io, alloc, args[2], &db);
    cache_mod.close(&db);
    return rc;
}

fn cmdView(io: std.Io, alloc: std.mem.Allocator, args: []const []const u8) i32 {
    var ref: ?[]const u8 = null;
    var mobile = false;

    var i: usize = 2;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--mobile") or std.mem.eql(u8, a, "-m")) {
            mobile = true;
        } else if (a.len > 0 and a[0] == '-') {
            util.errPrint("error: unknown view option: {s}\n", .{a});
            return 1;
        } else if (ref == null) {
            ref = a;
        } else {
            util.errPrint("error: unexpected argument: {s}\n", .{a});
            return 1;
        }
    }

    if (ref == null) {
        util.errPrint("usage: sloptoot view <id-or-url> [-m]\n", .{});
        return 1;
    }
    return view.viewStatus(io, alloc, ref, mobile);
}

fn statusActionFor(label: []const u8) []const u8 {
    if (std.mem.eql(u8, label, "boost")) return "reblog";
    if (std.mem.eql(u8, label, "like")) return "favourite";
    if (std.mem.eql(u8, label, "bookmark")) return "bookmark";
    return label;
}

fn cmdAction(io: std.Io, alloc: std.mem.Allocator, args: []const []const u8, label: []const u8) i32 {
    if (args.len < 3) {
        util.errPrint("usage: sloptoot {s} <id-or-url>\n", .{label});
        return 1;
    }
    if (args.len > 3) {
        util.errPrint("error: unexpected argument: {s}\n", .{args[3]});
        return 1;
    }
    return toot.statusAction(io, alloc, args[2], statusActionFor(label));
}

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(alloc);

    if (args.len < 2) {
        printUsage(args[0]);
        std.process.exit(1);
    }

    var rc: i32 = 0;
    const cmd = args[1];

    if (std.mem.eql(u8, cmd, "login")) {
        if (args.len < 3) {
            util.errPrint("usage: {s} login <instance> [--oob] [--unsafe]\n", .{args[0]});
            rc = 1;
        } else {
            var force_oob = false;
            var allow_http = false;
            var instance_arg: ?[]const u8 = null;
            var i: usize = 2;
            while (i < args.len) : (i += 1) {
                const a = args[i];
                if (std.mem.eql(u8, a, "--oob")) {
                    force_oob = true;
                } else if (std.mem.eql(u8, a, "--unsafe")) {
                    allow_http = true;
                } else if (instance_arg == null) {
                    instance_arg = a;
                } else {
                    util.errPrint("error: unexpected argument: {s}\n", .{a});
                    rc = 1;
                    break;
                }
            }
            if (rc == 0 and instance_arg == null) {
                util.errPrint("usage: {s} login <instance> [--oob] [--unsafe]\n", .{args[0]});
                rc = 1;
            } else if (rc == 0) {
                rc = oauth.login(io, alloc, instance_arg.?, force_oob, allow_http);
            }
        }
    } else if (std.mem.eql(u8, cmd, "toot")) {
        rc = cmdToot(io, alloc, args);
    } else if (std.mem.eql(u8, cmd, "ls")) {
        rc = cmdLs(io, alloc, args);
    } else if (std.mem.eql(u8, cmd, "delete")) {
        rc = cmdDelete(io, alloc, args);
    } else if (std.mem.eql(u8, cmd, "view")) {
        rc = cmdView(io, alloc, args);
    } else if (std.mem.eql(u8, cmd, "boost")) {
        rc = cmdAction(io, alloc, args, "boost");
    } else if (std.mem.eql(u8, cmd, "like")) {
        rc = cmdAction(io, alloc, args, "like");
    } else if (std.mem.eql(u8, cmd, "bookmark")) {
        rc = cmdAction(io, alloc, args, "bookmark");
    } else if (std.mem.eql(u8, cmd, "whoami")) {
        rc = cmdWhoami(alloc);
    } else if (std.mem.eql(u8, cmd, "version") or std.mem.eql(u8, cmd, "--version") or std.mem.eql(u8, cmd, "-V")) {
        util.outPrint(alloc, "sloptoot {s}\n{s}\n", .{ VERSION, "https://github.com/jiqiren/sloptoot" });
        rc = 0;
    } else if (std.mem.eql(u8, cmd, "help") or std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h")) {
        printUsage(args[0]);
        rc = 0;
    } else {
        util.errPrint("unknown command: {s}\n", .{cmd});
        printUsage(args[0]);
        rc = 1;
    }

    std.process.exit(@intCast(rc));
}
