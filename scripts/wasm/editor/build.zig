// ZLS adapter from zigtools/playground 60baeb6b2bba8686adb8557d9484688ff9106862
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi });
    const zls = b.dependency("zls", .{ .target = target, .optimize = .ReleaseSmall });
    const exe = b.addExecutable(.{
        .name = "zls",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/zls.zig"),
            .target = target,
            .optimize = .ReleaseSmall,
            .imports = &.{.{ .name = "zls", .module = zls.module("zls") }},
        }),
    });
    exe.entry = .disabled;
    exe.rdynamic = true;
    b.installArtifact(exe);
}
