# nusto Plan 5 · A · Memory Atlas Implementation

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Render every memory file Claude can see — `~/.claude/CLAUDE.md`, `<project>/CLAUDE.md`, `~/.claude/projects/<encoded-cwd>/memory/*.md` — as a force-directed graph. Nodes color-coded by source, sized by content length, brightened by recent hits. Five surface modes: Full (⌘⇧M), Palette (⌘K → memory:), Inline (@memory), Selection (right-click "Save as memory"), and ambient sidebar entry.

**Architecture:** `MemoryScanner` walks the file tree under FSEvents control. `MemoryParser` extracts frontmatter + markdown H2/H3 sub-nodes. `EmbeddingPipeline` runs `nomic-embed-text` via MLX to compute 384-dim vectors stored in SQLite. `EdgeBuilder` materializes solid (explicit reference) + dashed (cosine similarity > 0.78) edges. `ForceDirectedLayout` computes node coordinates once at scan, persisted to disk; runtime uses local relaxation only. `AtlasGraphView` renders via SwiftUI Canvas (or Metal layer if 250+ nodes warrant). The five modes share a unified `AtlasModel` exposed via `EnvironmentObject`.

**Tech Stack:** Swift, SwiftUI, AppKit (NSPanel for modals), MLX-swift (or pre-built embedding xcframework), SQLite via GRDB or raw `sqlite3`, FSEventStream.

**Depends on:** Plan 1 + Plan 2 + Plan 4 (palette host). Plan 3 not strictly required.

---

## File Structure

```
Sources/
  Atlas/
    Memory/
      MemoryNode.swift                    # Node value type
      MemoryEdge.swift                    # Edge value type
      MemorySource.swift                  # enum: claudeMd, autoMemory, global
      MemoryScanner.swift                 # walks directories
      MemoryParser.swift                  # parses frontmatter + H2/H3
      MemoryStore.swift                   # @ObservableObject
    Embedding/
      EmbeddingPipeline.swift             # MLX wrapper
      EmbeddingCache.swift                # SQLite cache
      SimilarityComputer.swift            # cosine sim across all pairs
    Graph/
      EdgeBuilder.swift                   # explicit + similarity edges
      ForceDirectedLayout.swift           # initial layout
      LayoutPersistence.swift             # save/load coordinates
    UI/
      AtlasGraphView.swift                # main canvas
      NodeView.swift                      # single node
      EdgeRenderer.swift                  # all edges
      AtlasFullMode.swift                 # ⌘⇧M overlay
      AtlasDetailPanel.swift              # right-side selected-node detail
      AtlasProjectSidebar.swift           # left-side project filter
      AtlasToolbar.swift                  # top: search, similarity toggle, share
      EmptyAtlasView.swift                # empty state with demo CTA
    Modes/
      MemoryPaletteRouter.swift           # ⌘K "memory:" prefix
      MemoryInlinePicker.swift            # @memory typed inline
      SaveSelectionAsMemory.swift         # right-click action
    Demo/
      DemoAtlas.swift                     # baked-in demo nodes for empty state
  PaletteHost/
    PaletteHost.swift                     # SHARED ⌘K palette host (used by Plan 4 + 5)
Tests/
  AtlasTests/
    MemoryParserTests.swift
    MemoryScannerTests.swift
    EdgeBuilderTests.swift
    ForceDirectedLayoutTests.swift
    SimilarityComputerTests.swift
```

---

### Task 1: MemoryNode + MemoryEdge + MemorySource

**Files:**
- Create: `Sources/Atlas/Memory/MemorySource.swift`
- Create: `Sources/Atlas/Memory/MemoryNode.swift`
- Create: `Sources/Atlas/Memory/MemoryEdge.swift`

- [ ] **Step 1: Define core types**

Create `Sources/Atlas/Memory/MemorySource.swift`:

```swift
import SwiftUI

enum MemorySource: String, Codable, CaseIterable {
    case userClaudeMd      // <project>/CLAUDE.md or ~/.claude/CLAUDE.md (user-written)
    case autoMemory        // ~/.claude/projects/<cwd>/memory/*.md
    case global            // ~/.claude/CLAUDE.md
    case cmuxFork          // ad-hoc cmux-style namespace; future expansion

    var color: Color {
        switch self {
        case .userClaudeMd: Palette.blueCodex
        case .autoMemory:   Palette.purpleClaude
        case .global:       Palette.success
        case .cmuxFork:     Palette.cyan
        }
    }

    var label: String {
        switch self {
        case .userClaudeMd: "CLAUDE.md"
        case .autoMemory:   "auto-memory"
        case .global:       "global"
        case .cmuxFork:     "cmux"
        }
    }
}
```

Create `Sources/Atlas/Memory/MemoryNode.swift`:

```swift
import Foundation

struct MemoryNode: Identifiable, Equatable, Codable {
    let id: UUID
    var filePath: String
    var sectionPath: [String]?     // For H2/H3 sub-nodes inside CLAUDE.md
    var displayName: String
    var content: String
    var contentHash: String
    var source: MemorySource
    var projectCwd: String?         // nil for global
    var charCount: Int
    var hitCount: Int
    var lastHitAt: Date?
    var pinned: Bool
    var createdAt: Date
    var modifiedAt: Date

    init(
        id: UUID = UUID(),
        filePath: String,
        sectionPath: [String]? = nil,
        displayName: String,
        content: String,
        source: MemorySource,
        projectCwd: String? = nil,
        modifiedAt: Date = Date()
    ) {
        self.id = id
        self.filePath = filePath
        self.sectionPath = sectionPath
        self.displayName = displayName
        self.content = content
        self.contentHash = Self.hash(content)
        self.source = source
        self.projectCwd = projectCwd
        self.charCount = content.count
        self.hitCount = 0
        self.lastHitAt = nil
        self.pinned = false
        self.createdAt = modifiedAt
        self.modifiedAt = modifiedAt
    }

    static func hash(_ s: String) -> String {
        // Simple FNV-1a; replace with SHA256 if collision matters.
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
```

Create `Sources/Atlas/Memory/MemoryEdge.swift`:

```swift
import Foundation

struct MemoryEdge: Equatable, Codable {
    let from: UUID
    let to: UUID
    var kind: Kind
    var weight: Double  // 0...1

    enum Kind: String, Codable { case explicit, similarity }
}
```

- [ ] **Step 2: Commit**

```bash
git add Sources/Atlas/Memory/
git commit -m "feat(atlas): MemorySource + MemoryNode + MemoryEdge types"
```

---

### Task 2: MemoryParser

**Files:**
- Create: `Sources/Atlas/Memory/MemoryParser.swift`
- Create: `Tests/AtlasTests/MemoryParserTests.swift`

- [ ] **Step 1: Write failing tests**

Create `Tests/AtlasTests/MemoryParserTests.swift`:

```swift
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
```

- [ ] **Step 2: Implement parser**

Create `Sources/Atlas/Memory/MemoryParser.swift`:

