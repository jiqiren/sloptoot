const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Always import the pure-Zig image package (PNG/JPEG/GIF/WebP, including
    // animated WebP decode and PNG encode).
    const image_dep = b.dependency("image", .{ .target = target, .optimize = optimize });
    const image_mod = image_dep.module("image");

    // Zig 0.17 has no @cImport. Generate a small header of system includes at
    // build time and translate it, so the repository contains no C sources.
    const wf = b.addWriteFiles();
    const header = wf.add("deps.h",
        \\#include <stdio.h>
        \\#include <stdlib.h>
        \\#include <string.h>
        \\#include <unistd.h>
        \\#include <fcntl.h>
        \\#include <errno.h>
        \\#include <sys/stat.h>
        \\#include <sys/ioctl.h>
        \\#include <sys/socket.h>
        \\#include <sys/time.h>
        \\#include <sys/wait.h>
        \\#include <netinet/in.h>
        \\#include <arpa/inet.h>
        \\#include <poll.h>
        \\#include <termios.h>
        \\#include <time.h>
        \\#include <sqlite3.h>
    );

    const tc = b.addTranslateC(.{
        .root_source_file = header,
        .target = target,
        .optimize = optimize,
    });
    const sqlite_cflags = b.run(&.{ "pkg-config", "--cflags", "sqlite3" });
    var flag_it = std.mem.tokenizeAny(u8, sqlite_cflags, " \t\r\n");
    while (flag_it.next()) |flag| {
        if (std.mem.startsWith(u8, flag, "-I")) {
            const dir = flag[2..];
            if (dir.len > 0) tc.addIncludePath(.{ .cwd_relative = dir });
        }
    }
    const deps_mod = tc.createModule();

    const imports = [_]std.Build.Module.Import{
        .{ .name = "deps", .module = deps_mod },
        .{ .name = "image", .module = image_mod },
    };

    const slop_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &imports,
    });
    slop_mod.linkSystemLibrary("sqlite3", .{ .use_pkg_config = .yes });

    const test_imports = [_]std.Build.Module.Import{
        .{ .name = "deps", .module = deps_mod },
        .{ .name = "image", .module = image_mod },
        .{ .name = "sloptoot", .module = slop_mod },
    };

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &imports,
    });
    exe_mod.linkSystemLibrary("sqlite3", .{ .use_pkg_config = .yes });

    const exe = b.addExecutable(.{
        .name = "sloptoot",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "Run sloptoot");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    run_step.dependOn(&run_cmd.step);

    const test_step = b.step("test", "Run all tests");
    const test_names = [_][]const u8{
        "crypto",
        "config",
        "loopback",
        "cache",
        "media_cache",
        "image",
    };
    inline for (test_names) |name| {
        const tmod = b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/{s}_test.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &test_imports,
        });
        tmod.linkSystemLibrary("sqlite3", .{ .use_pkg_config = .yes });
        const t = b.addTest(.{
            .name = name ++ "_test",
            .root_module = tmod,
        });
        const run_t = b.addRunArtifact(t);
        test_step.dependOn(&run_t.step);
    }
}
