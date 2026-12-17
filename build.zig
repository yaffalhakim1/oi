const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const version = b.option([]const u8, "version", "Release version stamped into the binary (default: dev)") orelse "dev";
    const strip = b.option(bool, "strip", "Strip debug info (default: on for release builds)") orelse (optimize != .debug);

    const options = b.addOptions();
    options.addOption([]const u8, "version", version);

    // The web UI (`oi serve --web`): web-next/dist/index.html.gz once
    // `bun run build:web-next` has run, else a page that says how to build it,
    // so a plain `zig build` still needs nothing but Zig.
    const next_dist = exists(b, "web-next/dist");
    if (next_dist) b.dependOnDirectoryContents(b.path("web-next/dist"));
    // The page needs its matching CSP file; without it the placeholder page is
    // safer than a built page whose inline script the browser would block.
    const ui_built = next_dist and exists(b, "web-next/dist/index.html.gz") and exists(b, "web-next/dist/csp.txt");
    options.addOption(bool, "web_ui_gzip", ui_built);

    // quickjs-ng and SQLite, compiled from third_party/ and linked statically.
    const cdeps = b.addLibrary(.{
        .name = "oi_c",
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true, .strip = strip }),
    });
    addCSources(b, cdeps.root_module, optimize);

    const c = b.addTranslateC(.{
        .root_source_file = b.path("src/c/oi_c.h"),
        .target = target,
        .optimize = optimize,
    });
    c.addIncludePath(b.path("third_party/sqlite"));
    c.addIncludePath(b.path("third_party/quickjs-ng"));
    const c_mod = c.createModule();

    // The kernel as a module, shared by the CLI, the C ABI library and tests.
    const oi = b.createModule(.{
        .root_source_file = b.path("src/oi.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = strip,
    });
    oi.addImport("c", c_mod);
    // The TLS shim's plain C header, translated for the oi module.
    const tls_h = b.addTranslateC(.{
        .root_source_file = b.path("third_party/mbedtls_shim/oi_tls.h"),
        .target = target,
        .optimize = optimize,
    });
    tls_h.addIncludePath(b.path("third_party/mbedtls_shim"));
    oi.addImport("tls_c", tls_h.createModule());
    oi.addOptions("build_options", options);
    oi.addAnonymousImport("web_ui", .{ .root_source_file = b.path(if (ui_built) "web-next/dist/index.html.gz" else "src/web_placeholder.html") });
    oi.addAnonymousImport("web_csp", .{ .root_source_file = b.path(if (ui_built) "web-next/dist/csp.txt" else "src/web_placeholder_csp.txt") });
    oi.linkLibrary(cdeps);

    // ./zig-out/bin/oi
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = strip,
    });
    exe_mod.addImport("oi", oi);
    const exe = b.addExecutable(.{ .name = "oi", .root_module = exe_mod });
    b.installArtifact(exe);

    // ./zig-out/bin/oi-launcher: shipped as the installed oi.exe. It reads
    // current.txt and starts the newest build in versions/, so an update never
    // replaces a file that is running.
    const launcher_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = strip,
    });
    const launcher = b.addExecutable(.{ .name = "oi-launcher", .root_module = launcher_mod });
    b.installArtifact(launcher);

    const run = b.addRunArtifact(exe);
    b.step("run", "Run oi").dependOn(&run.step);

    // zig build lib -> ./zig-out/lib/liboi.{so,dylib,dll} + ./zig-out/include/oi.h
    const lib_mod = b.createModule(.{
        .root_source_file = b.path("src/lib.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .pic = true,
        .strip = strip,
    });
    lib_mod.addImport("oi", oi);
    const lib = b.addLibrary(.{ .name = "oi", .linkage = .dynamic, .root_module = lib_mod });
    const lib_step = b.step("lib", "Build liboi, the C ABI shared library (include/oi.h)");
    lib_step.dependOn(&b.addInstallArtifact(lib, .{}).step);
    lib_step.dependOn(&b.addInstallHeaderFile(b.path("include/oi.h"), "oi.h").step);

    // zig build test: the kernel module and the CLI's own tests
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = oi })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = exe_mod })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = launcher_mod })).step);

    // zig build e2e: the offline end-to-end suite against this build (needs
    // python3, curl, sqlite3 and a C compiler for the C ABI check)
    const e2e = b.addSystemCommand(&.{"bash"});
    e2e.addFileArg(b.path("tests/e2e.sh"));
    e2e.addArtifactArg(exe);
    e2e.step.dependOn(lib_step);
    e2e.has_side_effects = true;
    b.step("e2e", "Run the end-to-end suite (tests/e2e.sh)").dependOn(&e2e.step);
}

fn exists(b: *std.Build, sub_path: []const u8) bool {
    b.root.access(b.graph.io, sub_path, .{}) catch return false;
    return true;
}