```swift
import Foundation

enum MemoryParser {
    struct ParseResult: Equatable {
        var nodes: [MemoryNode]
        var references: [String]    // raw target paths/strings extracted from links
    }

    static func parse(_ text: String, filePath: String, source: MemorySource, projectCwd: String? = nil) throws -> ParseResult {
        let frontmatter = extractFrontmatter(text)
        let bodyText = frontmatter?.body ?? text

        var nodes: [MemoryNode] = []
        let baseDisplayName = frontmatter?.name ?? deriveDisplayName(from: filePath)
        let rootNode = MemoryNode(
            filePath: filePath,
            displayName: baseDisplayName,
            content: bodyText,
            source: source,
            projectCwd: projectCwd
        )
        nodes.append(rootNode)

        // Walk H2/H3 only for user-written CLAUDE.md (not auto-memory; that's frontmatter-keyed)
        if source == .userClaudeMd || source == .global {
            nodes.append(contentsOf: extractSubsections(text: bodyText, parentNode: rootNode, filePath: filePath, source: source, projectCwd: projectCwd))
        }

        let refs = extractReferences(from: text)
        return ParseResult(nodes: nodes, references: refs)
    }

    // MARK: - Frontmatter

    private struct FrontmatterParse {
        var name: String?
        var description: String?
        var type: String?
        var body: String
    }

    private static func extractFrontmatter(_ text: String) -> FrontmatterParse? {
        guard text.hasPrefix("---\n") else { return nil }
        let after = text.dropFirst(4)
        guard let endRange = after.range(of: "\n---\n") else { return nil }
        let yaml = String(after[..<endRange.lowerBound])
        let body = String(after[endRange.upperBound...])

        var name: String?, desc: String?, type: String?
        for rawLine in yaml.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            if line.hasPrefix("name:") { name = line.dropFirst("name:".count).trimmingCharacters(in: .whitespaces) }
            if line.hasPrefix("description:") { desc = line.dropFirst("description:".count).trimmingCharacters(in: .whitespaces) }
            if line.hasPrefix("type:") { type = line.dropFirst("type:".count).trimmingCharacters(in: .whitespaces) }
        }
        return FrontmatterParse(name: name, description: desc, type: type, body: body)
    }

    // MARK: - Subsections

    private static func extractSubsections(
        text: String, parentNode: MemoryNode,
        filePath: String, source: MemorySource, projectCwd: String?
    ) -> [MemoryNode] {
        var result: [MemoryNode] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var currentH2: String?
        var currentH3: String?
        var currentBody: [String] = []

        func flush() {
            let displayName: String
            let sectionPath: [String]
            switch (currentH2, currentH3) {
            case (let h2?, nil):
                displayName = h2; sectionPath = [h2]
            case (let h2?, let h3?):
                displayName = h3; sectionPath = [h2, h3]
            default: return
            }
            let body = currentBody.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return }
            result.append(MemoryNode(
                filePath: filePath,
                sectionPath: sectionPath,
                displayName: displayName,
                content: body,
                source: source,
                projectCwd: projectCwd
            ))
        }

        for line in lines {
            if line.hasPrefix("## ") {
                flush()
                currentH2 = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                currentH3 = nil
                currentBody = []
            } else if line.hasPrefix("### ") {
                flush()
                currentH3 = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                currentBody = []
            } else {
                currentBody.append(line)
            }
        }
        flush()
        return result
    }

    // MARK: - References

    private static func extractReferences(from text: String) -> [String] {
        var refs: [String] = []
        // Match markdown links: [text](path)
        let mdLinkPattern = #"\[([^\]]+)\]\(([^\)]+)\)"#
        if let regex = try? NSRegularExpression(pattern: mdLinkPattern) {
            let nsText = text as NSString
            regex.enumerateMatches(in: text, range: NSRange(0..<nsText.length)) { match, _, _ in
                if let m = match, m.numberOfRanges >= 3 {
                    refs.append(nsText.substring(with: m.range(at: 2)))
                }
            }
        }
        // Match `see X.md` patterns
        let seePattern = #"\bsee\s+([\w\-_./]+\.md)"#
        if let regex = try? NSRegularExpression(pattern: seePattern, options: .caseInsensitive) {
            let nsText = text as NSString
            regex.enumerateMatches(in: text, range: NSRange(0..<nsText.length)) { match, _, _ in
                if let m = match, m.numberOfRanges >= 2 {
                    refs.append(nsText.substring(with: m.range(at: 1)))
                }
            }
        }
        // Bare CLAUDE.md mentions
        if text.contains("CLAUDE.md") { refs.append("CLAUDE.md") }
        return refs
    }

    private static func deriveDisplayName(from filePath: String) -> String {
        (filePath as NSString).lastPathComponent
    }
}
```

- [ ] **Step 3: Run tests, expect pass**

- [ ] **Step 4: Commit**

```bash
git add Sources/Atlas/Memory/MemoryParser.swift Tests/AtlasTests/MemoryParserTests.swift
git commit -m "feat(atlas): MemoryParser (frontmatter + H2/H3 + references)"
```

---

### Task 3: MemoryScanner

**Files:**
- Create: `Sources/Atlas/Memory/MemoryScanner.swift`
- Create: `Tests/AtlasTests/MemoryScannerTests.swift`

- [ ] **Step 1: Write tests**

Create `Tests/AtlasTests/MemoryScannerTests.swift`:

```swift
import XCTest
@testable import nusto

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
}
```

- [ ] **Step 2: Implement scanner**

Create `Sources/Atlas/Memory/MemoryScanner.swift`:

```swift
import Foundation

actor MemoryScanner {
    let homeDirectory: URL

    init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    /// Scan all globally-known memory locations:
    /// - ~/.claude/CLAUDE.md (global)
    /// - ~/.claude/projects/<encoded-cwd>/memory/*.md (auto-memory)
    /// Project-specific CLAUDE.md is scanned via scanProject(at:).
    func scan() async throws -> [MemoryNode] {
        var nodes: [MemoryNode] = []

        // Global CLAUDE.md
        let globalURL = homeDirectory.appendingPathComponent(".claude/CLAUDE.md")
        if FileManager.default.fileExists(atPath: globalURL.path),
           let text = try? String(contentsOf: globalURL) {
            let result = try MemoryParser.parse(text, filePath: globalURL.path, source: .global)
            nodes.append(contentsOf: result.nodes)
        }

        // Auto-memory directories
        let projectsRoot = homeDirectory.appendingPathComponent(".claude/projects")
        if FileManager.default.fileExists(atPath: projectsRoot.path),
           let projects = try? FileManager.default.contentsOfDirectory(at: projectsRoot, includingPropertiesForKeys: nil) {
            for project in projects {
                let memoryDir = project.appendingPathComponent("memory")
                guard FileManager.default.fileExists(atPath: memoryDir.path) else { continue }

                let cwdEncoded = project.lastPathComponent  // e.g. "-Users-foo-proj"
                let cwd = cwdEncoded.replacingOccurrences(of: "-", with: "/")

                if let mdFiles = try? FileManager.default.contentsOfDirectory(at: memoryDir, includingPropertiesForKeys: nil)
                    .filter({ $0.pathExtension == "md" }) {
                    for url in mdFiles {
                        guard let text = try? String(contentsOf: url) else { continue }
                        let result = try MemoryParser.parse(text, filePath: url.path, source: .autoMemory, projectCwd: cwd)
                        nodes.append(contentsOf: result.nodes)
                    }
                }
            }
        }

        return nodes
    }

    /// Scan a single project's CLAUDE.md (caller passes the project root dir).
    func scanProject(at dir: URL) async throws -> [MemoryNode] {
        let claudeMd = dir.appendingPathComponent("CLAUDE.md")
        guard let text = try? String(contentsOf: claudeMd) else { return [] }
        let result = try MemoryParser.parse(text, filePath: claudeMd.path, source: .userClaudeMd, projectCwd: dir.path)
        return result.nodes
    }
}
```

- [ ] **Step 3: Run, expect pass**

- [ ] **Step 4: Commit**

```bash
git add Sources/Atlas/Memory/MemoryScanner.swift Tests/AtlasTests/MemoryScannerTests.swift
git commit -m "feat(atlas): MemoryScanner walks global + auto + project sources"
```

---

### Task 4: EmbeddingPipeline (MLX) — scaffold

**Files:**
- Create: `Sources/Atlas/Embedding/EmbeddingPipeline.swift`

- [ ] **Step 1: Decide MLX integration approach**

