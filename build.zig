const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const app = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize, .link_libc = true });
    const prefix = b.option([]const u8, "raylib", "raylib installation prefix") orelse "/opt/homebrew";
    app.addIncludePath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "include" }) });
    app.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "lib" }) });
    app.addRPath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "lib" }) });
    app.linkSystemLibrary("raylib", .{});
    const exe = b.addExecutable(.{ .name = "airspace", .root_module = app });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Launch Airspace").dependOn(&run.step);
    const record = b.addExecutable(.{ .name = "record", .root_module = b.createModule(.{ .root_source_file = b.path("src/record.zig"), .target = target, .optimize = optimize }) });
    const save = b.addRunArtifact(record);
    if (b.args) |args| save.addArgs(args);
    b.step("record", "Save a headless run for the viewer").dependOn(&save.step);
    const branch = b.addRunArtifact(b.addExecutable(.{ .name = "branch", .root_module = b.createModule(.{ .root_source_file = b.path("src/branch.zig"), .target = target, .optimize = optimize }) }));
    if (b.args) |args| branch.addArgs(args);
    b.step("branch", "Compare six policies from a saved tick").dependOn(&branch.step);
    const heatmap = b.addRunArtifact(b.addExecutable(.{ .name = "heatmap", .root_module = b.createModule(.{ .root_source_file = b.path("src/heatmap.zig"), .target = target, .optimize = optimize }) }));
    if (b.args) |args| heatmap.addArgs(args);
    b.step("heatmap", "Export airborne activity by London cell").dependOn(&heatmap.step);
    const compare = b.addExecutable(.{ .name = "compare", .root_module = b.createModule(.{ .root_source_file = b.path("src/compare.zig"), .target = target, .optimize = optimize }) });
    b.step("compare", "Compare six schedulers at two demand levels").dependOn(&b.addRunArtifact(compare).step);
    const sharing = b.addExecutable(.{ .name = "sharing", .root_module = b.createModule(.{ .root_source_file = b.path("src/sharing.zig"), .target = target, .optimize = optimize }) });
    b.step("sharing", "Measure shared dispatch across five paired seeds").dependOn(&b.addRunArtifact(sharing).step);
    const sweep = b.addExecutable(.{ .name = "sweep", .root_module = b.createModule(.{ .root_source_file = b.path("src/sweep.zig"), .target = target, .optimize = optimize }) });
    const experiments = b.addRunArtifact(sweep);
    if (b.args) |args| experiments.addArgs(args);
    b.step("sweep", "Compare Metro policies over paired seeds, demand and weather").dependOn(&experiments.step);
    const bench = b.addExecutable(.{ .name = "bench", .root_module = b.createModule(.{ .root_source_file = b.path("src/bench.zig"), .target = target, .optimize = optimize }) });
    b.step("bench", "Measure headless fleet scaling").dependOn(&b.addRunArtifact(bench).step);
    if (target.result.os.tag == .macos) {
        const audit = b.createModule(.{ .root_source_file = b.path("src/audit.zig"), .target = target, .optimize = optimize, .link_libc = true });
        audit.addCSourceFile(.{ .file = b.path("src/audit.m"), .flags = &.{"-fobjc-arc"} });
        audit.linkFramework("Metal", .{});
        audit.linkFramework("Foundation", .{});
        const check = b.addRunArtifact(b.addExecutable(.{ .name = "audit", .root_module = audit }));
        if (b.args) |args| check.addArgs(args);
        b.step("audit", "Check Metro separation on Apple Silicon").dependOn(&check.step);
    }
    const tests = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("src/parity.zig"), .target = target, .optimize = optimize }) });
    b.step("test", "Run simulation tests").dependOn(&b.addRunArtifact(tests).step);
}