fn addCSources(b: *std.Build, m: *std.Build.Module, optimize: std.builtin.OptimizeMode) void {    const qjs_flags: []const []const u8 = if (optimize == .debug)
        &.{ "-D_GNU_SOURCE", "-w", "-fno-sanitize=undefined" }
    else
        &.{ "-D_GNU_SOURCE", "-DNDEBUG", "-w", "-fno-sanitize=undefined" };
    m.addCSourceFiles(.{
        .root = b.path("third_party/quickjs-ng"),
        .files = &.{ "quickjs.c", "libregexp.c", "libunicode.c", "dtoa.c" },
        .flags = qjs_flags,
    });
    const sqlite_base = [_][]const u8{
        "-DSQLITE_THREADSAFE=2",
        "-DSQLITE_OMIT_LOAD_EXTENSION",
        "-DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1",
        "-DSQLITE_DQS=0",
        "-DSQLITE_DEFAULT_MEMSTATUS=0",
        "-DSQLITE_TEMP_STORE=2",
        "-DSQLITE_USE_ALLOCA",
        "-DSQLITE_DEFAULT_FOREIGN_KEYS=1",
        "-DSQLITE_LIKE_DOESNT_MATCH_BLOBS",
        "-DSQLITE_DEFAULT_LOOKASIDE=512,64",
        "-DSQLITE_OMIT_DEPRECATED",
        "-DSQLITE_OMIT_SHARED_CACHE",
        "-DSQLITE_OMIT_PROGRESS_CALLBACK",
        "-DSQLITE_OMIT_TRACE",
        "-DSQLITE_OMIT_AUTHORIZATION",
        "-DSQLITE_OMIT_DECLTYPE",
        "-DSQLITE_OMIT_COMPLETE",
        "-DSQLITE_OMIT_TCL_VARIABLE",
        "-DSQLITE_OMIT_UTF16",
        "-w",
        "-fno-sanitize=undefined",
    };
    const sqlite_release = sqlite_base ++ [_][]const u8{"-DNDEBUG"};
    m.addCSourceFiles(.{
        .root = b.path("third_party/sqlite"),
        .files = &.{"sqlite3.c"},
        .flags = if (optimize == .debug) &sqlite_base else &sqlite_release,
    });

    // mbedTLS, for the OpenTunnel TLS front end (Zig has no TLS server). Only
    // the modules a TLS 1.2 server needs: ECDSA P-256, AES-GCM, SHA-2, PEM,
    // X.509 parsing, no TLS 1.3, no sockets, no PSK, no DTLS.
    const tls_flags: []const []const u8 = &.{ "-w", "-DMBEDTLS_CONFIG_FILE=\"oi_config.h\"" };
    m.addIncludePath(b.path("third_party/mbedtls-3.6.2/include"));
    m.addIncludePath(b.path("third_party/mbedtls-3.6.2"));
    m.addIncludePath(b.path("third_party/mbedtls_shim"));
    m.addCSourceFiles(.{
        .root = b.path("third_party/mbedtls-3.6.2/library"),
        .files = &.{
            "aes.c",              "asn1parse.c",   "asn1write.c",     "base64.c",
            "bignum.c",           "bignum_core.c", "bignum_mod.c",    "bignum_mod_raw.c",
            "cipher.c",           "cipher_wrap.c", "constant_time.c", "ctr_drbg.c",
            "ecdh.c",             "ecdsa.c",       "ecp.c",           "ecp_curves.c",
            "ecp_curves_new.c",   "entropy.c",     "entropy_poll.c",  "error.c",
            "gcm.c",              "md.c",          "oid.c",           "pem.c",
            "pk.c",               "pk_ecc.c",      "pk_wrap.c",       "pkparse.c",
            "platform.c",         "platform_util.c", "sha1.c",        "sha256.c",
            "sha512.c",           "ssl_ciphersuites.c", "ssl_msg.c",  "ssl_tls.c",
            "ssl_tls12_server.c", "ssl_tls12_client.c", "ssl_ciphersuites.c",
            "version.c",          "x509.c",        "x509_crt.c",
        },
        .flags = tls_flags,
    });
    m.addCSourceFile(.{ .file = b.path("third_party/mbedtls_shim/oi_tls.c"), .flags = tls_flags });
    // QR Codes for `oi pair`: Nayuki's MIT encoder and a half-block renderer.
    m.addCSourceFiles(.{
        .root = b.path("third_party/qrcodegen"),
        .files = &.{ "qrcodegen.c", "oi_qr.c" },
        .flags = &.{"-w"},
    });
    // Entropy on Windows comes from BCryptGenRandom; mbedTLS's X.509 parser
    // calls inet_pton for IP subjectAltNames, which ws2_32 provides. Neither
    // library exists off Windows, so they are linked only there.
    if (m.resolved_target.?.result.os.tag == .windows) {
        m.linkSystemLibrary("bcrypt", .{});
        m.linkSystemLibrary("ws2_32", .{});
    }
}
