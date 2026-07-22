// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import XCTest
@testable import Nusto

final class MemoryScannerTests: XCTestCase {
    var tempHome: URL!

    override func setUp() {
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-mem-\(UUID())")
        try? FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempHome)
    }

    func testScan_findsGlobalClaudeMd() async throws {
        let claudeDir = tempHome.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let global = claudeDir.appendingPathComponent("CLAUDE.md")
        try "global content".write(to: global, atomically: true, encoding: .utf8)

        let scanner = MemoryScanner(homeDirectory: tempHome)
        let nodes = try await scanner.scan()
        XCTAssertTrue(nodes.contains { $0.source == .global })
    }

    func testScan_findsKimiAgentsMdAsGlobal() async throws {
        let kimiDir = tempHome.appendingPathComponent(".kimi-code")
        try FileManager.default.createDirectory(at: kimiDir, withIntermediateDirectories: true)
        let global = kimiDir.appendingPathComponent("AGENTS.md")
        try "kimi global instructions".write(to: global, atomically: true, encoding: .utf8)

        let scanner = MemoryScanner(homeDirectory: tempHome)
        let nodes = try await scanner.scan()
        XCTAssertTrue(nodes.contains {
            $0.source == .global && $0.filePath == global.path
        })
    }

    func testScan_findsAutoMemoryFiles() async throws {
        let projDir = tempHome.appendingPathComponent(".claude/projects/-Users-foo-proj/memory")
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
        let mem = projDir.appendingPathComponent("topic.md")
        try """
        ---
        name: topic memory
        description: ok
        type: project
        ---
        Body
        """.write(to: mem, atomically: true, encoding: .utf8)

        let scanner = MemoryScanner(homeDirectory: tempHome)
        let nodes = try await scanner.scan()
        XCTAssertTrue(nodes.contains { $0.source == .autoMemory && $0.displayName == "topic memory" })
    }

    func testScan_findsProjectClaudeMd() async throws {
        // Project CLAUDE.md scanning is context-aware; test via the explicit projectScan API
        let projDir = tempHome.appendingPathComponent("Projects/myproj")
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
        let mem = projDir.appendingPathComponent("CLAUDE.md")
        try "## Coding\nUse vim.".write(to: mem, atomically: true, encoding: .utf8)

        let scanner = MemoryScanner(homeDirectory: tempHome)
        let nodes = try await scanner.scanProject(at: projDir)
        XCTAssertTrue(nodes.contains { $0.source == .userClaudeMd })
        XCTAssertTrue(nodes.contains { $0.displayName == "Coding" })  // H2 sub-node
    }

    func testScanFilesMatchesLegacyUnicodeDecoding() async throws {
        let claudeDir = tempHome.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let global = claudeDir.appendingPathComponent("CLAUDE.md")
        let content = "café"
        let utf16LittleEndian = try XCTUnwrap(content.data(using: .utf16LittleEndian))
        let utf16BigEndian = try XCTUnwrap(content.data(using: .utf16BigEndian))
        let samples: [(String, Data)] = [
            ("UTF-8", Data(content.utf8)),
            ("UTF-8 BOM", Data([0xEF, 0xBB, 0xBF]) + Data(content.utf8)),
            ("UTF-16LE BOM", Data([0xFF, 0xFE]) + utf16LittleEndian),
            ("UTF-16BE BOM", Data([0xFE, 0xFF]) + utf16BigEndian)
        ]
        let scanner = MemoryScanner(homeDirectory: tempHome)

        for (name, bytes) in samples {
            try bytes.write(to: global)
            let files = try await scanner.scanFiles(scope: .defaultsLegacy)
            let file = try XCTUnwrap(
                files.first { $0.filePath == global.path },
                "expected legacy decoder to accept \(name)"
            )
            XCTAssertEqual(file.text, content, name)
            XCTAssertEqual(file.sourceBytes, bytes, name)
        }
    }

    func testScanFilesRejectsLegacyUnsupportedEncodings() async throws {
        let claudeDir = tempHome.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let global = claudeDir.appendingPathComponent("CLAUDE.md")
        let samples: [(String, Data)] = [
            ("Latin-1", Data([0x63, 0x61, 0x66, 0xE9])),
            ("invalid bytes", Data([0xFF, 0xFF, 0xFF]))
        ]
        let scanner = MemoryScanner(homeDirectory: tempHome)

        for (name, bytes) in samples {
            try bytes.write(to: global)
            let files = try await scanner.scanFiles(scope: .defaultsLegacy)
            XCTAssertFalse(
                files.contains { $0.filePath == global.path },
                "expected legacy decoder to reject \(name)"
            )
        }
    }
}
