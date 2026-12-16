const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const os = target.result.os.tag;

    // The library dimna imports: serial port, port discovery (and later protocol, readback,
    // device, sim). No GUI, no dimna.
    const master8 = b.addModule("master8", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        // macOS has no stable syscall ABI: termios goes through libc there.
        .link_libc = if (os == .macos) true else null,
    });
    // Windows' own libraries; Zig brings their import libraries, so no pkg-config (as dimna).
    const win_lib: std.Build.Module.LinkSystemLibraryOptions = .{ .use_pkg_config = .no };
    if (os == .windows) {
        master8.linkSystemLibrary("setupapi", win_lib);
        master8.linkSystemLibrary("advapi32", win_lib);
    }

    const exe = b.addExecutable(.{
        .name = "m8ctl",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "master8", .module = master8 },
                // The panel's terminal UI. The library (master8) does not depend on it.
                .{ .name = "vaxis", .module = b.dependency("vaxis", .{ .target = target, .optimize = optimize }).module("vaxis") },
            },
        }),
    });
    if (os == .windows) exe.root_module.linkSystemLibrary("winmm", win_lib);
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs();
    b.step("run", "Run m8ctl").dependOn(&run.step);

    // The library's tests run against replies captured from the real box (testdata/).
    const lib_tests = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = if (os == .macos) true else null,
    });
    if (os == .windows) {
        lib_tests.linkSystemLibrary("setupapi", win_lib);
        lib_tests.linkSystemLibrary("advapi32", win_lib);
    }
    const capture = "testdata/probe-2026-12-04-8N1/";
    const fixtures = [_][2][]const u8{
        .{ "fixture/check-all", capture ++ "01-check-all-19200.bin" },
        .{ "fixture/check-ch1", capture ++ "02-check-ch1-19200.bin" },
        .{ "fixture/check-conn", capture ++ "03-check-conn-19200.bin" },
        .{ "fixture/check-modes", capture ++ "04-check-modes-19200.bin" },
    };
    for (fixtures) |f| lib_tests.addAnonymousImport(f[0], .{ .root_source_file = b.path(f[1]) });

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = lib_tests })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = exe.root_module })).step);
}
