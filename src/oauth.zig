const std = @import("std");
const util = @import("util.zig");
const http = @import("http.zig");
const base64 = @import("base64.zig");
const browser = @import("browser.zig");
const loopback = @import("loopback.zig");
const config = @import("config.zig");
const c = util.c;

pub const OOB_REDIRECT_URI = "urn:ietf:wg:oauth:2.0:oob";
pub const CLIENT_NAME = "slop TooT";
pub const SCOPES = "read write";

pub const AppCredentials = struct {
    client_id: []const u8,
    client_secret: []const u8,
};

fn joinUrl(alloc: std.mem.Allocator, instance: []const u8, path: []const u8) ![]u8 {
    return try std.fmt.allocPrint(alloc, "{s}{s}", .{ instance, path });
}

pub fn registerApp(io: std.Io, alloc: std.mem.Allocator, instance: []const u8, redirect_uris: []const u8) ?AppCredentials {
    const url = joinUrl(alloc, instance, "/api/v1/apps") catch return null;
    const fields = [_]http.Field{
        .{ .key = "client_name", .value = CLIENT_NAME },
        .{ .key = "redirect_uris", .value = redirect_uris },
        .{ .key = "scopes", .value = SCOPES },
    };
    const resp = http.postForm(io, alloc, url, &fields, null) orelse return null;
    if (resp.status < 200 or resp.status >= 300) return null;
    const root = util.jsonParse(alloc, resp.body) orelse return null;
    const obj = util.jsonObj(root) orelse return null;
    const cid = util.jsonStr(obj, "client_id") orelse return null;
    const csec = util.jsonStr(obj, "client_secret") orelse return null;
    return .{
        .client_id = alloc.dupe(u8, cid) catch return null,
        .client_secret = alloc.dupe(u8, csec) catch return null,
    };
}

pub fn buildAuthorizeUrl(
    alloc: std.mem.Allocator,
    instance: []const u8,
    client_id: []const u8,
    redirect_uri: []const u8,
    scope: []const u8,
    code_challenge: []const u8,
    state: []const u8,
) ![]u8 {
    const e_client = try http.urlencode(alloc, client_id);
    const e_redir = try http.urlencode(alloc, redirect_uri);
    const e_scope = try http.urlencode(alloc, scope);
    const e_cc = try http.urlencode(alloc, code_challenge);
    const e_state = try http.urlencode(alloc, state);
    return try std.fmt.allocPrint(
        alloc,
        "{s}/oauth/authorize?response_type=code&client_id={s}&redirect_uri={s}&scope={s}&code_challenge={s}&code_challenge_method=S256&state={s}",
        .{ instance, e_client, e_redir, e_scope, e_cc, e_state },
    );
}

pub fn exchangeToken(
    io: std.Io,
    alloc: std.mem.Allocator,
    instance: []const u8,
    code: []const u8,
    client_id: []const u8,
    client_secret: []const u8,
    redirect_uri: []const u8,
    code_verifier: []const u8,
) ?[]const u8 {
    const url = joinUrl(alloc, instance, "/oauth/token") catch return null;
    const fields = [_]http.Field{
        .{ .key = "grant_type", .value = "authorization_code" },
        .{ .key = "code", .value = code },
        .{ .key = "client_id", .value = client_id },
        .{ .key = "client_secret", .value = client_secret },
        .{ .key = "redirect_uri", .value = redirect_uri },
        .{ .key = "code_verifier", .value = code_verifier },
    };
    const resp = http.postForm(io, alloc, url, &fields, null) orelse return null;
    if (resp.status < 200 or resp.status >= 300) {
        if (util.getenv("SLOPTOOT_DEBUG") != null) {
            util.errPrint("[debug] token endpoint HTTP {d}: {s}\n", .{ resp.status, resp.body });
        }
        return null;
    }
    const root = util.jsonParse(alloc, resp.body) orelse return null;
    const obj = util.jsonObj(root) orelse return null;
    const tok = util.jsonStr(obj, "access_token") orelse return null;
    return alloc.dupe(u8, tok) catch null;
}

pub const VerifyResult = struct {
    username: []const u8,
    account_id: ?[]const u8,
};

pub fn verifyCredentials(io: std.Io, alloc: std.mem.Allocator, instance: []const u8, access_token: []const u8) ?VerifyResult {
    const url = joinUrl(alloc, instance, "/api/v1/accounts/verify_credentials") catch return null;
    const resp = http.get(io, alloc, url, access_token) orelse return null;
    if (resp.status < 200 or resp.status >= 300) return null;
    const root = util.jsonParse(alloc, resp.body) orelse return null;
    const obj = util.jsonObj(root) orelse return null;
    const u = util.jsonStr(obj, "username") orelse return null;
    const id = util.jsonStr(obj, "id");
    return .{
        .username = alloc.dupe(u8, u) catch return null,
        .account_id = if (id) |v| (alloc.dupe(u8, v) catch null) else null,
    };
}

