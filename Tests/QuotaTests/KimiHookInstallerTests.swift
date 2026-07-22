// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class KimiHookInstallerTests: XCTestCase {
    var tempHome: URL!
    var kimiDir: URL!
    var scriptDir: URL!
    var configURL: URL!

    override func setUp() {
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-kimi-hook-\(UUID())")
        kimiDir = tempHome.appendingPathComponent(".kimi-code")
        scriptDir = tempHome.appendingPathComponent(".config/nusto/bin")
        configURL = kimiDir.appendingPathComponent("config.toml")
        try? FileManager.default.createDirectory(at: kimiDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempHome)
    }

    private func makeInstaller() -> KimiHookInstaller {
        KimiHookInstaller(kimiDir: kimiDir, scriptDir: scriptDir)
    }

    func testInstall_writesExecutableScript() throws {
        try makeInstaller().install()
        let script = scriptDir.appendingPathComponent(KimiHookInstaller.scriptName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: script.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: script.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o755)
        let body = try String(contentsOf: script, encoding: .utf8)
        XCTAssertTrue(body.contains(#""source":"kimi""#),
                      "kimi events must be tagged so the listener can pick the kind")
        XCTAssertTrue(body.contains(KimiHookInstaller.eventFilePath))
    }

    func testInstall_appendsHookBlocksForAllTrackedEvents() throws {
        try #"default_model = "kimi-code/k3""#.write(
            to: configURL, atomically: true, encoding: .utf8
        )
        try makeInstaller().install()
        let text = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(text.contains(#"default_model = "kimi-code/k3""#),
                      "existing config content must survive")
        for event in KimiHookInstaller.trackedEvents {
            XCTAssertTrue(text.contains(#"event = "\#(event)""#), "missing hook for \(event)")
            XCTAssertTrue(
                text.contains("\(KimiHookInstaller.scriptName)' \(event)\""),
                "hook command for \(event) must invoke our script"
            )
        }
        XCTAssertTrue(makeInstaller().isInstalled)
    }

    func testInstall_isIdempotent() throws {
        let installer = makeInstaller()
        try installer.install()
        try installer.install()
        let text = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertEqual(
            text.components(separatedBy: "[[hooks]]").count - 1,
            KimiHookInstaller.trackedEvents.count,
            "reinstall must not duplicate our blocks"
        )
    }

    func testInstall_preservesForeignHookBlocks() throws {
        let existing = """
        default_model = "kimi-code/k3"

        [[hooks]]
        event = "Stop"
        command = "'/Users/x/Library/Application Support/OpenIsland/bin/OpenIslandHooks' --source kimi"
        timeout = 45

        [thinking]
        effort = "high"
        """
        try existing.write(to: configURL, atomically: true, encoding: .utf8)
        try makeInstaller().install()
        let text = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(text.contains("OpenIslandHooks"),
                      "other tools' hooks must be left intact")
        XCTAssertTrue(text.contains("[thinking]"))
    }

    func testUninstall_removesOnlyNustoBlocksAndScript() throws {
        let existing = """
        [[hooks]]
        event = "Stop"
        command = "open-island hook"
        timeout = 45
        """
        try existing.write(to: configURL, atomically: true, encoding: .utf8)
        let installer = makeInstaller()
        try installer.install()
        try installer.uninstall()
        let text = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertFalse(text.contains(KimiHookInstaller.scriptName))
        XCTAssertTrue(text.contains("open-island hook"))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: scriptDir.appendingPathComponent(KimiHookInstaller.scriptName).path
        ))
        XCTAssertFalse(installer.isInstalled)
    }

    func testStrippingNustoBlocks_keepsOtherSectionsByteIdentical() {
        let text = """
        default_model = "kimi-code/k3"

        [models."kimi-code/k3"]
        max_context_size = 1048576
        """
        XCTAssertEqual(
            KimiHookInstaller.strippingNustoBlocks(from: text),
            text + "\n",
            "config without our blocks round-trips unchanged (modulo trailing newline)"
        )
    }

    func testIsInstalled_falseWhenScriptMissing() throws {
        // config.toml claims hooks but the script was deleted.
        try KimiHookInstaller.nustoBlocks(scriptPath: "/tmp/x").write(
            to: configURL, atomically: true, encoding: .utf8
        )
        XCTAssertFalse(makeInstaller().isInstalled)
    }
}
