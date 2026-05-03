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
@testable import nusto

final class PinnedMemoryStoreTests: XCTestCase {
    private func ephemeralDefaults() -> UserDefaults {
        // A unique suite per test method so we never touch standard defaults.
        let name = "PinnedMemoryStoreTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    // Stable-id tests live next to the pinned-store ones because both
    // depend on the same filePath#sectionPath identity convention.

    func testStableId_isDeterministicAcrossInstances() {
        let a = MemoryNode(filePath: "/a.md", displayName: "A", content: "x", source: .global)
        let b = MemoryNode(filePath: "/a.md", displayName: "A", content: "different", source: .global)
        // Same filePath + sectionPath → same id, even with different content.
        // This is what lets a re-scan keep nodes' positions stable instead
        // of treating every refresh as a brand-new graph.
        XCTAssertEqual(a.id, b.id)
    }

    func testStableId_differsByFilePath() {
        let a = MemoryNode(filePath: "/a.md", displayName: "A", content: "x", source: .global)
        let b = MemoryNode(filePath: "/b.md", displayName: "A", content: "x", source: .global)
        XCTAssertNotEqual(a.id, b.id)
    }

    func testStableId_differsBySectionPath() {
        let a = MemoryNode(filePath: "/a.md", displayName: "A", content: "x", source: .global)
        let b = MemoryNode(filePath: "/a.md", sectionPath: ["S"], displayName: "S", content: "x", source: .global)
        XCTAssertNotEqual(a.id, b.id)
    }

    func testKey_includesSectionPath() {
        let n1 = MemoryNode(filePath: "/a.md", displayName: "A", content: "x", source: .global)
        let n2 = MemoryNode(filePath: "/a.md", sectionPath: ["Coding", "Style"],
                            displayName: "Style", content: "x", source: .global)
        XCTAssertEqual(PinnedMemoryStore.nodeKey(n1), "/a.md")
        XCTAssertEqual(PinnedMemoryStore.nodeKey(n2), "/a.md#Coding/Style")
    }

    func testToggle_addsAndRemoves() {
        let d = ephemeralDefaults()
        let store = PinnedMemoryStore(defaults: d, key: "k")
        let node = MemoryNode(filePath: "/a.md", displayName: "A", content: "x", source: .global)

        let after1 = store.toggle(node)
        XCTAssertEqual(after1, ["/a.md"])
        XCTAssertEqual(store.load(), ["/a.md"])

        let after2 = store.toggle(node)
        XCTAssertTrue(after2.isEmpty)
        XCTAssertTrue(store.load().isEmpty)
    }

    func testToggle_persistsAcrossInstances() {
        let d = ephemeralDefaults()
        let s1 = PinnedMemoryStore(defaults: d, key: "k")
        let node = MemoryNode(filePath: "/b.md", sectionPath: ["S"],
                              displayName: "B", content: "x", source: .global)
        _ = s1.toggle(node)

        let s2 = PinnedMemoryStore(defaults: d, key: "k")
        XCTAssertEqual(s2.load(), ["/b.md#S"])
    }
}
