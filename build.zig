const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Core library module - pure domain logic, no I/O
    const core_mod = b.addModule("core", .{
        .root_source_file = b.path("src/core.zig"),
        .target = target,
    });

    // I/O module - file operations with atomic writes
    const io_mod = b.addModule("io", .{
        .root_source_file = b.path("src/io.zig"),
        .target = target,
    });

    // MCP module - JSON-RPC protocol handling
    const mcp_mod = b.addModule("mcp", .{
        .root_source_file = b.path("src/mcp.zig"),
        .target = target,
    });

    // CLI executable
    const exe = b.addExecutable(.{
        .name = "devjournal",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "core", .module = core_mod },
                .{ .name = "io", .module = io_mod },
                .{ .name = "mcp", .module = mcp_mod },
            },
        }),
    });
    b.installArtifact(exe);

    // Run step
    const run_step = b.step("run", "Run devjournal");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    // Install man page to zig-out/share/man/man1/
    b.getInstallStep().dependOn(
        &b.addInstallFile(b.path("docs/devjournal.1"), "share/man/man1/devjournal.1").step,
    );

    // Copy binary + man page to the user's local prefix (~/.local/bin), so a
    // plain `zig build` keeps the binary on PATH up to date (no separate
    // install step needed). Reuses the same shell install command that
    // `install-local` exposes.
    const install_cmd = b.addSystemCommand(&.{
        "sh", "-c",
        \\mkdir -p "$HOME/.local/bin" "$HOME/.local/share/man/man1" && cp -f "$1" "$HOME/.local/bin/devjournal" && codesign --sign - --force "$HOME/.local/bin/devjournal" 2>/dev/null; cp -f "$2" "$HOME/.local/share/man/man1/devjournal.1"; echo "Installed to $HOME/.local/bin/devjournal (man page: $HOME/.local/share/man/man1/devjournal.1)"
        \\
    });
    install_cmd.addArg("sh"); // $0
    install_cmd.addArtifactArg(exe); // $1 = binary path
    install_cmd.addFileArg(b.path("docs/devjournal.1")); // $2 = man page path
    install_cmd.step.dependOn(&exe.step);
    // Hook the copy into the default install step so `zig build` runs it.
    b.getInstallStep().dependOn(&install_cmd.step);

    // Explicit alias: `zig build install-local` still works (does the same copy).
    const install_top = b.step("install-local", "Install devjournal to ~/.local/bin/");
    install_top.dependOn(&install_cmd.step);

    // Test step - runs all tests
    const core_tests = b.addTest(.{
        .root_module = core_mod,
    });
    const run_core_tests = b.addRunArtifact(core_tests);

    const io_tests = b.addTest(.{
        .root_module = io_mod,
    });
    const run_io_tests = b.addRunArtifact(io_tests);

    const mcp_tests = b.addTest(.{
        .root_module = mcp_mod,
    });
    const run_mcp_tests = b.addRunArtifact(mcp_tests);

    const main_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "core", .module = core_mod },
                .{ .name = "io", .module = io_mod },
                .{ .name = "mcp", .module = mcp_mod },
            },
        }),
    });
    const run_main_tests = b.addRunArtifact(main_tests);

    const test_step = b.step("test", "Run all tests");
    test_step.dependOn(&run_core_tests.step);
    test_step.dependOn(&run_io_tests.step);
    test_step.dependOn(&run_mcp_tests.step);
    test_step.dependOn(&run_main_tests.step);
}