pub fn login(io: std.Io, alloc: std.mem.Allocator, instance_arg: []const u8, force_oob: bool, allow_http: bool) i32 {
    const instance = if (std.mem.startsWith(u8, instance_arg, "http://") or std.mem.startsWith(u8, instance_arg, "https://"))
        (alloc.dupe(u8, instance_arg) catch return 3)
    else
        (std.fmt.allocPrint(alloc, "https://{s}", .{instance_arg}) catch return 3);

    if (std.mem.startsWith(u8, instance, "http://") and !allow_http) {
        util.errPrint(
            "error: refusing to log in over cleartext http:// — the access token would travel unencrypted.\n       Use https://, or pass --unsafe to override.\n",
            .{},
        );
        return 1;
    }

    const verifier = base64.randomVerifier(io, alloc, 32) catch return 3;
    var digest: [32]u8 = undefined;
    base64.sha256Once(verifier, &digest);
    const challenge = base64.base64urlEncode(alloc, &digest) catch return 3;
    const state = base64.randomVerifier(io, alloc, 16) catch return 3;

    var port: u16 = 0;
    var lb_fd: c_int = -1;
    const use_loopback = !force_oob and loopback.listen(&port, &lb_fd);
    var loopback_uri: ?[]const u8 = null;
    const redirect_uri: []const u8 = if (use_loopback) blk: {
        loopback_uri = loopback.redirectUri(alloc, port) catch return 3;
        break :blk loopback_uri.?;
    } else OOB_REDIRECT_URI;

    const redirect_uris_buf = if (use_loopback)
        (std.fmt.allocPrint(alloc, "{s}\n{s}", .{ loopback_uri.?, OOB_REDIRECT_URI }) catch return 3)
    else
        OOB_REDIRECT_URI;

    const app = registerApp(io, alloc, instance, redirect_uris_buf) orelse {
        util.errPrint("error: failed to register app with {s}\n", .{instance});
        if (use_loopback) _ = c.close(lb_fd);
        return 3;
    };

    const auth_url = buildAuthorizeUrl(alloc, instance, app.client_id, redirect_uri, SCOPES, challenge, state) catch {
        if (use_loopback) _ = c.close(lb_fd);
        return 3;
    };

    util.outPrint(alloc, "Opening browser for authorization:\n{s}\n", .{auth_url});
    const opened = browser.openBrowser(alloc, auth_url);
    if (!opened) {
        util.outPrint(alloc, "Could not open browser automatically. Open this URL manually:\n{s}\n", .{auth_url});
    }

    var code: ?[]const u8 = null;
    if (use_loopback) {
        util.outPrint(alloc, "Waiting for callback on http://127.0.0.1:{d}/ ...\n", .{port});
        var r: loopback.Result = .{};
        if (!loopback.acceptOnce(alloc, lb_fd, state, 300, &r)) {
            util.errPrint("error: did not receive authorization callback\n", .{});
            _ = c.close(lb_fd);
            return 3;
        }
        _ = c.close(lb_fd);
        code = r.code;
        if (r.err) |e| {
            util.errPrint("error: authorization server returned: {s}\n", .{e});
        }
    } else {
        util.outWrite("After authorizing, paste the displayed code here:\n> ");
        util.flushOut();
        var buf: [1024]u8 = undefined;
        const got = c.fgets(@ptrCast(&buf), buf.len, util.stdinFile());
        if (got == null) return 1;
        const raw = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf)), 0);
        var end: usize = raw.len;
        for (raw, 0..) |ch, i| {
            if (ch == '\r' or ch == '\n') {
                end = i;
                break;
            }
        }
        code = alloc.dupe(u8, raw[0..end]) catch return 1;
    }

    if (code == null or code.?.len == 0) {
        util.errPrint("error: no authorization code\n", .{});
        return 1;
    }

    const access_token = exchangeToken(io, alloc, instance, code.?, app.client_id, app.client_secret, redirect_uri, verifier) orelse {
        util.errPrint("error: token exchange failed\n", .{});
        return 3;
    };

    const verify = verifyCredentials(io, alloc, instance, access_token) orelse {
        util.errPrint("error: verify_credentials failed (token may still work)\n", .{});
        return 3;
    };

    const cfg: config.Config = .{
        .instance = instance,
        .client_id = app.client_id,
        .client_secret = app.client_secret,
        .access_token = access_token,
        .account_id = verify.account_id orelse "",
        .username = verify.username,
    };
    if (!config.save(alloc, cfg)) {
        util.errPrint("error: failed to save config\n", .{});
        return 3;
    }

    util.outPrint(alloc, "Logged in as @{s}@{s}\n", .{ verify.username, instance_arg });
    return 0;
}
