const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const app = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize, .link_libc = true });
    const prefix = b.option([]const u8, "raylib", "raylib installation prefix") orelse "/opt/homebrew";
    const bindings = b.addTranslateC(.{ .root_source_file = b.path("src/bindings.h"), .target = target, .optimize = optimize });
    bindings.addIncludePath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "include" }) });
    app.addImport("bindings", bindings.createModule());
    app.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "lib" }) });
    app.addRPath(.{ .cwd_relative = b.pathJoin(&.{ prefix, "lib" }) });
    app.linkSystemLibrary("raylib", .{});
    app.linkSystemLibrary("z", .{});
    app.linkFramework("OpenGL", .{});
    // Only the viewer needs the packed streams. Cache each city independently.
    const pack = b.createModule(.{ .root_source_file = b.path("src/pack.zig"), .target = b.graph.host, .optimize = .small, .link_libc = true });
    pack.linkSystemLibrary("z", .{});
    const packer = b.addExecutable(.{ .name = "pack", .root_module = pack });
    inline for (std.enums.values(std.meta.DeclEnum(@import("src/data/sweep_ids.zig")))) |map| {
        const name = @tagName(map);
        const dir = if (map == .london) "src/data/" else "src/data/" ++ name ++ "/";
        const tiles = b.path(dir ++ "tiles.bin");
        const step = b.addRunArtifact(packer);
        step.addFileArg(tiles);
        step.addFileArg(b.path(dir ++ if (map == .london) "london.bin" else "map.bin"));
        app.addAnonymousImport(name ++ ".tiles", .{ .root_source_file = tiles });
        app.addAnonymousImport(name ++ ".bin", .{ .root_source_file = step.addOutputFileArg2(name ++ ".bin", .{}) });
    }
    const exe = b.addExecutable(.{ .name = "airspace", .root_module = app });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Launch Airspace").dependOn(&run.step);
    const record = b.addExecutable(.{ .name = "record", .root_module = b.createModule(.{ .root_source_file = b.path("src/record.zig"), .target = target, .optimize = optimize }) });
    const save = b.addRunArtifact(record);
    save.addPassthruArgs();
    b.step("record", "Save a headless run for the viewer").dependOn(&save.step);
    const branch = b.addRunArtifact(b.addExecutable(.{ .name = "branch", .root_module = b.createModule(.{ .root_source_file = b.path("src/branch.zig"), .target = target, .optimize = optimize }) }));
    branch.addPassthruArgs();
    b.step("branch", "Compare dispatch policies or weather from a saved tick").dependOn(&branch.step);
    const heatmap = b.addRunArtifact(b.addExecutable(.{ .name = "heatmap", .root_module = b.createModule(.{ .root_source_file = b.path("src/heatmap.zig"), .target = target, .optimize = optimize }) }));
    heatmap.addPassthruArgs();
    b.step("heatmap", "Export airborne activity by map cell").dependOn(&heatmap.step);
    const heatmap_index = b.addRunArtifact(b.addExecutable(.{ .name = "heatmap-index", .root_module = b.createModule(.{ .root_source_file = b.path("src/heat_index.zig"), .target = target, .optimize = optimize }) }));
    heatmap_index.addPassthruArgs();
    b.step("heatmap-index", "Index a saved recording for heatmaps").dependOn(&heatmap_index.step);
    const compare = b.addExecutable(.{ .name = "compare", .root_module = b.createModule(.{ .root_source_file = b.path("src/compare.zig"), .target = target, .optimize = optimize }) });
    b.step("compare", "Compare six schedulers at two demand levels").dependOn(&b.addRunArtifact(compare).step);
    const sharing = b.addExecutable(.{ .name = "sharing", .root_module = b.createModule(.{ .root_source_file = b.path("src/sharing.zig"), .target = target, .optimize = optimize }) });
    b.step("sharing", "Measure shared dispatch across five paired seeds").dependOn(&b.addRunArtifact(sharing).step);
    const sweep = b.addExecutable(.{ .name = "sweep", .root_module = b.createModule(.{ .root_source_file = b.path("src/sweep.zig"), .target = target, .optimize = optimize }) });
    const experiments = b.addRunArtifact(sweep);
    experiments.addPassthruArgs();
    b.step("sweep", "Compare Metro policies over paired seeds, demand and weather").dependOn(&experiments.step);
    const demand = b.addRunArtifact(b.addExecutable(.{ .name = "demand", .root_module = b.createModule(.{ .root_source_file = b.path("src/demand.zig"), .target = target, .optimize = optimize }) }));
    demand.addPassthruArgs();
    b.step("demand", "Export five-minute Metro demand and congestion by depot").dependOn(&demand.step);
    const bench = b.addExecutable(.{ .name = "bench", .root_module = b.createModule(.{ .root_source_file = b.path("src/bench.zig"), .target = target, .optimize = optimize }) });
    const scaling = b.addRunArtifact(bench);
    scaling.addPassthruArgs();
    b.step("bench", "Measure headless fleet scaling").dependOn(&scaling.step);
    if (target.result.os.tag == .macos) {
        inline for (.{
            .{ "profile", "src/profile.zig", "Compare Zig and Metal forces on identical flight snapshots" },
            .{ "metal-bench", "src/batch.zig", "Compare CPU and pipelined Metal flight simulations" },
            .{ "metal-sweep", "src/metal_sweep.zig", "Run paired Metro experiments with adaptive Metal batching" },
        }) |tool| {
            const module = b.createModule(.{ .root_source_file = b.path(tool[1]), .target = target, .optimize = optimize, .link_libc = true });
            module.addCSourceFile(.{ .file = b.path("src/batch.m"), .flags = &.{"-fobjc-arc"} });
            module.linkFramework("Metal", .{});
            module.linkFramework("Foundation", .{});
            const binary = b.addExecutable(.{ .name = tool[0], .root_module = module });
            const step = b.step(tool[0], tool[2]);
            if (std.mem.eql(u8, tool[0], "metal-sweep")) {
                const parity = b.addTest(.{ .root_module = module, .filters = &.{"Metal sweep switches"} });
                const verify = b.addRunArtifact(parity);
                verify.has_side_effects = true;
                b.step("metal-test", "Compare Metal sweeps against CPU flight and accounting state").dependOn(&verify.step);
                b.step("install-metal-sweep", "Install Metal sweep").dependOn(&b.addInstallArtifact(binary, .{}).step);
            }
            const measure = b.addRunArtifact(binary);
            measure.addPassthruArgs();
            step.dependOn(&measure.step);
        }
        const viewer_test = b.addTest(.{ .root_module = app, .filters = &.{"offscreen viewer"} });
        const smoke = b.addRunArtifact(viewer_test);
        smoke.has_side_effects = true;
        b.step("viewer-test", "Render and check the viewer without a window").dependOn(&smoke.step);
        const audit = b.createModule(.{ .root_source_file = b.path("src/audit.zig"), .target = target, .optimize = optimize, .link_libc = true });
        audit.addCSourceFile(.{ .file = b.path("src/audit.m"), .flags = &.{"-fobjc-arc"} });
        audit.linkFramework("Metal", .{});
        audit.linkFramework("Foundation", .{});
        const check = b.addRunArtifact(b.addExecutable(.{ .name = "audit", .root_module = audit }));
        check.addPassthruArgs();
        b.step("audit", "Check Metro separation on Apple Silicon").dependOn(&check.step);
    }
    const tests = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("src/parity.zig"), .target = target, .optimize = optimize }) });
    b.step("test", "Run simulation tests").dependOn(&b.addRunArtifact(tests).step);
}
