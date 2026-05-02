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

final class MemoryParserTests: XCTestCase {
    func testParser_extractsFrontmatter() throws {
        let text = """
        ---
        name: test memory
        description: a thing
        type: feedback
        ---

        Body content here.
        """
        let result = try MemoryParser.parse(text, filePath: "/tmp/x.md", source: .autoMemory)
        XCTAssertEqual(result.nodes.count, 1)
        XCTAssertEqual(result.nodes.first?.displayName, "test memory")
        XCTAssertTrue(result.nodes.first!.content.contains("Body"))
    }

    func testParser_returnsBaseNodeForNonFrontmatter() throws {
        let text = "Just some markdown without frontmatter."
        let result = try MemoryParser.parse(text, filePath: "/tmp/CLAUDE.md", source: .userClaudeMd)
        XCTAssertEqual(result.nodes.count, 1)
        XCTAssertEqual(result.nodes.first?.displayName, "CLAUDE.md")
    }

    func testParser_extractsH2Subnodes() throws {
        let text = """
        # CLAUDE.md

        ## Tech stack
        We use Effect.ts.

        ## Coding style
        Use double quotes.
        """
        let result = try MemoryParser.parse(text, filePath: "/proj/CLAUDE.md", source: .userClaudeMd)
        XCTAssertEqual(result.nodes.count, 3, "Root + 2 H2 sub-nodes")
        XCTAssertTrue(result.nodes.contains { $0.displayName == "Tech stack" })
        XCTAssertTrue(result.nodes.contains { $0.displayName == "Coding style" })
    }

    func testParser_extractsH3UnderH2() throws {
        let text = """
        ## Section A
        intro
        ### Subsection 1
        detail
        """
        let result = try MemoryParser.parse(text, filePath: "/x.md", source: .userClaudeMd)
        XCTAssertTrue(result.nodes.contains { $0.displayName == "Section A" })
        XCTAssertTrue(result.nodes.contains { $0.displayName == "Subsection 1" })
        XCTAssertEqual(
            result.nodes.first(where: { $0.displayName == "Subsection 1" })?.sectionPath,
            ["Section A", "Subsection 1"]
        )
    }

    func testParser_extractsExplicitReferences() throws {
        let text = """
        Backend code lives in [server](server.md).
        Also see CLAUDE.md.
        """
        let result = try MemoryParser.parse(text, filePath: "/x.md", source: .userClaudeMd)
        XCTAssertTrue(result.references.contains("server.md") || result.references.contains { $0.contains("server.md") })
        XCTAssertTrue(result.references.contains { $0.contains("CLAUDE.md") })
    }
}