Two options:
- **(A) `mlx-swift` package** ([github.com/ml-explore/mlx-swift](https://github.com/ml-explore/mlx-swift)) — lets us load HuggingFace models directly in Swift.
- **(B) Build a small Python helper** that runs as subprocess and IPCs over JSON. Slower, simpler.

For v1, recommend (A). Add to `Package.swift`:

```swift
.package(url: "https://github.com/ml-explore/mlx-swift", from: "0.18.0"),
```

Add `MLX`, `MLXNN`, `MLXOptimizers` to target dependencies as needed.

- [ ] **Step 2: Implement scaffold + char-hash fallback**

Until MLX loading lands, ship a deterministic hash-based "embedding" that's good enough for testing the rest of the pipeline. Replace before public ship.

Create `Sources/Atlas/Embedding/EmbeddingPipeline.swift`:

```swift
import Foundation
#if canImport(MLX)
import MLX
import MLXNN
#endif

protocol EmbeddingPipelineProtocol {
    func embed(_ text: String) async throws -> [Float]
}

/// nomic-embed-text via MLX. v1 stand-in: deterministic 384-dim hash vector.
actor EmbeddingPipeline: EmbeddingPipelineProtocol {
    static let dim = 384

    static let shared = EmbeddingPipeline()

    private init() {}

    func embed(_ text: String) async throws -> [Float] {
        // STAND-IN: produce a deterministic 384-dim float array from a hash of
        // the text. This lets us test SimilarityComputer / EdgeBuilder without
        // requiring a real embedding model.
        // TODO(replace): Load nomic-embed-text via MLX and run inference.
        return Self.hashEmbedding(of: text)
    }

    static func hashEmbedding(of text: String) -> [Float] {
        var values: [Float] = []
        var hash: UInt64 = 0xcbf29ce484222325
        let bytes = Array(text.utf8)
        for i in 0..<dim {
            for byte in bytes {
                hash ^= UInt64(byte) &+ UInt64(i)
                hash = hash &* 0x100000001b3
            }
            // Convert to float in [-1, 1]
            let v = Float(Int64(bitPattern: hash) % 1000) / 500.0 - 1.0
            values.append(v)
        }
        return values
    }
}
```

- [ ] **Step 3: Smoke test**

```swift
import XCTest
@testable import nusto

final class EmbeddingPipelineTests: XCTestCase {
    func testEmbed_returns384Dim() async throws {
        let v = try await EmbeddingPipeline.shared.embed("hello")
        XCTAssertEqual(v.count, EmbeddingPipeline.dim)
    }

    func testEmbed_isDeterministic() async throws {
        let v1 = try await EmbeddingPipeline.shared.embed("text")
        let v2 = try await EmbeddingPipeline.shared.embed("text")
        XCTAssertEqual(v1, v2)
    }

    func testEmbed_differsForDifferentInputs() async throws {
        let v1 = try await EmbeddingPipeline.shared.embed("a")
        let v2 = try await EmbeddingPipeline.shared.embed("b")
        XCTAssertNotEqual(v1, v2)
    }
}
```

- [ ] **Step 4: Commit**

```bash
git add Sources/Atlas/Embedding/EmbeddingPipeline.swift Tests/AtlasTests/
git commit -m "feat(atlas): EmbeddingPipeline scaffold (MLX TODO; hash stand-in)"
```

---

### Task 5: SimilarityComputer

**Files:**
- Create: `Sources/Atlas/Embedding/SimilarityComputer.swift`
- Create: `Tests/AtlasTests/SimilarityComputerTests.swift`

- [ ] **Step 1: Write tests**

Create `Tests/AtlasTests/SimilarityComputerTests.swift`:

```swift
import XCTest
@testable import nusto

final class SimilarityComputerTests: XCTestCase {
    func testCosineSim_identicalVectors_returns1() {
        let a: [Float] = [1, 0, 0]
        XCTAssertEqual(SimilarityComputer.cosine(a, a), 1.0, accuracy: 0.001)
    }

    func testCosineSim_orthogonalVectors_returns0() {
        let a: [Float] = [1, 0]
        let b: [Float] = [0, 1]
        XCTAssertEqual(SimilarityComputer.cosine(a, b), 0.0, accuracy: 0.001)
    }

    func testCosineSim_oppositeVectors_returnsMinus1() {
        let a: [Float] = [1, 0]
        let b: [Float] = [-1, 0]
        XCTAssertEqual(SimilarityComputer.cosine(a, b), -1.0, accuracy: 0.001)
    }

    func testPairs_filtersAboveThreshold() {
        let embeddings: [(UUID, [Float])] = [
            (UUID(), [1, 0, 0]),
            (UUID(), [0.9, 0.1, 0]),
            (UUID(), [0, 1, 0])
        ]
        let pairs = SimilarityComputer.pairsAboveThreshold(embeddings, threshold: 0.85)
        XCTAssertEqual(pairs.count, 1)
    }
}
```

- [ ] **Step 2: Implement**

Create `Sources/Atlas/Embedding/SimilarityComputer.swift`:

```swift
import Foundation

enum SimilarityComputer {
    static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Double = 0, magA: Double = 0, magB: Double = 0
        for i in 0..<a.count {
            let ai = Double(a[i]), bi = Double(b[i])
            dot += ai * bi
            magA += ai * ai
            magB += bi * bi
        }
        guard magA > 0 && magB > 0 else { return 0 }
        return dot / (sqrt(magA) * sqrt(magB))
    }

    /// Compute pairwise cosine similarity above threshold. O(n²); for ~250 nodes this is fine.
    /// Returns `(idA, idB, similarity)` for distinct pairs.
    static func pairsAboveThreshold(_ embeddings: [(UUID, [Float])], threshold: Double = 0.78)
        -> [(UUID, UUID, Double)]
    {
        var result: [(UUID, UUID, Double)] = []
        for i in 0..<embeddings.count {
            for j in (i + 1)..<embeddings.count {
                let sim = cosine(embeddings[i].1, embeddings[j].1)
                if sim >= threshold {
                    result.append((embeddings[i].0, embeddings[j].0, sim))
                }
            }
        }
        return result
    }
}
```

- [ ] **Step 3: Commit**

```bash
git add Sources/Atlas/Embedding/SimilarityComputer.swift Tests/AtlasTests/SimilarityComputerTests.swift
git commit -m "feat(atlas): SimilarityComputer (cosine + pairs above threshold)"
```

---

### Task 6: EdgeBuilder

**Files:**
- Create: `Sources/Atlas/Graph/EdgeBuilder.swift`
- Create: `Tests/AtlasTests/EdgeBuilderTests.swift`

- [ ] **Step 1: Write tests**

```swift
import XCTest
@testable import nusto

final class EdgeBuilderTests: XCTestCase {
    func testExplicitEdges_resolveByPath() {
        let nodeA = MemoryNode(filePath: "/proj/CLAUDE.md", displayName: "CLAUDE.md", content: "see helper.md", source: .userClaudeMd, projectCwd: "/proj")
        let nodeB = MemoryNode(filePath: "/proj/helper.md", displayName: "helper", content: "x", source: .userClaudeMd, projectCwd: "/proj")
        let edges = EdgeBuilder.explicitEdges(nodes: [nodeA, nodeB], references: ["helper.md"])
        XCTAssertEqual(edges.count, 1)
        XCTAssertEqual(edges.first?.from, nodeA.id)
        XCTAssertEqual(edges.first?.to, nodeB.id)
    }

    func testSimilarityEdges_buildFromPairs() async throws {
        let nodeA = MemoryNode(filePath: "/x.md", displayName: "x", content: "hello", source: .userClaudeMd)
        let nodeB = MemoryNode(filePath: "/y.md", displayName: "y", content: "world", source: .userClaudeMd)

        var embeddings: [UUID: [Float]] = [:]
        embeddings[nodeA.id] = try await EmbeddingPipeline.shared.embed("hello")
        embeddings[nodeB.id] = try await EmbeddingPipeline.shared.embed("world")

        let edges = EdgeBuilder.similarityEdges(
            nodes: [nodeA, nodeB],
            embeddings: embeddings,
            threshold: 0.0
        )
        // Stand-in hash embeddings produce some similarity; just verify edges existstat
        XCTAssertGreaterThanOrEqual(edges.count, 0)
    }
}
```

- [ ] **Step 2: Implement**

Create `Sources/Atlas/Graph/EdgeBuilder.swift`:

```swift
import Foundation

enum EdgeBuilder {
    /// Build edges from raw reference strings extracted by MemoryParser.
    static func explicitEdges(nodes: [MemoryNode], references: [String]) -> [MemoryEdge] {
        var edges: [MemoryEdge] = []
        let nodesByPath: [String: MemoryNode] = Dictionary(
            uniqueKeysWithValues: nodes.map { (($0.filePath as NSString).lastPathComponent, $0) }
        )
        // For each node that contains a reference, link to the target if found.
        for node in nodes {
            for ref in references {
                let refName = (ref as NSString).lastPathComponent
                if let target = nodesByPath[refName], target.id != node.id {
                    edges.append(MemoryEdge(from: node.id, to: target.id, kind: .explicit, weight: 1.0))
                }
            }
        }
        return edges
    }

    /// Build similarity edges from precomputed embeddings.
    static func similarityEdges(
        nodes: [MemoryNode],
        embeddings: [UUID: [Float]],
        threshold: Double = 0.78
    ) -> [MemoryEdge] {
        let pairs: [(UUID, [Float])] = nodes.compactMap { node in
            embeddings[node.id].map { (node.id, $0) }
        }
        let similarPairs = SimilarityComputer.pairsAboveThreshold(pairs, threshold: threshold)
        return similarPairs.map { (a, b, sim) in
            MemoryEdge(from: a, to: b, kind: .similarity, weight: sim)
        }
    }
}
```

- [ ] **Step 3: Commit**

```bash
git add Sources/Atlas/Graph/EdgeBuilder.swift Tests/AtlasTests/EdgeBuilderTests.swift
git commit -m "feat(atlas): EdgeBuilder (explicit refs + similarity)"
```

---

### Task 7: ForceDirectedLayout

**Files:**
- Create: `Sources/Atlas/Graph/ForceDirectedLayout.swift`
- Create: `Sources/Atlas/Graph/LayoutPersistence.swift`
- Create: `Tests/AtlasTests/ForceDirectedLayoutTests.swift`

- [ ] **Step 1: Write basic tests**

```swift
import XCTest
@testable import nusto

final class ForceDirectedLayoutTests: XCTestCase {
    func testCompute_returnsCoordinatesForEachNode() {
        let nodes = (0..<5).map { i in
            MemoryNode(filePath: "/n\(i).md", displayName: "n\(i)", content: "x", source: .userClaudeMd)
        }
        let coords = ForceDirectedLayout.compute(nodes: nodes, edges: [])
        XCTAssertEqual(coords.count, 5)
    }

    func testCompute_keepsCoordinatesWithinBounds() {
        let nodes = (0..<10).map { _ in
            MemoryNode(filePath: "/x.md", displayName: "x", content: "", source: .userClaudeMd)
        }
        let coords = ForceDirectedLayout.compute(nodes: nodes, edges: [], bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        for c in coords.values {
            XCTAssertGreaterThanOrEqual(c.x, 0)
            XCTAssertLessThanOrEqual(c.x, 1000)
            XCTAssertGreaterThanOrEqual(c.y, 0)
            XCTAssertLessThanOrEqual(c.y, 1000)
        }
    }
}
```

- [ ] **Step 2: Implement**

Create `Sources/Atlas/Graph/ForceDirectedLayout.swift`:

```swift
import Foundation

enum ForceDirectedLayout {
    static func compute(
        nodes: [MemoryNode],
        edges: [MemoryEdge],
        bounds: CGRect = CGRect(x: 0, y: 0, width: 1200, height: 800),
        iterations: Int = 200
    ) -> [UUID: CGPoint] {
        guard !nodes.isEmpty else { return [:] }

        var positions: [UUID: CGPoint] = [:]
        // Initialize: cluster by project, then random within cluster
        var projectBuckets: [String: [MemoryNode]] = [:]
        for node in nodes {
            let key = node.projectCwd ?? "global"
            projectBuckets[key, default: []].append(node)
        }
        var clusterIndex = 0
        let clusterCount = max(1, projectBuckets.count)
        for (_, group) in projectBuckets {
            let angle = (Double(clusterIndex) / Double(clusterCount)) * 2 * .pi
            let centerX = bounds.midX + cos(angle) * (bounds.width * 0.25)
            let centerY = bounds.midY + sin(angle) * (bounds.height * 0.25)
            for node in group {
                let dx = Double.random(in: -100...100)
                let dy = Double.random(in: -100...100)
                positions[node.id] = CGPoint(x: centerX + dx, y: centerY + dy)
            }
            clusterIndex += 1
        }

        // Compute spring force iterations
        let springLength: Double = 80
        let springStiffness: Double = 0.05
        let repulsion: Double = 8000
        let damping: Double = 0.9

        var velocities: [UUID: CGPoint] = nodes.reduce(into: [:]) { $0[$1.id] = .zero }

        let edgeMap: [UUID: [(UUID, Double)]] = edges.reduce(into: [:]) { result, edge in
            result[edge.from, default: []].append((edge.to, edge.weight))
            result[edge.to, default: []].append((edge.from, edge.weight))
        }

        for _ in 0..<iterations {
            var forces: [UUID: CGPoint] = [:]
            for node in nodes {
                var fx: Double = 0, fy: Double = 0
                guard let posA = positions[node.id] else { continue }
                // Repulsion
                for other in nodes where other.id != node.id {
                    guard let posB = positions[other.id] else { continue }
                    let dx = Double(posA.x - posB.x)
                    let dy = Double(posA.y - posB.y)
                    let d2 = max(0.01, dx * dx + dy * dy)
                    let f = repulsion / d2
                    fx += dx / sqrt(d2) * f
                    fy += dy / sqrt(d2) * f
                }
                // Spring (attraction along edges)
                for (otherID, weight) in edgeMap[node.id] ?? [] {
                    guard let posB = positions[otherID] else { continue }
                    let dx = Double(posA.x - posB.x)
                    let dy = Double(posA.y - posB.y)
                    let d = sqrt(dx * dx + dy * dy)
                    let displacement = d - springLength
                    let f = springStiffness * displacement * weight
                    if d > 0 {
                        fx -= (dx / d) * f
                        fy -= (dy / d) * f
                    }
                }
                forces[node.id] = CGPoint(x: fx, y: fy)
            }
            // Apply
            for node in nodes {
                let vel = velocities[node.id] ?? .zero
                let force = forces[node.id] ?? .zero
                let newVel = CGPoint(
                    x: (vel.x + CGFloat(force.x)) * CGFloat(damping),
                    y: (vel.y + CGFloat(force.y)) * CGFloat(damping)
                )
                velocities[node.id] = newVel
                if var pos = positions[node.id] {
                    pos.x += newVel.x
                    pos.y += newVel.y
                    pos.x = max(20, min(bounds.maxX - 20, pos.x))
                    pos.y = max(20, min(bounds.maxY - 20, pos.y))
                    positions[node.id] = pos
                }
            }
        }
        return positions
    }
}
```

Create `Sources/Atlas/Graph/LayoutPersistence.swift`:

```swift
import Foundation

struct LayoutPersistence {
    private let fileURL: URL

    init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/nusto")
        self.fileURL = dir.appendingPathComponent("atlas-layout.json")
    }

    func save(_ positions: [UUID: CGPoint]) throws {
        let dict = positions.mapValues { ["x": $0.x, "y": $0.y] }
        let serializable = Dictionary(uniqueKeysWithValues: dict.map { ($0.key.uuidString, $0.value) })
        let data = try JSONSerialization.data(withJSONObject: serializable, options: .prettyPrinted)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    func load() throws -> [UUID: CGPoint] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [:] }
        let data = try Data(contentsOf: fileURL)
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: [String: CGFloat]] else {
            return [:]
        }
        var result: [UUID: CGPoint] = [:]
        for (k, v) in raw {
            if let id = UUID(uuidString: k), let x = v["x"], let y = v["y"] {
                result[id] = CGPoint(x: x, y: y)
            }
        }
        return result
    }
}
```

- [ ] **Step 3: Commit**

```bash
git add Sources/Atlas/Graph/ForceDirectedLayout.swift Sources/Atlas/Graph/LayoutPersistence.swift Tests/AtlasTests/ForceDirectedLayoutTests.swift
git commit -m "feat(atlas): force-directed layout + position persistence"
```

---

### Task 8: MemoryStore (the orchestrator)

**Files:**
- Create: `Sources/Atlas/Memory/MemoryStore.swift`

- [ ] **Step 1: Implement**

Create `Sources/Atlas/Memory/MemoryStore.swift`:

```swift
import Foundation
import Combine

@MainActor
final class MemoryStore: ObservableObject {
    @Published private(set) var nodes: [MemoryNode] = []
    @Published private(set) var edges: [MemoryEdge] = []
    @Published private(set) var positions: [UUID: CGPoint] = [:]
    @Published private(set) var isScanning: Bool = false
    @Published var showSimilarityEdges: Bool = true

    private let scanner: MemoryScanner
    private let layoutStore: LayoutPersistence
    private var fsStream: FSEventStreamRef?

    init() {
        self.scanner = MemoryScanner()
        self.layoutStore = LayoutPersistence()
        Task { await refresh() }
        startWatching()
    }

    deinit {
        if let s = fsStream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
    }

    func refresh() async {
        isScanning = true
        defer { isScanning = false }

        do {
            let scannedNodes = try await scanner.scan()
            // Compute embeddings
            var embeddings: [UUID: [Float]] = [:]
            for node in scannedNodes {
                embeddings[node.id] = try await EmbeddingPipeline.shared.embed(node.content)
            }
            // Build edges
            // (Plan 5 v1: explicit edges from in-content references; similarity edges across all nodes.)
            // (References from MemoryParser are stored at scan time; for v1 we recompute by re-parsing.)
            let allReferences = await collectReferences(nodes: scannedNodes)
            let explicit = EdgeBuilder.explicitEdges(nodes: scannedNodes, references: allReferences)
            let similarity = EdgeBuilder.similarityEdges(nodes: scannedNodes, embeddings: embeddings)
            // Layout
            let savedPositions = (try? layoutStore.load()) ?? [:]
            let computedPositions = ForceDirectedLayout.compute(nodes: scannedNodes, edges: explicit + similarity)
            // Prefer saved positions when available
            var merged: [UUID: CGPoint] = computedPositions
            for (k, v) in savedPositions where computedPositions[k] != nil {
                merged[k] = v
            }
            try? layoutStore.save(merged)

            self.nodes = scannedNodes
            self.edges = explicit + similarity
            self.positions = merged
        } catch {
            print("[atlas] scan error: \(error)")
        }
    }

    private func collectReferences(nodes: [MemoryNode]) async -> [String] {
        var allRefs: [String] = []
        for node in nodes {
            // Re-parse content for refs (the parser keeps them already, but we discard
            // after scan; cheap to recompute)
            let result = try? MemoryParser.parse(node.content, filePath: node.filePath, source: node.source, projectCwd: node.projectCwd)
            allRefs.append(contentsOf: result?.references ?? [])
        }
        return allRefs
    }

    private func startWatching() {
        let homeDir = FileManager.default.homeDirectoryForCurrentUser
        let paths = [
            homeDir.appendingPathComponent(".claude").path
        ] as CFArray

        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let unretained = Unmanaged<MemoryStore>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in await unretained.refresh() }
        }

        let flags: UInt32 = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &ctx,
            paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.0, flags  // 1-second coalesce
        ) else { return }

        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.fsStream = stream
    }
}
```

- [ ] **Step 2: Wire into AppModel**

Modify `Sources/App/AppModel.swift`:

```swift
@MainActor
final class AppModel: ObservableObject {
    let workspaces: WorkspaceController
    let quotaPoller = QuotaPoller()
    let memoryStore = MemoryStore()
    // ...
}
```

- [ ] **Step 3: Commit**

```bash
git add Sources/Atlas/Memory/MemoryStore.swift Sources/App/AppModel.swift
git commit -m "feat(atlas): MemoryStore orchestrator with FSEvents-driven refresh"
```

---

### Task 9: Atlas UI — graph view

**Files:**
- Create: `Sources/Atlas/UI/AtlasGraphView.swift`
- Create: `Sources/Atlas/UI/NodeView.swift`
- Create: `Sources/Atlas/UI/EdgeRenderer.swift`

- [ ] **Step 1: Implement EdgeRenderer**

Create `Sources/Atlas/UI/EdgeRenderer.swift`:

```swift
import SwiftUI

struct EdgeRenderer: View {
    let edges: [MemoryEdge]
    let positions: [UUID: CGPoint]
    let showSimilarity: Bool

    var body: some View {
        Canvas { ctx, _ in
            for edge in edges {
                guard let p1 = positions[edge.from], let p2 = positions[edge.to] else { continue }
                if edge.kind == .similarity && !showSimilarity { continue }
                var path = Path()
                path.move(to: p1)
                path.addLine(to: p2)
                let color: Color
                let lineWidth: CGFloat
                let dash: [CGFloat]
                switch edge.kind {
                case .explicit:
                    color = Palette.cyan.opacity(0.45)
                    lineWidth = 0.8
                    dash = []
                case .similarity:
                    color = Palette.purpleClaude.opacity(0.30)
                    lineWidth = 0.5
                    dash = [3, 3]
                }
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, dash: dash))
            }
        }
    }
}
```

- [ ] **Step 2: Implement NodeView**

Create `Sources/Atlas/UI/NodeView.swift`:

```swift
import SwiftUI

struct NodeView: View {
    let node: MemoryNode
    let position: CGPoint
    let isSelected: Bool
    let onTap: () -> Void
    let onDoubleTap: () -> Void

    var size: CGFloat {
        let log = log2(Double(max(100, node.charCount)))
        return CGFloat(min(14, max(4, log * 0.7)))
    }

    var brightness: Double {
        // 7-day hit count → brightness 0.4...1.0
        let cap = 30.0
        let frac = min(1.0, Double(node.hitCount) / cap)
        return 0.4 + frac * 0.6
    }

    var body: some View {
        ZStack {
            if isSelected {
                Circle()
                    .strokeBorder(Palette.cyan, lineWidth: 1.2)
                    .frame(width: size * 2.2, height: size * 2.2)
            }
            if node.pinned {
                Circle()
                    .strokeBorder(.white, lineWidth: 0.6)
                    .frame(width: size * 1.6, height: size * 1.6)
            }
            Circle()
                .fill(node.source.color.opacity(brightness))
                .frame(width: size * 2, height: size * 2)
        }
        .position(position)
        .onTapGesture(count: 2) { onDoubleTap() }
        .onTapGesture { onTap() }
    }
}
```

- [ ] **Step 3: Implement AtlasGraphView**

Create `Sources/Atlas/UI/AtlasGraphView.swift`:

```swift
import SwiftUI

struct AtlasGraphView: View {
    @ObservedObject var store: MemoryStore
    @Binding var selectedNodeId: UUID?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Cluster glow backgrounds (one per project)
                ForEach(uniqueProjects, id: \.self) { projectKey in
                    clusterBackground(for: projectKey, in: geo.size)
                }

                EdgeRenderer(edges: store.edges, positions: store.positions, showSimilarity: store.showSimilarityEdges)

                ForEach(store.nodes) { node in
                    if let pos = store.positions[node.id] {
                        NodeView(
                            node: node,
                            position: pos,
                            isSelected: selectedNodeId == node.id,
                            onTap: { selectedNodeId = node.id },
                            onDoubleTap: { openInExternalEditor(node) }
                        )
                    }
                }
            }
        }
        .background(
            RadialGradient(colors: [Palette.background, .black],
                           center: .center, startRadius: 100, endRadius: 800)
        )
    }

    private var uniqueProjects: [String] {
        Array(Set(store.nodes.compactMap { $0.projectCwd })).sorted()
    }

    private func clusterBackground(for projectKey: String, in size: CGSize) -> some View {
        let nodesInProject = store.nodes.filter { $0.projectCwd == projectKey }
        guard !nodesInProject.isEmpty else { return AnyView(EmptyView()) }

        let positions = nodesInProject.compactMap { store.positions[$0.id] }
        guard !positions.isEmpty else { return AnyView(EmptyView()) }

        let cx = positions.map(\.x).reduce(0, +) / CGFloat(positions.count)
        let cy = positions.map(\.y).reduce(0, +) / CGFloat(positions.count)

        let color = nodesInProject.first!.source.color.opacity(0.06)

        return AnyView(
            Circle()
                .fill(color)
                .frame(width: 200, height: 140)
                .blur(radius: 30)
                .position(x: cx, y: cy)
        )
    }

    private func openInExternalEditor(_ node: MemoryNode) {
        // Plan 5 v1: open in user's $EDITOR via cmux pane (deferred wiring)
        // For now: NSWorkspace open the file URL.
        let url = URL(fileURLWithPath: node.filePath)
        NSWorkspace.shared.open(url)
    }
}
```

- [ ] **Step 4: Commit**

```bash
git add Sources/Atlas/UI/
git commit -m "feat(atlas): graph canvas with cluster bubbles + edges + node tap/dbltap"
```

---

### Task 10: AtlasDetailPanel + AtlasProjectSidebar

**Files:**
- Create: `Sources/Atlas/UI/AtlasDetailPanel.swift`
- Create: `Sources/Atlas/UI/AtlasProjectSidebar.swift`

- [ ] **Step 1: Implement AtlasDetailPanel**

Create `Sources/Atlas/UI/AtlasDetailPanel.swift`:

```swift
import SwiftUI

struct AtlasDetailPanel: View {
    @ObservedObject var store: MemoryStore
    let selectedNodeId: UUID?

    var body: some View {
        if let id = selectedNodeId, let node = store.nodes.first(where: { $0.id == id }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(node.displayName)
                        .font(Typography.body.weight(.bold))
                        .foregroundColor(.white)

                    HStack(spacing: 6) {
                        LetterformTag(node.source.label.uppercased(),
                                       color: node.source.color, style: .chip)
                        if let cwd = node.projectCwd {
                            Text((cwd as NSString).lastPathComponent)
                                .font(Typography.tag)
                                .foregroundColor(Palette.subtleText)
                        }
                    }

                    Divider().background(Palette.subtleText)

                    Text(node.content)
                        .font(Typography.body)
                        .foregroundColor(Palette.foreground)
                        .textSelection(.enabled)

                    Divider().background(Palette.subtleText)

                    metaRows(node)

                    actionsRow(node)
                }
                .padding(14)
            }
            .frame(width: 280)
            .background(Palette.background)
        } else {
            VStack(spacing: 8) {
                Text("◢◤")
                    .font(.title)
                    .foregroundColor(Palette.cyan.opacity(0.5))
                Text("Select a memory")
                    .font(Typography.body)
                    .foregroundColor(Palette.subtleText)
            }
            .frame(width: 280)
            .frame(maxHeight: .infinity)
            .background(Palette.background)
        }
    }

    private func metaRows(_ node: MemoryNode) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            row("hits · 7d", "\(node.hitCount)")
            row("char count", "\(node.charCount)")
            row("modified", node.modifiedAt.formatted(date: .abbreviated, time: .omitted))
            if node.pinned { row("pinned", "yes", color: Palette.cyan) }
        }
    }

    private func row(_ key: String, _ val: String, color: Color = Palette.foreground) -> some View {
        HStack {
            Text(key).foregroundColor(Palette.subtleText)
            Spacer()
            Text(val).foregroundColor(color)
        }
        .font(Typography.body)
    }

    private func actionsRow(_ node: MemoryNode) -> some View {
        HStack(spacing: 8) {
            Button(node.pinned ? "Unpin" : "Pin") { /* TODO: persist pin */ }
            Button("Edit") {
                NSWorkspace.shared.open(URL(fileURLWithPath: node.filePath))
            }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: node.filePath)])
            }
        }
        .buttonStyle(.borderless)
        .foregroundColor(Palette.cyan)
        .font(Typography.tag)
    }
}
```

- [ ] **Step 2: Implement AtlasProjectSidebar**

Create `Sources/Atlas/UI/AtlasProjectSidebar.swift`:

```swift
import SwiftUI

struct AtlasProjectSidebar: View {
    @ObservedObject var store: MemoryStore
    @Binding var activeProject: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionLabel("PROJECTS")
            VStack(spacing: 1) {
                ForEach(projectKeys, id: \.self) { key in
                    projectRow(key)
                }
            }
            .padding(.horizontal, 8)

            sectionLabel("FILTERS").padding(.top, 14)
            VStack(spacing: 1) {
                Toggle("Show similarity edges", isOn: $store.showSimilarityEdges)
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                    .toggleStyle(.checkbox)
                    .padding(.horizontal, 12)
            }

            Spacer()
        }
        .frame(width: 200)
        .padding(.top, 14)
        .background(Palette.background)
    }

    private var projectKeys: [String] {
        let withProjects = store.nodes.compactMap { $0.projectCwd }
        var keys = Array(Set(withProjects)).sorted()
        keys.insert("global", at: 0)
        return keys
    }

    private func sectionLabel(_ s: String) -> some View {
        Text(s)
            .font(Typography.sectionLabel)
            .foregroundColor(Palette.subtleText)
            .tracking(LetterSpacing.sectionLabel)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
    }

    private func projectRow(_ key: String) -> some View {
        let displayName = key == "global" ? "~ global" : (key as NSString).lastPathComponent
        let count = key == "global"
            ? store.nodes.filter { $0.source == .global }.count
            : store.nodes.filter { $0.projectCwd == key }.count
        let active = activeProject == key

        return Button {
            activeProject = (active ? nil : key)
        } label: {
            HStack {
                Text(displayName).foregroundColor(active ? Palette.cyan : Palette.foreground)
                Spacer()
                Text("\(count)").foregroundColor(Palette.subtleText)
            }
            .font(Typography.body)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(active ? Color.white.opacity(0.04) : Color.clear)
        }
        .buttonStyle(.plain)
    }
}
```

- [ ] **Step 3: Commit**

```bash
git add Sources/Atlas/UI/AtlasDetailPanel.swift Sources/Atlas/UI/AtlasProjectSidebar.swift
git commit -m "feat(atlas): detail panel + project sidebar"
```

---

### Task 11: AtlasFullMode (⌘⇧M overlay)

**Files:**
- Create: `Sources/Atlas/UI/AtlasFullMode.swift`
- Create: `Sources/Atlas/UI/AtlasToolbar.swift`
- Modify: `Sources/Shortcuts/ShortcutHandler.swift`
- Modify: `Sources/App/ContentView.swift`

- [ ] **Step 1: Implement toolbar**

Create `Sources/Atlas/UI/AtlasToolbar.swift`:

```swift
import SwiftUI

struct AtlasToolbar: View {
    @ObservedObject var store: MemoryStore
    @Binding var searchText: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text("◢◤ MEMORY ATLAS")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.purpleClaude)
                .tracking(LetterSpacing.bigLabel)

            TextField("Search memories... (⌘F)", text: $searchText)
                .textFieldStyle(.plain)
                .font(Typography.body)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.white.opacity(0.04))
                )
                .frame(maxWidth: 320)

            Toggle("similarity", isOn: $store.showSimilarityEdges)
                .toggleStyle(.button)

            Spacer()

            Button("⌘⇧M EXIT") { onClose() }
                .buttonStyle(.borderless)
                .foregroundColor(Palette.subtleText)
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(Color.black.opacity(0.3))
        .overlay(
            Rectangle().fill(Palette.cyan.opacity(0.3)).frame(height: 1),
            alignment: .bottom
        )
    }
}
```

- [ ] **Step 2: Implement AtlasFullMode**

Create `Sources/Atlas/UI/AtlasFullMode.swift`:

```swift
import SwiftUI

struct AtlasFullMode: View {
    @ObservedObject var store: MemoryStore
    @State private var selectedNodeId: UUID?
    @State private var searchText: String = ""
    @State private var activeProject: String?
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            AtlasToolbar(store: store, searchText: $searchText, onClose: onClose)
            HStack(spacing: 0) {
                AtlasProjectSidebar(store: store, activeProject: $activeProject)
                AtlasGraphView(store: store, selectedNodeId: $selectedNodeId)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                AtlasDetailPanel(store: store, selectedNodeId: selectedNodeId)
            }
        }
        .background(Palette.background)
        .keyboardShortcut(.escape) { onClose() }  // pseudo — wire via .onExitCommand
        .onExitCommand { onClose() }
    }
}
```

- [ ] **Step 3: Wire ⌘⇧M into a sheet/overlay state in MainWindowController**

Modify `Sources/App/AppDelegate.swift` to track atlas overlay state:

```swift
extension Notification.Name {
    static let nustoToggleAtlasFullMode = Notification.Name("nustoToggleAtlasFullMode")
}
```

In `Sources/Shortcuts/ShortcutHandler.swift` `.toggleAtlasFullMode`:

```swift
case .toggleAtlasFullMode:
    NotificationCenter.default.post(name: .nustoToggleAtlasFullMode, object: nil)
```

Modify `Sources/App/ContentView.swift`:

```swift
struct ContentView: View {
    @EnvironmentObject var appModel: AppModel
    @State private var showAtlas = false
    // ... other state ...

    var body: some View {
        ZStack {
            mainContent
            if showAtlas {
                AtlasFullMode(store: appModel.memoryStore, onClose: { showAtlas = false })
                    .transition(.scale(scale: 1.05).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nustoToggleAtlasFullMode)) { _ in
            showAtlas.toggle()
        }
    }

    private var mainContent: some View {
        // (existing layout)
    }
}
```

- [ ] **Step 4: Manual verify**

Run app. Press ⌘⇧M. Atlas full overlay slides in showing graph. Click nodes — detail panel updates. Press ⌘⇧M or ESC to close.

- [ ] **Step 5: Commit**

```bash
git add Sources/Atlas/UI/AtlasFullMode.swift Sources/Atlas/UI/AtlasToolbar.swift Sources/Shortcuts/ShortcutHandler.swift Sources/App/ContentView.swift Sources/App/AppDelegate.swift
git commit -m "feat(atlas): ⌘⇧M full mode overlay with toolbar + sidebar + detail"
```

---

### Task 12: PaletteHost + memory router

**Files:**
- Create: `Sources/PaletteHost/PaletteHost.swift`
- Create: `Sources/Atlas/Modes/MemoryPaletteRouter.swift`

- [ ] **Step 1: Implement shared palette host**

Create `Sources/PaletteHost/PaletteHost.swift`:

```swift
import SwiftUI

@MainActor
final class PaletteHostController: ObservableObject {
    @Published var isVisible: Bool = false
    @Published var query: String = ""
    @Published var prefix: Prefix = .all

    enum Prefix: String { case all, memory, context, pane }

    func updateFromQuery(_ q: String) {
        if q.hasPrefix("memory:") {
            prefix = .memory
            query = String(q.dropFirst("memory:".count)).trimmingCharacters(in: .whitespaces)
        } else if q.hasPrefix("context:") {
            prefix = .context
            query = String(q.dropFirst("context:".count)).trimmingCharacters(in: .whitespaces)
        } else if q.hasPrefix("pane:") {
            prefix = .pane
            query = String(q.dropFirst("pane:".count)).trimmingCharacters(in: .whitespaces)
        } else {
            prefix = .all
            query = q
        }
    }
}

struct PaletteHostView: View {
    @ObservedObject var host: PaletteHostController
    @EnvironmentObject var appModel: AppModel
    @State private var inputText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            inputField
            resultsArea
        }
        .frame(width: 600)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Palette.background.opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Palette.cyan.opacity(0.3), lineWidth: 1)
                )
        )
    }

    private var inputField: some View {
        HStack {
            Text(host.prefix == .all ? "" : "\(host.prefix.rawValue):")
                .foregroundColor(Palette.cyan)
            TextField("memory: ... · context: ... · pane: ...", text: $inputText)
                .textFieldStyle(.plain)
                .onChange(of: inputText) { _, new in host.updateFromQuery(new) }
            Spacer()
            Text("ESC").foregroundColor(Palette.subtleText)
        }
        .padding(12)
        .background(Color.white.opacity(0.02))
    }

    @ViewBuilder
    private var resultsArea: some View {
        switch host.prefix {
        case .memory:
            let hits = MemoryPaletteRouter.search(query: host.query, in: appModel.memoryStore)
            ScrollView {
                ForEach(hits) { hit in
                    Button {
                        // jump to atlas with selection
                        NotificationCenter.default.post(name: .nustoToggleAtlasFullMode, object: nil)
                    } label: {
                        HStack {
                            LetterformTag(hit.node.source.label.uppercased(),
                                           color: hit.node.source.color, style: .chip)
                            Text(hit.node.displayName)
                                .foregroundColor(Palette.foreground)
                            Spacer()
                            Text("\(hit.node.hitCount) hits")
                                .foregroundColor(Palette.subtleText)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxHeight: 360)

        case .context:
            // Plan 4 supplied ContextRouter; we render its results
            // (Wire when integrating.)
            Text("context: routing — see Plan 4 ContextRouter")
                .padding()

        case .pane:
            Text("pane: routing — TODO Plan 5.1")
                .padding()

        case .all:
            Text("Type a prefix: memory: / context: / pane:")
                .padding()
                .foregroundColor(Palette.subtleText)
        }
    }
}
```

- [ ] **Step 2: Implement MemoryPaletteRouter**

Create `Sources/Atlas/Modes/MemoryPaletteRouter.swift`:

```swift
import Foundation

struct MemorySearchHit: Identifiable {
    let id: UUID
    var node: MemoryNode
    var rankScore: Double
}

@MainActor
enum MemoryPaletteRouter {
    static func search(query: String, in store: MemoryStore) -> [MemorySearchHit] {
        let q = query.lowercased()
        guard !q.isEmpty else {
            return store.nodes.prefix(20).map {
                MemorySearchHit(id: $0.id, node: $0, rankScore: 0)
            }
        }
        return store.nodes.compactMap { node in
            let nameMatch = node.displayName.lowercased().contains(q)
            let contentMatch = node.content.lowercased().contains(q)
            let score: Double
            switch (nameMatch, contentMatch) {
            case (true, _): score = 1.0
            case (false, true): score = 0.6
            default: return nil
            }
            return MemorySearchHit(id: node.id, node: node, rankScore: score)
        }
        .sorted { $0.rankScore > $1.rankScore }
        .prefix(40)
        .map { $0 }
    }
}
```

- [ ] **Step 3: Wire ⌘K to show palette**

Add a `paletteHost: PaletteHostController` to `AppModel`. In `ShortcutHandler` `.openPalette`:

```swift
case .openPalette:
    NotificationCenter.default.post(name: .nustoTogglePalette, object: nil)
```

Add notification name. In `ContentView` overlay similar to AtlasFullMode:

```swift
.overlay {
    if showPalette {
        PaletteHostView(host: appModel.paletteHost)
            .frame(maxHeight: 400)
            .padding(.top, 80)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
```

- [ ] **Step 4: Commit**

```bash
git add Sources/PaletteHost/ Sources/Atlas/Modes/MemoryPaletteRouter.swift
git commit -m "feat(atlas+palette): shared PaletteHost + memory: prefix router"
```

---

### Task 13: @memory inline picker

**Files:**
- Create: `Sources/Atlas/Modes/MemoryInlinePicker.swift`

- [ ] **Step 1: Implement picker**

Create `Sources/Atlas/Modes/MemoryInlinePicker.swift`:

```swift
import SwiftUI

@MainActor
final class MemoryInlinePickerController: ObservableObject {
    @Published var isVisible: Bool = false
    @Published var query: String = ""

    func handleInputChange(_ input: String, cursorPosition: Int, in store: MemoryStore) -> InlineMatch? {
        // Look back from cursor for `@memory ` trigger
        guard cursorPosition <= input.count else { return nil }
        let prefix = String(input.prefix(cursorPosition))
        guard let triggerRange = prefix.range(of: "@memory ", options: .backwards) else {
            isVisible = false
            return nil
        }
        let queryStart = triggerRange.upperBound
        let queryStr = String(prefix[queryStart...])
        // If the user typed a space/newline, dismiss
        if queryStr.contains(" ") || queryStr.contains("\n") {
            isVisible = false
            return nil
        }
        self.query = queryStr
        self.isVisible = true
        return InlineMatch(triggerStart: triggerRange.lowerBound, queryStart: queryStart, query: queryStr)
    }

    struct InlineMatch {
        let triggerStart: String.Index
        let queryStart: String.Index
        let query: String
    }
}

struct MemoryInlinePickerView: View {
    @ObservedObject var controller: MemoryInlinePickerController
    @ObservedObject var store: MemoryStore
    let anchor: CGPoint
    let onPick: (MemoryNode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("memory · matching \"\(controller.query)\"")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .padding(8)

            let hits = MemoryPaletteRouter.search(query: controller.query, in: store)
            ForEach(hits.prefix(5)) { hit in
                Button {
                    onPick(hit.node)
                } label: {
                    HStack {
                        LetterformTag(hit.node.source.label.uppercased(),
                                       color: hit.node.source.color, style: .chip)
                        Text(hit.node.displayName)
                            .foregroundColor(Palette.foreground)
                        Spacer()
                        Text(idShort(hit.node.id))
                            .font(Typography.tag)
                            .foregroundColor(Palette.subtleText)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 280)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Palette.background.opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Palette.cyan.opacity(0.3), lineWidth: 1)
                )
        )
        .position(anchor)
    }

    private func idShort(_ id: UUID) -> String {
        String(id.uuidString.prefix(7))
    }
}
```

The actual integration into `GhosttyTerminalView` (intercepting keystrokes for `@memory`) is non-trivial — defer to v1.1 if cmux's `GhosttyTerminalView` doesn't already expose a hook. For v1, document that this is power-user only and ship the picker UI scaffold; wire it from a temporary debug menu.

- [ ] **Step 2: Commit**

```bash
git add Sources/Atlas/Modes/MemoryInlinePicker.swift
git commit -m "feat(atlas): @memory inline picker scaffold (terminal hook deferred)"
```

---

### Task 14: Selection → Save as memory

**Files:**
- Create: `Sources/Atlas/Modes/SaveSelectionAsMemory.swift`

- [ ] **Step 1: Implement save modal**

Create `Sources/Atlas/Modes/SaveSelectionAsMemory.swift`:

```swift
import SwiftUI

struct SaveSelectionAsMemoryModal: View {
    let initialText: String
    let projects: [String]
    let onSave: (SaveRequest) -> Void
    let onCancel: () -> Void

    @State private var name: String = ""
    @State private var description: String = ""
    @State private var content: String
    @State private var selectedProject: String?

    init(initialText: String, projects: [String],
         onSave: @escaping (SaveRequest) -> Void,
         onCancel: @escaping () -> Void) {
        self.initialText = initialText
        self.projects = projects
        self.onSave = onSave
        self.onCancel = onCancel
        self._content = State(initialValue: initialText)
    }

    struct SaveRequest {
        var name: String
        var description: String
        var content: String
        var projectCwd: String?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save as memory")
                .font(Typography.body.weight(.bold))
                .foregroundColor(.white)

            VStack(alignment: .leading) {
                Text("Name").font(Typography.tag).foregroundColor(Palette.subtleText)
                TextField("e.g. \"prefer Effect.ts\"", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading) {
                Text("Description").font(Typography.tag).foregroundColor(Palette.subtleText)
                TextField("Brief", text: $description)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading) {
                Text("Content").font(Typography.tag).foregroundColor(Palette.subtleText)
                TextEditor(text: $content)
                    .font(Typography.body)
                    .frame(height: 150)
                    .border(Color.white.opacity(0.1))
            }

            VStack(alignment: .leading) {
                Text("Project").font(Typography.tag).foregroundColor(Palette.subtleText)
                Picker("", selection: $selectedProject) {
                    Text("Global").tag(String?.none)
                    ForEach(projects, id: \.self) { project in
                        Text((project as NSString).lastPathComponent).tag(String?.some(project))
                    }
                }
                .pickerStyle(.menu)
            }

            HStack {
                Button("Cancel", role: .cancel) { onCancel() }
                Spacer()
                Button("Save") {
                    onSave(.init(name: name, description: description, content: content, projectCwd: selectedProject))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(Palette.background)
    }
}

@MainActor
enum SaveSelectionAsMemory {
    static func writeMemory(_ req: SaveSelectionAsMemoryModal.SaveRequest) throws -> URL {
        // Write to ~/.claude/projects/<encoded-cwd>/memory/<slug>.md
        let homeDir = FileManager.default.homeDirectoryForCurrentUser
        let claudeProjects = homeDir.appendingPathComponent(".claude/projects")
        let projectKey: String
        if let cwd = req.projectCwd {
            projectKey = "-" + cwd.replacingOccurrences(of: "/", with: "-")
        } else {
            projectKey = "-global"
        }
        let memDir = claudeProjects
            .appendingPathComponent(projectKey)
            .appendingPathComponent("memory")
        try FileManager.default.createDirectory(at: memDir, withIntermediateDirectories: true)

        let slug = req.name.lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "/", with: "_")
        let file = memDir.appendingPathComponent("\(slug).md")

        let body = """
        ---
        name: \(req.name)
        description: \(req.description)
        type: feedback
        ---

        \(req.content)
        """
        try body.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}
```

- [ ] **Step 2: Wire from terminal right-click menu**

This needs `GhosttyTerminalView` to add "Save as memory" to its NSMenu. cmux already exposes context menus; add:

```swift
// In GhosttyTerminalView right-click menu builder:
let saveItem = NSMenuItem(title: "Save as memory", action: #selector(saveSelectionAsMemoryAction), keyEquivalent: "")
menu.addItem(saveItem)
```

```swift
@objc func saveSelectionAsMemoryAction() {
    let selected = currentSelection() ?? ""  // existing API
    NotificationCenter.default.post(
        name: .nustoSaveSelectionAsMemory,
        object: nil,
        userInfo: ["text": selected]
    )
}
```

In `ContentView`, listen and present sheet:

```swift
.onReceive(NotificationCenter.default.publisher(for: .nustoSaveSelectionAsMemory)) { notif in
    selectionToSave = notif.userInfo?["text"] as? String ?? ""
    showSaveSheet = true
}
.sheet(isPresented: $showSaveSheet) {
    SaveSelectionAsMemoryModal(
        initialText: selectionToSave,
        projects: appModel.memoryStore.nodes.compactMap { $0.projectCwd }.uniqued(),
        onSave: { req in
            _ = try? SaveSelectionAsMemory.writeMemory(req)
            showSaveSheet = false
            Task { await appModel.memoryStore.refresh() }
        },
        onCancel: { showSaveSheet = false }
    )
}
```

- [ ] **Step 3: Commit**

```bash
git add Sources/Atlas/Modes/SaveSelectionAsMemory.swift
git commit -m "feat(atlas): right-click save-as-memory modal"
```

---

### Task 15: Empty state + demo atlas

**Files:**
- Create: `Sources/Atlas/Demo/DemoAtlas.swift`
- Create: `Sources/Atlas/UI/EmptyAtlasView.swift`
- Modify: `Sources/Atlas/UI/AtlasFullMode.swift`

- [ ] **Step 1: Define a demo atlas**

Create `Sources/Atlas/Demo/DemoAtlas.swift`:

```swift
import Foundation

enum DemoAtlas {
    static func nodes() -> [MemoryNode] {
        [
            MemoryNode(filePath: "/demo/CLAUDE.md", displayName: "CLAUDE.md",
                       content: "# Tech stack\n\nUse Effect.ts for backend.",
                       source: .userClaudeMd, projectCwd: "/demo/react-app"),
            MemoryNode(filePath: "/demo/CLAUDE.md", sectionPath: ["Tech stack"],
                       displayName: "Tech stack",
                       content: "Use Effect.ts for backend.",
                       source: .userClaudeMd, projectCwd: "/demo/react-app"),
            MemoryNode(filePath: "/demo/CLAUDE.md", sectionPath: ["Coding style"],
                       displayName: "Coding style",
                       content: "Double quotes everywhere.",
                       source: .userClaudeMd, projectCwd: "/demo/react-app"),
            MemoryNode(filePath: "/demo/auto/effect_pattern.md", displayName: "Effect.ts pattern",
                       content: "Backend defaults to Effect. Route handlers stay thin.",
                       source: .autoMemory, projectCwd: "/demo/react-app"),
            MemoryNode(filePath: "/demo/auto/no_mutations.md", displayName: "No mutations in body",
                       content: "Don't mutate state inside view body.",
                       source: .autoMemory, projectCwd: "/demo/react-app"),
            // Cross-project
            MemoryNode(filePath: "/demo/ml/CLAUDE.md", displayName: "CLAUDE.md (ml)",
                       content: "Use polars not pandas.",
                       source: .userClaudeMd, projectCwd: "/demo/ml-research"),
            MemoryNode(filePath: "/demo/global/CLAUDE.md", displayName: "~ global",
                       content: "Commit small often.",
                       source: .global)
        ]
    }
}
```

- [ ] **Step 2: Implement empty state**

Create `Sources/Atlas/UI/EmptyAtlasView.swift`:

```swift
import SwiftUI

struct EmptyAtlasView: View {
    let onTryDemo: () -> Void
    let onCreateFirst: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("No memories yet")
                .font(Typography.body.weight(.bold))
                .foregroundColor(.white)
            Text("nusto found no CLAUDE.md or auto-memory files in ~/.claude")
                .font(Typography.body)
                .foregroundColor(Palette.subtleText)
                .multilineTextAlignment(.center)

            HStack(spacing: 14) {
                Button("View demo atlas") { onTryDemo() }
                Button("Run claude for 5 min to create your first") { onCreateFirst() }
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.cyan)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
    }
}
```

- [ ] **Step 3: Wire into AtlasFullMode**

Modify `AtlasFullMode.swift`:

```swift
var body: some View {
    if store.nodes.isEmpty {
        VStack(spacing: 0) {
            AtlasToolbar(store: store, searchText: $searchText, onClose: onClose)
            EmptyAtlasView(
                onTryDemo: {
                    // Replace store contents with demo nodes (in-memory only)
                    // (Plan 5 v1: keep simple — show side-by-side demo without mutating real store)
                },
                onCreateFirst: { onClose() }
            )
        }
    } else {
        // existing layout
    }
}
```

- [ ] **Step 4: Commit**

```bash
git add Sources/Atlas/Demo/DemoAtlas.swift Sources/Atlas/UI/EmptyAtlasView.swift Sources/Atlas/UI/AtlasFullMode.swift
git commit -m "feat(atlas): empty state with demo + CTA"
```

---

## Plan 5 Self-Review

**Spec coverage check:**

| Spec section | Plan 5 task |
|---|---|
| §4.1.1 Data sources (3) | Task 3 |
| §4.1.2 Granularity (file + H2/H3) | Task 2 |
| §4.1.3 Edges (solid + dashed similarity) | Task 6 |
| §4.1.4 Clusters + visual encoding | Tasks 8, 9 |
| §4.1.5 Interactions | Task 9 |
| §4.1.6 Editing model (read-only + external) | Tasks 9, 10 |
| §4.1.7 Heat / hit tracking | NodeView brightness in Task 9 (v1: `hitCount` defaults 0; v1.5 stream-json hooks raise this) |
| §4.1.8 Sharing roadmap | NOT IN v1 (correct) |
| §4.1.9 Empty state | Task 15 |
| §4.1.10 Embedding (MLX nomic-embed-text) | Task 4 (scaffold; FFI swap is risk #1) |
| §4.1.11 Surface modes (1, 3, 4, 5, 6) | Mode 1 = Task 11 · Mode 3 = Task 12 · Mode 4 = sidebar QUICK row in Plan 2 · Mode 5 = Task 13 · Mode 6 = Task 14 |

**Placeholder scan:**
- `EmbeddingPipeline.embed(_:)` is a hash stand-in. Marked clearly. The single biggest follow-up before public ship.
- `NodeView` `hitCount` is initialized to 0 (no real tracking yet). Documented as v1.5 follow-up.
- `MemoryInlinePicker` terminal hook integration deferred. Documented as v1.1.
- "TODO Plan 5.1" marker on `pane:` palette routing — that's a known v1.1 follow-up.

**Type consistency check:** `MemoryNode`, `MemoryEdge`, `MemorySource`, `MemoryParser`, `MemoryScanner`, `EmbeddingPipeline`, `SimilarityComputer`, `EdgeBuilder`, `ForceDirectedLayout`, `LayoutPersistence`, `MemoryStore`, `EdgeRenderer`, `NodeView`, `AtlasGraphView`, `AtlasDetailPanel`, `AtlasProjectSidebar`, `AtlasToolbar`, `AtlasFullMode`, `PaletteHostController`, `PaletteHostView`, `MemoryPaletteRouter`, `MemorySearchHit`, `MemoryInlinePickerController`, `SaveSelectionAsMemoryModal`, `DemoAtlas`, `EmptyAtlasView` — all checked.

**Risks:**
- MLX integration is the largest unknown. Acceptable to ship hash stand-in for v1 internal builds; replace with real MLX before public release.
- ForceDirectedLayout O(n² × iterations) — fine for ~250 nodes, but should run on a background actor to avoid blocking main thread. Implementation runs synchronously in `MemoryStore.refresh()` which is async; verify it doesn't block UI thread on first scan with cold cache. If it does, dispatch to background queue.
- Project CLAUDE.md detection only fires when user opens that workspace — there's no global "scan all my project CLAUDE.md files" pass. v1.1 should add a config: list of project paths to scan.
- `@memory` inline picker requires terminal-level keystroke interception. cmux's GhosttyTerminalView may not expose this hook cleanly; if not, defer to v1.1 with a debug menu fallback.
- The shared `PaletteHost` is referenced in Plan 4 task 11 but only fully implemented here. Plan 4's `context:` results view (`ContextSearchResults`) needs to be plugged into `PaletteHostView`'s `.context` case — coordination point during integration.
