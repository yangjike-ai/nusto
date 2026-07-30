import XCTest
@testable import Nusto

final class SkillScannerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("skill-scanner-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var home: URL { root.appendingPathComponent("home", isDirectory: true) }
    private var project: URL { root.appendingPathComponent("project", isDirectory: true) }

    @discardableResult
    private func writeSkill(
        _ markdown: String,
        at relativePath: String
    ) throws -> URL {
        let file = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try markdown.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private func skillMarkdown(name: String, description: String? = nil) -> String {
        var lines = ["---", "name: \(name)"]
        if let description { lines.append("description: \(description)") }
        lines.append("---")
        lines.append("")
        lines.append("Body of \(name).")
        return lines.joined(separator: "\n")
    }

    private func descriptor(
        sessionId: String,
        kind: RemoteSessionKind,
        cwd: String? = nil
    ) -> RemoteSessionDescriptor {
        RemoteSessionDescriptor(
            sessionId: sessionId,
            title: "Session",
            kind: kind,
            status: .waiting,
            lastActiveAt: "2026-07-27T00:00:00.000Z",
            capabilities: [.text, .enter],
            workspaceName: nil,
            cwd: cwd,
            tabName: nil
        )
    }

    // MARK: - Frontmatter parsing

    func testParseFrontmatterReadsNameAndDescription() throws {
        let parsed = try XCTUnwrap(SkillScanner.parseFrontmatter("""
        ---
        name: commit
        description: Create a git commit
        ---

        Body text.
        """))
        XCTAssertEqual(parsed.name, "commit")
        XCTAssertEqual(parsed.description, "Create a git commit")
    }

    func testParseFrontmatterStripsQuotesAndIgnoresBodyAfterClosingMarker() throws {
        let parsed = try XCTUnwrap(SkillScanner.parseFrontmatter("""
        ---
        name: "quoted-name"
        description: 'single quoted'
        ---

        name: body-name-must-not-win
        """))
        XCTAssertEqual(parsed.name, "quoted-name")
        XCTAssertEqual(parsed.description, "single quoted")
    }

    func testParseFrontmatterKeepsColonsInsideDescriptionValue() throws {
        let parsed = try XCTUnwrap(SkillScanner.parseFrontmatter("""
        ---
        name: review
        description: Use when reviewing: diffs, tests, docs
        ---
        """))
        XCTAssertEqual(parsed.description, "Use when reviewing: diffs, tests, docs")
    }

    func testParseFrontmatterRejectsMissingNameAndMissingMarkers() {
        XCTAssertNil(SkillScanner.parseFrontmatter("---\ndescription: no name\n---\n"))
        XCTAssertNil(SkillScanner.parseFrontmatter("name: no markers\n"))
        XCTAssertNil(SkillScanner.parseFrontmatter(""))
    }

    // MARK: - Directory filtering by kind / cwd

    func testClaudeCodeSessionGetsProjectGlobalAndAgentsSkills() throws {
        try writeSkill(skillMarkdown(name: "proj-skill"), at: "project/.claude/skills/proj/SKILL.md")
        try writeSkill(skillMarkdown(name: "global-claude"), at: "home/.claude/skills/global/SKILL.md")
        try writeSkill(skillMarkdown(name: "global-agents"), at: "home/.agents/skills/agents/SKILL.md")
        try writeSkill(skillMarkdown(name: "kimi-only"), at: "home/.kimi-code/skills/kimi/SKILL.md")
        let scanner = SkillScanner(homeDirectory: home)

        let result = scanner.skillsBySession(for: [
            descriptor(sessionId: "pane_a", kind: .claudeCode, cwd: project.path)
        ])

        let entry = try XCTUnwrap(result.first)
        XCTAssertEqual(entry.sessionId, "pane_a")
        XCTAssertEqual(
            entry.skills.map(\.name),
            ["proj-skill", "global-claude", "global-agents"]
        )
        XCTAssertEqual(
            entry.skills.first?.source,
            project.appendingPathComponent(".claude/skills/proj/SKILL.md").path
        )
    }

    func testKimiAndShellSessionsSkipClaudeDirectories() throws {
        try writeSkill(skillMarkdown(name: "global-claude"), at: "home/.claude/skills/global/SKILL.md")
        try writeSkill(skillMarkdown(name: "kimi-skill"), at: "home/.kimi-code/skills/kimi/SKILL.md")
        try writeSkill(skillMarkdown(name: "agents-skill"), at: "home/.agents/skills/agents/SKILL.md")
        let scanner = SkillScanner(homeDirectory: home)

        let result = scanner.skillsBySession(for: [
            descriptor(sessionId: "pane_kimi", kind: .kimi),
            descriptor(sessionId: "pane_shell", kind: .shell, cwd: project.path)
        ])

        XCTAssertEqual(result.first?.skills.map(\.name), ["kimi-skill", "agents-skill"])
        XCTAssertEqual(result.last?.skills.map(\.name), ["agents-skill"])
    }

    func testProjectSkillWinsNameCollisionAndSessionsWithoutSkillsAreOmitted() throws {
        try writeSkill(skillMarkdown(name: "dup", description: "project version"),
                       at: "project/.claude/skills/dup/SKILL.md")
        try writeSkill(skillMarkdown(name: "dup", description: "global version"),
                       at: "home/.claude/skills/dup/SKILL.md")
        let scanner = SkillScanner(homeDirectory: home)

        let result = scanner.skillsBySession(for: [
            descriptor(sessionId: "pane_a", kind: .claudeCode, cwd: project.path),
            descriptor(sessionId: "pane_b", kind: .codex)
        ])

        XCTAssertEqual(result.count, 1, "codex session has no skills and must be omitted")
        XCTAssertEqual(result.first?.skills.count, 1)
        XCTAssertEqual(result.first?.skills.first?.description, "project version")
    }

    func testEntriesWithUnparseableFrontmatterAreSkipped() throws {
        try writeSkill("not a skill file at all", at: "home/.agents/skills/broken/SKILL.md")
        try writeSkill(skillMarkdown(name: "good"), at: "home/.agents/skills/good/SKILL.md")
        let scanner = SkillScanner(homeDirectory: home)

        let result = scanner.skillsBySession(for: [descriptor(sessionId: "pane_a", kind: .shell)])

        XCTAssertEqual(result.first?.skills.map(\.name), ["good"])
    }

    func testSkillsAreCappedAtFiftyPerSession() throws {
        for index in 0..<55 {
            try writeSkill(
                skillMarkdown(name: String(format: "skill-%02d", index)),
                at: "home/.agents/skills/s\(index)/SKILL.md"
            )
        }
        let scanner = SkillScanner(homeDirectory: home)

        let result = scanner.skillsBySession(for: [descriptor(sessionId: "pane_a", kind: .shell)])

        XCTAssertEqual(result.first?.skills.count, SkillScanner.maxSkillsPerSession)
    }

    func testOverlongFrontmatterFieldsAreClampedToWireCaps() throws {
        let longName = String(repeating: "n", count: 80)
        let longDescription = String(repeating: "d", count: 500)
        try writeSkill(
            skillMarkdown(name: longName, description: longDescription),
            at: "home/.agents/skills/verbose/SKILL.md"
        )
        let scanner = SkillScanner(homeDirectory: home)

        let result = scanner.skillsBySession(for: [descriptor(sessionId: "pane_a", kind: .shell)])
        let skill = try XCTUnwrap(result.first?.skills.first)

        XCTAssertEqual(skill.name.utf16.count, SkillScanner.maxSkillNameLength)
        XCTAssertEqual(skill.description?.utf16.count, SkillScanner.maxSkillDescriptionLength)
        XCTAssertTrue(skill.source.utf16.count <= SkillScanner.maxSkillSourceLength)
    }

    // MARK: - Throttle + mtime cache

    func testRescanIsThrottledByInterval() throws {
        try writeSkill(skillMarkdown(name: "one"), at: "home/.agents/skills/one/SKILL.md")
        var now = Date(timeIntervalSince1970: 1_000)
        let scanner = SkillScanner(homeDirectory: home, rescanInterval: 30, now: { now })
        let sessions = [descriptor(sessionId: "pane_a", kind: .shell)]

        XCTAssertEqual(scanner.skillsBySession(for: sessions).first?.skills.map(\.name), ["one"])

        try writeSkill(skillMarkdown(name: "two"), at: "home/.agents/skills/two/SKILL.md")
        now = now.addingTimeInterval(10)
        XCTAssertEqual(
            scanner.skillsBySession(for: sessions).first?.skills.map(\.name),
            ["one"],
            "within the rescan interval the cached result must be returned"
        )

        now = now.addingTimeInterval(21)
        XCTAssertEqual(
            scanner.skillsBySession(for: sessions).first?.skills.map(\.name),
            ["one", "two"],
            "after the rescan interval the new skill must appear"
        )
    }

    func testUnchangedMtimesReuseParsedContent() throws {
        // Pin mtimes to whole-second values we control so filesystem
        // timestamp precision can't leak into the signature comparison.
        let pinnedMtime = Date(timeIntervalSince1970: 1_700_000_000)
        let file = try writeSkill(skillMarkdown(name: "cached", description: "v1"),
                                  at: "home/.agents/skills/cached/SKILL.md")
        try FileManager.default.setAttributes([.modificationDate: pinnedMtime], ofItemAtPath: file.path)
        var now = Date(timeIntervalSince1970: 1_000)
        let scanner = SkillScanner(homeDirectory: home, rescanInterval: 30, now: { now })
        let sessions = [descriptor(sessionId: "pane_a", kind: .shell)]

        XCTAssertEqual(scanner.skillsBySession(for: sessions).first?.skills.first?.description, "v1")

        // Rewrite content but restore the pinned mtime: the directory
        // signature is unchanged, so the cached parse must be served.
        try skillMarkdown(name: "cached", description: "v2")
            .write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: pinnedMtime], ofItemAtPath: file.path)
        now = now.addingTimeInterval(31)
        XCTAssertEqual(scanner.skillsBySession(for: sessions).first?.skills.first?.description, "v1")

        // Touch the file: signature changes and the new content is read.
        try FileManager.default.setAttributes(
            [.modificationDate: pinnedMtime.addingTimeInterval(5)],
            ofItemAtPath: file.path
        )
        now = now.addingTimeInterval(31)
        XCTAssertEqual(scanner.skillsBySession(for: sessions).first?.skills.first?.description, "v2")
    }
}
