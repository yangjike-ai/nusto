// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class GitInfoSnapshotParseTests: XCTestCase {
    func testParse_cleanSyncedBranchWithUpstream() {
        let s = GitInfo.Snapshot.parse(
            branch: "master",
            porcelain: "",
            aheadBehindRaw: "0\t0"
        )
        XCTAssertEqual(s.branch, "master")
        XCTAssertFalse(s.isDirty)
        XCTAssertEqual(s.ahead, 0)
        XCTAssertEqual(s.behind, 0)
        XCTAssertTrue(s.hasUpstream)
        XCTAssertTrue(s.isRepo)
        XCTAssertEqual(s.state, .clean)
    }

    func testParse_dirtyBranchWithUpstream() {
        let s = GitInfo.Snapshot.parse(
            branch: "feat/ui",
            porcelain: " M Sources/Pane/PaneFooterBar.swift\n",
            aheadBehindRaw: "0\t0"
        )
        XCTAssertTrue(s.isDirty)
        XCTAssertEqual(s.state, .dirty)
    }

    func testParse_aheadOnlyIsClean() {
        let s = GitInfo.Snapshot.parse(
            branch: "master",
            porcelain: "",
            aheadBehindRaw: "0\t2"
        )
        XCTAssertEqual(s.ahead, 2)
        XCTAssertEqual(s.behind, 0)
        XCTAssertTrue(s.hasUpstream)
        XCTAssertEqual(s.state, .clean)
    }

    func testParse_behindOnlyIsClean() {
        let s = GitInfo.Snapshot.parse(
            branch: "master",
            porcelain: "",
            aheadBehindRaw: "3\t0"
        )
        XCTAssertEqual(s.ahead, 0)
        XCTAssertEqual(s.behind, 3)
        XCTAssertEqual(s.state, .clean)
    }

    func testParse_divergedBranchClean() {
        let s = GitInfo.Snapshot.parse(
            branch: "master",
            porcelain: "",
            aheadBehindRaw: "1\t2"
        )
        XCTAssertEqual(s.ahead, 2)
        XCTAssertEqual(s.behind, 1)
        XCTAssertEqual(s.state, .diverged)
    }

    func testParse_dirtyTrumpsDiverged() {
        let s = GitInfo.Snapshot.parse(
            branch: "master",
            porcelain: " M Sources/x.swift",
            aheadBehindRaw: "1\t2"
        )
        XCTAssertTrue(s.isDirty)
        XCTAssertEqual(s.state, .dirty)
    }

    func testParse_noUpstream_aheadBehindZero() {
        let s = GitInfo.Snapshot.parse(
            branch: "feat/local-only",
            porcelain: "",
            aheadBehindRaw: nil           // rev-list failed (no @{u})
        )
        XCTAssertFalse(s.hasUpstream)
        XCTAssertEqual(s.ahead, 0)
        XCTAssertEqual(s.behind, 0)
        XCTAssertEqual(s.state, .clean)
    }

    func testParse_detachedHeadOrEmptyBranch() {
        let s = GitInfo.Snapshot.parse(
            branch: "HEAD",
            porcelain: "",
            aheadBehindRaw: nil
        )
        // "HEAD" is the literal output of rev-parse --abbrev-ref on a
        // detached state. Treat it as in-repo but with no real branch.
        XCTAssertEqual(s.branch, "HEAD")
        XCTAssertTrue(s.isRepo)
    }

    func testParse_nilBranch_notARepo() {
        let s = GitInfo.Snapshot.parse(
            branch: nil,
            porcelain: nil,
            aheadBehindRaw: nil
        )
        XCTAssertFalse(s.isRepo)
        XCTAssertNil(s.branch)
    }
}

final class GitInfoResolveGitDirTests: XCTestCase {
    func testResolveGitDir_directRepo() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let dotGit = tmp.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: dotGit, withIntermediateDirectories: true)

        let resolved = GitInfo.resolveGitDir(forCwd: tmp.path)
        XCTAssertEqual(resolved?.standardizedFileURL.path, dotGit.standardizedFileURL.path)
    }

    func testResolveGitDir_worktreePointer() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let realGitDir = tmp.appendingPathComponent("real-gitdir")
        try FileManager.default.createDirectory(at: realGitDir, withIntermediateDirectories: true)

        let dotGitFile = tmp.appendingPathComponent(".git")
        try "gitdir: \(realGitDir.path)\n".write(to: dotGitFile, atomically: true, encoding: .utf8)

        let resolved = GitInfo.resolveGitDir(forCwd: tmp.path)
        XCTAssertEqual(resolved?.standardizedFileURL.path, realGitDir.standardizedFileURL.path)
    }

    func testResolveGitDir_notARepo() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertNil(GitInfo.resolveGitDir(forCwd: tmp.path))
    }

    private func makeTempDir() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("nusto-gittest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
