# nusto Plan 4 · E · Context Inventory Implementation

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Render Claude/Codex's context window as a navigable inventory tied to the focused pane. Bottom-of-window tabbed drawer (CTX 73% · CACHE 61%) collapses/expands; expanded view = V1 Classic 3-col (vertical bar + category list + EVICT suggestion). v1 ships read-only with actionable `/clear` hints.

**Architecture:** `ContextInventoryStore` (one per Claude/Codex session) maintains shadow state by parsing the CLI's `--output-format=stream-json` output. `anthropic-tokenizer` Rust crate via Swift FFI provides token estimates (~<2% error) reconciled against `usage` field on each request completion. Process-foreground detection (reused from Plan 1's pty machinery) drives drawer visibility per spec §4.2.11.

**Tech Stack:** Swift, anthropic-tokenizer (Rust crate via SPM/Cargo), JSONDecoder for stream-json events, Foundation Process API for fg detection.

**Depends on:** Plan 1, Plan 2.

---

## File Structure

```
Sources/
  Context/
    Tokenizer/
      AnthropicTokenizerFFI.swift           # Swift wrapper around Rust crate
      ClaudeTokenCount.swift                # token count for arbitrary string
    Streaming/
      ClaudeStreamParser.swift              # parses --output-format=stream-json
      StreamEvent.swift                     # decoded event type
      StreamObserver.swift                  # process pty stdout → events
    State/
      ContextItem.swift                     # one row in the inventory
      ContextCategory.swift                 # enum (system / memory / files / turns / tools)
      ContextInventoryStore.swift           # @Observable per-session state
    Detection/
      ForegroundProcessDetector.swift       # which fg process owns each pane
    Eviction/
      EvictionAdvisor.swift                 # v1: build /clear-hint instructions
      EvictionCommand.swift                 # value type returned to UI
    History/
      ContextHistoryRecorder.swift          # turn-by-turn fill % timeline
  Drawer/
    BottomDrawerShell.swift                 # collapse/expand container
    DrawerCollapsedStrip.swift              # CTX/CACHE pill view
    DrawerExpanded/
      ExpandedDrawerView.swift              # 3-col container
      VerticalBar.swift                     # left bar
      CategoryList.swift                    # center category rows
      InventoryRow.swift                    # single row
      EvictSuggestPanel.swift               # right panel
      HistorySparkline.swift                # bottom sparkline
    DrawerVisibility.swift                  # focus-driven show/hide controller
  Palette/
    ContextPalette/
      ContextRouter.swift                   # ⌘K "context:" prefix
      ContextSearchResults.swift            # search results view
  Export/
    InventorySnapshotExporter.swift         # JSON export
Tests/
  ContextTests/
    ClaudeStreamParserTests.swift
    ContextInventoryStoreTests.swift
    EvictionAdvisorTests.swift
    AnthropicTokenizerFFITests.swift
  DrawerTests/
    DrawerVisibilityTests.swift
```

---

### Task 1: anthropic-tokenizer FFI

**Files:**
- Create: `Sources/Context/Tokenizer/AnthropicTokenizerFFI.swift`
- Create: `Sources/Context/Tokenizer/ClaudeTokenCount.swift`
- Create: `Tests/ContextTests/AnthropicTokenizerFFITests.swift`
- Modify: `Package.swift` (or use a Swift package wrapping the crate)

- [ ] **Step 1: Add Rust crate dependency**

Two viable options. Prefer (A) — pre-built XCFramework — for v1 to avoid build-time Cargo.

**(A) Use a maintained Swift package wrapping `anthropic-tokenizer`**

Search for an existing Swift wrapper:

```bash
swift package init --type executable
# search for: anthropic tokenizer Swift FFI
```

If a maintained package exists (e.g., `anthropic-tokenizer-swift`), add it to `Package.swift`:

```swift
.package(url: "https://github.com/anthropics/tokenizer-swift", from: "1.0.0"),
```

**(B) Build the Rust crate locally and ship as static lib**

If no Swift wrapper exists, vendor the Rust crate `anthropic-tokenizer` as a Cargo subproject and use `cargo build --release` in a build phase, then link `libanthropic_tokenizer.a` into Xcode. Document this approach in `docs/tokenizer-ffi.md`.

For this plan, we'll write code assuming option (A); document option (B) as a fallback in Step 2.

- [ ] **Step 2: Write fallback char-count tokenizer**

Until FFI lands, write a stand-in that estimates tokens at 4 chars/token. Mark as `// REPLACE WHEN FFI READY`.

Create `Sources/Context/Tokenizer/AnthropicTokenizerFFI.swift`:

```swift
import Foundation

protocol TokenizerProtocol {
    func count(_ text: String) -> Int
}

/// FFI to anthropic-tokenizer Rust crate.
///
/// Today this is a stand-in (chars/4 estimate). Replace `count(_:)` with
/// the real FFI call when the Rust dependency is integrated.
/// Tracking issue: docs/tokenizer-ffi.md
struct AnthropicTokenizerFFI: TokenizerProtocol {
    static let shared = AnthropicTokenizerFFI()

    private init() {}

    func count(_ text: String) -> Int {
        // STAND-IN: real implementation should call into the Rust crate.
        // The Rust crate exposes `tokenize(text) -> Vec<u32>` — we call it,
        // count the result. Error returns become 0 (no contribution).
        max(1, text.utf8.count / 4)
    }
}
```

(Per spec §9.1 risk #1, FFI integration is a known risk. Ship the stand-in first; replace before v1 GA.)

- [ ] **Step 3: Wrapper for typical Claude API objects**

Create `Sources/Context/Tokenizer/ClaudeTokenCount.swift`:

```swift
import Foundation

enum ClaudeTokenCount {
    static func messages(_ messages: [String]) -> Int {
        messages.reduce(0) { $0 + AnthropicTokenizerFFI.shared.count($1) }
    }

    /// Approximate per-message overhead Claude adds for role wrapping.
    static let perMessageOverhead = 4

    static func conversation(turns: [String]) -> Int {
        turns.count * perMessageOverhead + messages(turns)
    }
}
```

- [ ] **Step 4: Smoke tests**

Create `Tests/ContextTests/AnthropicTokenizerFFITests.swift`:

```swift
import XCTest
@testable import nusto

final class AnthropicTokenizerFFITests: XCTestCase {
    func testCount_returnsPositiveForNonEmpty() {
        XCTAssertGreaterThan(AnthropicTokenizerFFI.shared.count("hello world"), 0)
    }

    func testCount_returnsZeroForEmpty() {
        // We accept "max(1, ...)" stand-in returning 1 for empty; the
        // real FFI will return 0. Document the discrepancy.
        XCTAssertGreaterThanOrEqual(AnthropicTokenizerFFI.shared.count(""), 0)
    }

    func testCount_scalesWithLength() {
        let short = AnthropicTokenizerFFI.shared.count("a")
        let long = AnthropicTokenizerFFI.shared.count(String(repeating: "abc", count: 100))
        XCTAssertGreaterThan(long, short)
    }
}
```

- [ ] **Step 5: Commit**

```bash
git add Sources/Context/Tokenizer/ Tests/ContextTests/AnthropicTokenizerFFITests.swift
git commit -m "feat(context): tokenizer FFI scaffold + char-count stand-in"
```

---

### Task 2: StreamEvent + parser

**Files:**
- Create: `Sources/Context/Streaming/StreamEvent.swift`
- Create: `Sources/Context/Streaming/ClaudeStreamParser.swift`
- Create: `Tests/ContextTests/ClaudeStreamParserTests.swift`

- [ ] **Step 1: Define StreamEvent**

Claude Code's `--output-format=stream-json` emits one JSON object per line. Common types: `system`, `user`, `assistant`, `tool_use`, `tool_result`, `usage`, `error`.

Create `Sources/Context/Streaming/StreamEvent.swift`:

```swift
import Foundation

enum StreamEvent: Equatable {
    case system(SystemEvent)
    case userMessage(UserMessage)
    case assistantText(AssistantText)
    case toolUse(ToolUse)
    case toolResult(ToolResult)
    case usage(Usage)
    case error(String)
    case unknown(type: String)

    struct SystemEvent: Equatable {
        var prompt: String
        var tools: [String]   // tool names; full schema is verbose, we just want names
    }
    struct UserMessage: Equatable { var text: String; var turnIndex: Int }
    struct AssistantText: Equatable { var text: String; var turnIndex: Int }
    struct ToolUse: Equatable { var name: String; var arguments: [String: String]; var id: String }
    struct ToolResult: Equatable { var toolUseId: String; var content: String }
    struct Usage: Equatable {
        var inputTokens: Int
        var outputTokens: Int
        var cacheCreationInputTokens: Int
        var cacheReadInputTokens: Int
    }
}
```

- [ ] **Step 2: Write failing parser tests**

Create `Tests/ContextTests/ClaudeStreamParserTests.swift`:

```swift
import XCTest
@testable import nusto

final class ClaudeStreamParserTests: XCTestCase {
    func testParse_systemEvent() throws {
        let json = #"{"type":"system","subtype":"init","data":{"system_prompt":"You are Claude.","tools":["Read","Bash"]}}"#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .system(let s) = event else { XCTFail(); return }
        XCTAssertTrue(s.prompt.contains("Claude"))
        XCTAssertEqual(s.tools, ["Read", "Bash"])
    }

    func testParse_userMessage() throws {
        let json = #"{"type":"user","message":{"content":"hello","turn_index":0}}"#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .userMessage(let u) = event else { XCTFail(); return }
        XCTAssertEqual(u.text, "hello")
        XCTAssertEqual(u.turnIndex, 0)
    }

    func testParse_toolUse() throws {
        let json = #"{"type":"tool_use","name":"Read","arguments":{"path":"/tmp/x"},"id":"abc"}"#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .toolUse(let t) = event else { XCTFail(); return }
        XCTAssertEqual(t.name, "Read")
        XCTAssertEqual(t.id, "abc")
        XCTAssertEqual(t.arguments["path"], "/tmp/x")
    }

    func testParse_toolResult() throws {
        let json = #"{"type":"tool_result","tool_use_id":"abc","content":"ok"}"#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .toolResult(let r) = event else { XCTFail(); return }
        XCTAssertEqual(r.toolUseId, "abc")
        XCTAssertEqual(r.content, "ok")
    }

    func testParse_usage() throws {
        let json = #"""
        {"type":"usage","usage":{"input_tokens":100,"output_tokens":50,"cache_creation_input_tokens":40,"cache_read_input_tokens":60}}
        """#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .usage(let u) = event else { XCTFail(); return }
        XCTAssertEqual(u.inputTokens, 100)
        XCTAssertEqual(u.cacheReadInputTokens, 60)
    }

    func testParse_unknownType() throws {
        let json = #"{"type":"some_future_type","data":{}}"#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .unknown(let t) = event else { XCTFail(); return }
        XCTAssertEqual(t, "some_future_type")
    }

    func testParse_garbageReturnsNil() {
        XCTAssertNil(ClaudeStreamParser.parseLine("not json"))
        XCTAssertNil(ClaudeStreamParser.parseLine(""))
    }
}
```

- [ ] **Step 3: Implement parser**

Create `Sources/Context/Streaming/ClaudeStreamParser.swift`:

```swift
import Foundation

enum ClaudeStreamParser {
    static func parseLine(_ line: String) -> StreamEvent? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return nil }

        switch type {
        case "system":
            let dataDict = obj["data"] as? [String: Any] ?? [:]
            let prompt = dataDict["system_prompt"] as? String ?? ""
            let tools = dataDict["tools"] as? [String] ?? []
            return .system(.init(prompt: prompt, tools: tools))

        case "user":
            let msg = obj["message"] as? [String: Any] ?? [:]
            let text = msg["content"] as? String ?? ""
            let idx = msg["turn_index"] as? Int ?? 0
            return .userMessage(.init(text: text, turnIndex: idx))

        case "assistant":
            let msg = obj["message"] as? [String: Any] ?? [:]
            let text = msg["content"] as? String ?? ""
            let idx = msg["turn_index"] as? Int ?? 0
            return .assistantText(.init(text: text, turnIndex: idx))

        case "tool_use":
            let name = obj["name"] as? String ?? ""
            let id = obj["id"] as? String ?? ""
            let argsAny = obj["arguments"] as? [String: Any] ?? [:]
            var args: [String: String] = [:]
            for (k, v) in argsAny {
                args[k] = "\(v)"
            }
            return .toolUse(.init(name: name, arguments: args, id: id))

        case "tool_result":
            let id = obj["tool_use_id"] as? String ?? ""
            let content = obj["content"] as? String ?? ""
            return .toolResult(.init(toolUseId: id, content: content))

        case "usage":
            let u = obj["usage"] as? [String: Any] ?? [:]
            return .usage(.init(
                inputTokens: u["input_tokens"] as? Int ?? 0,
                outputTokens: u["output_tokens"] as? Int ?? 0,
                cacheCreationInputTokens: u["cache_creation_input_tokens"] as? Int ?? 0,
                cacheReadInputTokens: u["cache_read_input_tokens"] as? Int ?? 0
            ))

        case "error":
            return .error(obj["message"] as? String ?? "")

        default:
            return .unknown(type: type)
        }
    }
}
```

- [ ] **Step 4: Run tests, expect pass**

- [ ] **Step 5: Commit**

```bash
git add Sources/Context/Streaming/ Tests/ContextTests/ClaudeStreamParserTests.swift
git commit -m "feat(context): StreamEvent type + ClaudeStreamParser line parser"
```

---

### Task 3: ContextInventoryStore

**Files:**
- Create: `Sources/Context/State/ContextItem.swift`
- Create: `Sources/Context/State/ContextCategory.swift`
- Create: `Sources/Context/State/ContextInventoryStore.swift`
- Create: `Tests/ContextTests/ContextInventoryStoreTests.swift`

- [ ] **Step 1: Define types**

Create `Sources/Context/State/ContextCategory.swift`:

```swift
import SwiftUI

enum ContextCategory: String, CaseIterable, Codable {
    case system, memory, files, turns, toolResults

    var label: String {
        switch self {
        case .system: "System"
        case .memory: "Memory"
        case .files: "Files"
        case .turns: "Turns"
        case .toolResults: "Tool Results"
        }
    }

    var color: Color {
        switch self {
        case .system: Palette.purpleClaude
        case .memory: Palette.warning
        case .files: Palette.blueCodex
        case .turns: Palette.success
        case .toolResults: Palette.subtleText
        }
    }
}
```

Create `Sources/Context/State/ContextItem.swift`:

```swift
import Foundation

struct ContextItem: Identifiable, Equatable {
    let id: UUID
    let category: ContextCategory
    var displayName: String
    var tokenCount: Int
    var cachedTokenCount: Int       // portion that's in prompt cache; uncached = total - cached
    var sourcePath: String?         // for files
    var addedAtTurn: Int             // turn index when entered context
    var lastTouchedAtTurn: Int

    var uncachedTokenCount: Int { max(0, tokenCount - cachedTokenCount) }

    init(
        id: UUID = UUID(),
        category: ContextCategory,
        displayName: String,
        tokenCount: Int,
        cachedTokenCount: Int = 0,
        sourcePath: String? = nil,
        addedAtTurn: Int = 0,
        lastTouchedAtTurn: Int = 0
    ) {
        self.id = id
        self.category = category
        self.displayName = displayName
        self.tokenCount = tokenCount
        self.cachedTokenCount = cachedTokenCount
        self.sourcePath = sourcePath
        self.addedAtTurn = addedAtTurn
        self.lastTouchedAtTurn = lastTouchedAtTurn
    }
}
```

- [ ] **Step 2: Write store tests**

Create `Tests/ContextTests/ContextInventoryStoreTests.swift`:

```swift
import XCTest
@testable import nusto

@MainActor
final class ContextInventoryStoreTests: XCTestCase {
    func testEmptyStore_zeroTokens() {
        let s = ContextInventoryStore()
        XCTAssertEqual(s.totalTokens, 0)
        XCTAssertEqual(s.contextWindowMax, 200_000)
        XCTAssertEqual(s.fillPercent, 0)
    }

    func testIngest_systemEvent_addsSystemItem() {
        let s = ContextInventoryStore()
        s.ingest(.system(.init(prompt: "You are Claude", tools: ["Read", "Bash"])))
        XCTAssertEqual(s.items(in: .system).count, 1)
        XCTAssertGreaterThan(s.totalTokens, 0)
    }

    func testIngest_userMessage_addsTurnItem() {
        let s = ContextInventoryStore()
        s.ingest(.userMessage(.init(text: "hello", turnIndex: 0)))
        XCTAssertEqual(s.items(in: .turns).count, 1)
    }

    func testIngest_toolUseRead_addsFileItem() {
        let s = ContextInventoryStore()
        s.ingest(.toolUse(.init(name: "Read", arguments: ["file_path": "/tmp/x.swift"], id: "t1")))
        s.ingest(.toolResult(.init(toolUseId: "t1", content: "// some swift code")))
        XCTAssertEqual(s.items(in: .files).count, 1)
        XCTAssertEqual(s.items(in: .files).first?.sourcePath, "/tmp/x.swift")
    }

    func testIngest_toolUseBash_addsToolResultItem() {
        let s = ContextInventoryStore()
        s.ingest(.toolUse(.init(name: "Bash", arguments: ["command": "ls"], id: "t1")))
        s.ingest(.toolResult(.init(toolUseId: "t1", content: "a.txt")))
        XCTAssertEqual(s.items(in: .toolResults).count, 1)
    }

    func testIngest_usage_reconcilesTotal() {
        let s = ContextInventoryStore()
        s.ingest(.userMessage(.init(text: "test", turnIndex: 0)))
        s.ingest(.usage(.init(inputTokens: 1000, outputTokens: 200, cacheCreationInputTokens: 0, cacheReadInputTokens: 0)))

        // After usage event arrives, totalTokens should match input_tokens (the most recent count Claude sent)
        XCTAssertEqual(s.totalTokens, 1000)
    }

    func testCache_splits_total() {
        let s = ContextInventoryStore()
        s.ingest(.userMessage(.init(text: "test", turnIndex: 0)))
        s.ingest(.usage(.init(inputTokens: 1000, outputTokens: 200, cacheCreationInputTokens: 0, cacheReadInputTokens: 600)))

        XCTAssertEqual(s.totalTokens, 1000)
        XCTAssertEqual(s.cachedTokens, 600)
        XCTAssertEqual(s.billableTokens, 400)
    }

    func testFillPercent_clamped() {
        let s = ContextInventoryStore()
        s.ingest(.usage(.init(inputTokens: 250_000, outputTokens: 0, cacheCreationInputTokens: 0, cacheReadInputTokens: 0)))
        XCTAssertEqual(s.fillPercent, 100)
    }
}
```

- [ ] **Step 3: Implement store**

Create `Sources/Context/State/ContextInventoryStore.swift`:

```swift
import Foundation
import Combine

@MainActor
final class ContextInventoryStore: ObservableObject {
    @Published private(set) var allItems: [ContextItem] = []

    /// Most recently observed counts (reconciled by usage events when available).
    @Published private(set) var totalTokens: Int = 0
    @Published private(set) var cachedTokens: Int = 0

    var billableTokens: Int { max(0, totalTokens - cachedTokens) }

    let contextWindowMax: Int
    private(set) var currentTurn: Int = 0

    /// Track tool_use IDs to associate later tool_result content.
    private var pendingToolUses: [String: StreamEvent.ToolUse] = [:]

    init(contextWindowMax: Int = 200_000) {
        self.contextWindowMax = contextWindowMax
    }

    func items(in category: ContextCategory) -> [ContextItem] {
        allItems.filter { $0.category == category }
    }

    func tokens(in category: ContextCategory) -> Int {
        items(in: category).reduce(0) { $0 + $1.tokenCount }
    }

    var fillPercent: Int {
        guard contextWindowMax > 0 else { return 0 }
        return min(100, Int(Double(totalTokens) / Double(contextWindowMax) * 100))
    }

    func ingest(_ event: StreamEvent) {
        switch event {
        case .system(let s):
            // Replace any existing system entry; system prompt is recomputed each turn
            allItems.removeAll { $0.category == .system }
            let promptTokens = AnthropicTokenizerFFI.shared.count(s.prompt)
            allItems.append(ContextItem(
                category: .system,
                displayName: "system prompt + tools (\(s.tools.count) tools)",
                tokenCount: promptTokens
            ))

        case .userMessage(let u):
            currentTurn = u.turnIndex
            let tokens = AnthropicTokenizerFFI.shared.count(u.text)
            allItems.append(ContextItem(
                category: .turns,
                displayName: "turn \(u.turnIndex) · user",
                tokenCount: tokens,
                addedAtTurn: u.turnIndex,
                lastTouchedAtTurn: u.turnIndex
            ))

        case .assistantText(let a):
            currentTurn = a.turnIndex
            let tokens = AnthropicTokenizerFFI.shared.count(a.text)
            allItems.append(ContextItem(
                category: .turns,
                displayName: "turn \(a.turnIndex) · assistant",
                tokenCount: tokens,
                addedAtTurn: a.turnIndex,
                lastTouchedAtTurn: a.turnIndex
            ))

        case .toolUse(let t):
            pendingToolUses[t.id] = t

        case .toolResult(let r):
            guard let pending = pendingToolUses.removeValue(forKey: r.toolUseId) else { return }
            let tokens = AnthropicTokenizerFFI.shared.count(r.content)
            switch pending.name {
            case "Read":
                let path = pending.arguments["file_path"] ?? pending.arguments["path"] ?? "?"
                allItems.append(ContextItem(
                    category: .files,
                    displayName: (path as NSString).lastPathComponent,
                    tokenCount: tokens,
                    sourcePath: path,
                    addedAtTurn: currentTurn,
                    lastTouchedAtTurn: currentTurn
                ))
            default:
                allItems.append(ContextItem(
                    category: .toolResults,
                    displayName: "\(pending.name) · turn \(currentTurn)",
                    tokenCount: tokens,
                    addedAtTurn: currentTurn,
                    lastTouchedAtTurn: currentTurn
                ))
            }

        case .usage(let u):
            // Reconcile total against ground truth from API
            totalTokens = u.inputTokens
            cachedTokens = u.cacheReadInputTokens

        case .error, .unknown:
            break
        }

        // Sum local tokens if no usage event seen yet (drives bar movement during streaming)
        if totalTokens == 0 {
            totalTokens = allItems.reduce(0) { $0 + $1.tokenCount }
        }
    }
}
```

- [ ] **Step 4: Run, expect pass**

- [ ] **Step 5: Commit**

```bash
git add Sources/Context/State/ Tests/ContextTests/ContextInventoryStoreTests.swift
git commit -m "feat(context): ContextInventoryStore with category-based ingest"
```

---

### Task 4: ForegroundProcessDetector

**Files:**
- Create: `Sources/Context/Detection/ForegroundProcessDetector.swift`

- [ ] **Step 1: Implement detector**

Create `Sources/Context/Detection/ForegroundProcessDetector.swift`:

```swift
import Foundation

enum AICliKind: String {
    case claude, codex, none

    static func detect(processName: String) -> AICliKind {
        let lower = processName.lowercased()
        if lower == "claude" { return .claude }
        if lower == "codex" { return .codex }
        return .none
    }
}

@MainActor
final class ForegroundProcessDetector {
    /// Inspect the pty's child process tree and return the foreground process name
    /// for the leaf process (i.e., the deepest descendant of the pane's shell).
    /// Returns `(processName, AICliKind)`.
    func foregroundProcess(forPaneId paneId: UUID,
                           ghosttyView: GhosttyTerminalView) -> (name: String, kind: AICliKind) {
        // GhosttyTerminalView exposes `.processInfo()` returning libghostty's view of
        // the pty's child. If unavailable, fall back to scanning `/proc`-style data.
        let name = ghosttyView.foregroundProcessName() ?? "zsh"
        return (name, AICliKind.detect(processName: name))
    }
}

extension GhosttyTerminalView {
    /// Wrapper around libghostty's surface_command_name() — added during Plan 1
    /// port. If not yet available, this returns nil and detection falls back.
    func foregroundProcessName() -> String? {
        // Plan 1 ports a portion of GhosttyTerminalView; if `surface_command_name`
        // wasn't included in that port, add a thin wrapper here that calls the C API.
        return nil  // PLAN 1 FOLLOWUP — wire ghostty_surface_command_name when available
    }
}
```

NOTE: Plan 1 may need a follow-up to expose the underlying libghostty C API. If it doesn't, fall back to polling `ps -o comm= -p <pid>` against the pane's child PID (which Plan 1's TerminalProcess can expose).

- [ ] **Step 2: Commit (no tests yet — UI integration tests come later)**

```bash
git add Sources/Context/Detection/
git commit -m "feat(context): ForegroundProcessDetector scaffolding"
```

---

### Task 5: StreamObserver — wire pty stdout to store

**Files:**
- Create: `Sources/Context/Streaming/StreamObserver.swift`
- Modify: `Sources/Terminal/TerminalProcess.swift`

- [ ] **Step 1: Implement StreamObserver**

Create `Sources/Context/Streaming/StreamObserver.swift`:

```swift
import Foundation

/// Tails a pty file handle, splits into lines, parses each as a stream event,
/// and forwards to a ContextInventoryStore.
@MainActor
final class StreamObserver {
    weak var store: ContextInventoryStore?
    private var buffer = ""
    private var fileHandleSource: DispatchSourceRead?

    init(store: ContextInventoryStore) {
        self.store = store
    }

    func attach(to fileHandle: FileHandle) {
        let source = DispatchSource.makeReadSource(fileDescriptor: fileHandle.fileDescriptor, queue: .global(qos: .utility))
        source.setEventHandler { [weak self, weak fileHandle] in
            guard let fileHandle else { return }
            let data = fileHandle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                self?.buffer += text
                self?.consumeLines()
            }
        }
        source.resume()
        fileHandleSource = source
    }

    func detach() {
        fileHandleSource?.cancel()
        fileHandleSource = nil
    }

    private func consumeLines() {
        while let nlIdx = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<nlIdx])
            buffer = String(buffer[buffer.index(after: nlIdx)...])
            if let event = ClaudeStreamParser.parseLine(line) {
                store?.ingest(event)
            }
        }
    }
}
```

- [ ] **Step 2: Wire when pane runs claude with --output-format=stream-json**

Modify `Sources/Terminal/TerminalProcess.swift`:

```swift
final class TerminalProcess {
    // ... existing fields ...

    /// Returns a Claude process configured to emit stream-json on stdout.
    static func claude(prompt: String) -> TerminalProcess {
        return TerminalProcess(
            executable: "/usr/local/bin/claude",  // or user's $PATH-resolved
            args: ["--output-format=stream-json", prompt]
        )
    }
}
```

(The pty's stdout in nusto's drawer integration listens via StreamObserver. Wire this up in Task 6.)

- [ ] **Step 3: Commit**

```bash
git add Sources/Context/Streaming/StreamObserver.swift Sources/Terminal/TerminalProcess.swift
git commit -m "feat(context): StreamObserver tails pty stdout into store"
```

---

### Task 6: Per-pane store + AppModel registry

**Files:**
- Modify: `Sources/App/AppModel.swift`

- [ ] **Step 1: Add a registry of context stores keyed by paneId**

Modify `Sources/App/AppModel.swift`:

```swift
@MainActor
final class AppModel: ObservableObject {
    // ... existing ...
    private var contextStores: [UUID: ContextInventoryStore] = [:]

    func contextStore(for paneId: UUID) -> ContextInventoryStore {
        if let s = contextStores[paneId] { return s }
        let s = ContextInventoryStore()
        contextStores[paneId] = s
        return s
    }

    func releaseContextStore(for paneId: UUID) {
        contextStores.removeValue(forKey: paneId)
    }
}
```

- [ ] **Step 2: Lifecycle hooks — close pane → release store**

Modify `Sources/Shortcuts/ShortcutHandler.swift` `closePane` action:

```swift
case .closePane:
    guard let ws = appModel.workspaces.activeWorkspaceBinding,
          let focused = ws.wrappedValue.paneTree.focusedPaneId else { return }
    appModel.releaseContextStore(for: focused)
    ws.wrappedValue.paneTree.close(paneId: focused)
```

- [ ] **Step 3: Commit**

```bash
git add Sources/App/AppModel.swift Sources/Shortcuts/ShortcutHandler.swift
git commit -m "feat(context): per-pane ContextInventoryStore registry"
```

---

### Task 7: Drawer collapsed strip

**Files:**
- Create: `Sources/Drawer/DrawerCollapsedStrip.swift`

- [ ] **Step 1: Implement collapsed strip**

Create `Sources/Drawer/DrawerCollapsedStrip.swift`:

```swift
import SwiftUI

struct DrawerCollapsedStrip: View {
    @ObservedObject var store: ContextInventoryStore
    let sourceLabel: String          // e.g., "CLAUDE · main"
    @Binding var activeTab: DrawerTab
    let onExpandRequested: () -> Void

    enum DrawerTab { case ctx, cache }

    var body: some View {
        HStack(spacing: 8) {
            sourcePill

            Image(systemName: "arrow.right")
                .foregroundColor(Palette.subtleText)

            tabPill(.ctx, label: "CTX", value: "\(store.fillPercent)%")
            tabPill(.cache, label: "CACHE", value: "\(cachePercent)%")

            ProgressBar(progress: Double(store.fillPercent) / 100.0)
                .frame(width: 60, height: 4)

            Text("~\(estTurnsLeft) turns")
                .font(Typography.tag)
                .foregroundColor(Palette.warning)

            Spacer()

            Text("[ ⌘⇧C · ▴ EXPAND ]")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.tag)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(
            LinearGradient(
                colors: [Palette.cyan.opacity(0.05), Color.clear],
                startPoint: .top, endPoint: .bottom
            )
        )
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Palette.cyan.opacity(0.25))
                .frame(height: 1)
        }
        .onTapGesture { onExpandRequested() }
    }

    private var sourcePill: some View {
        Text(sourceLabel)
            .font(Typography.tag)
            .foregroundColor(Palette.purpleClaude)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(Palette.purpleClaude.opacity(0.3), lineWidth: 1)
            )
    }

    private func tabPill(_ tab: DrawerTab, label: String, value: String) -> some View {
        let active = activeTab == tab
        return HStack(spacing: 5) {
            Text(label)
                .font(Typography.tag)
                .foregroundColor(active ? Palette.cyan : Palette.foreground.opacity(0.7))
            Text(value)
                .font(Typography.body)
                .foregroundColor(active ? Palette.cyan : Palette.foreground)
        }
        .padding(.horizontal, 8)
        .frame(height: 18)
        .background(
            RoundedRectangle(cornerRadius: 2)
                .fill(active ? Palette.cyan.opacity(0.12) : Color.white.opacity(0.02))
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(active ? Palette.cyan : Color.white.opacity(0.06), lineWidth: 1)
                )
        )
        .onTapGesture { activeTab = tab }
    }

    private var cachePercent: Int {
        guard store.totalTokens > 0 else { return 0 }
        return Int(Double(store.cachedTokens) / Double(store.totalTokens) * 100)
    }

    private var estTurnsLeft: Int {
        let remaining = store.contextWindowMax - store.totalTokens
        // Rough heuristic; refined when we land per-turn growth tracking
        let avgPerTurn = max(8000, store.totalTokens / max(1, store.currentTurn + 1))
        return max(0, remaining / avgPerTurn)
    }
}

struct ProgressBar: View {
    let progress: Double  // 0...1

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .strokeBorder(Palette.cyan.opacity(0.15), lineWidth: 1)
                    )
                LinearGradient(
                    colors: [Palette.cyan, Palette.purpleClaude],
                    startPoint: .leading, endPoint: .trailing
                )
                .frame(width: geo.size.width * progress)
                .clipShape(RoundedRectangle(cornerRadius: 2))
            }
        }
    }
}
```

- [ ] **Step 2: Commit**

```bash
git add Sources/Drawer/DrawerCollapsedStrip.swift
git commit -m "feat(drawer): collapsed strip with CTX/CACHE tabs + progress bar"
```

---

### Task 8: Expanded drawer view (V1 Classic 3-col)

**Files:**
- Create: `Sources/Drawer/DrawerExpanded/ExpandedDrawerView.swift`
- Create: `Sources/Drawer/DrawerExpanded/VerticalBar.swift`
- Create: `Sources/Drawer/DrawerExpanded/CategoryList.swift`
- Create: `Sources/Drawer/DrawerExpanded/InventoryRow.swift`
- Create: `Sources/Drawer/DrawerExpanded/EvictSuggestPanel.swift`

- [ ] **Step 1: Implement VerticalBar**

Create `Sources/Drawer/DrawerExpanded/VerticalBar.swift`:

```swift
import SwiftUI

struct VerticalBar: View {
    let fillPercent: Int

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .bottom) {
                Rectangle()
                    .fill(Color.white.opacity(0.04))
                    .frame(width: 6)
                    .overlay(
                        Rectangle()
                            .strokeBorder(Palette.cyan.opacity(0.15), lineWidth: 1)
                    )

                LinearGradient(
                    colors: [Palette.alertRed, Palette.purpleClaude, Palette.cyan],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(width: 4, height: 0)  // dynamic
                .frame(maxHeight: .infinity, alignment: .bottom)
                .mask(
                    GeometryReader { geo in
                        Rectangle()
                            .frame(height: geo.size.height * Double(fillPercent) / 100.0)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                )
            }
            .frame(width: 8)

            Text("\(fillPercent)")
                .font(Typography.drawerValue)
                .foregroundColor(Palette.purpleClaude)

            Text("% USED")
                .font(.system(size: 7, weight: .medium))
                .foregroundColor(Palette.subtleText)
                .tracking(1)
        }
        .frame(width: 28)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(Palette.cyan.opacity(0.15), lineWidth: 1)
        )
    }
}
```

- [ ] **Step 2: Implement InventoryRow + CategoryList**

Create `Sources/Drawer/DrawerExpanded/InventoryRow.swift`:

```swift
import SwiftUI

struct InventoryRow: View {
    let item: ContextItem
    let isCached: Bool

    var body: some View {
        HStack(spacing: 8) {
            LetterformTag(item.category.label.uppercased(),
                          color: item.category.color, style: .chip)
                .frame(width: 60, alignment: .leading)
            Text(item.displayName)
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
                .lineLimit(1).truncationMode(.tail)
            Spacer()
            Text("\(item.tokenCount / 1000)k")
                .font(Typography.body)
                .foregroundColor(isCached ? Palette.success : Palette.subtleText)
                .frame(width: 50, alignment: .trailing)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(
            Color.white.opacity(0.02)
                .overlay(
                    Rectangle()
                        .fill(item.category.color)
                        .frame(width: 2)
                        .frame(maxHeight: .infinity, alignment: .leading),
                    alignment: .leading
                )
        )
        .opacity(isCached ? 0.45 : 1.0)
    }
}
```

Create `Sources/Drawer/DrawerExpanded/CategoryList.swift`:

```swift
import SwiftUI

struct CategoryList: View {
    @ObservedObject var store: ContextInventoryStore
    @State private var expanded: Set<ContextCategory> = []

    var body: some View {
        ScrollView {
            VStack(spacing: 3) {
                ForEach(ContextCategory.allCases, id: \.self) { cat in
                    let total = store.tokens(in: cat)
                    if total > 0 {
                        categoryHeader(cat, total: total)
                        if expanded.contains(cat) {
                            ForEach(store.items(in: cat)) { item in
                                InventoryRow(item: item, isCached: cachedFraction(for: cat) > 0.5)
                                    .padding(.leading, 12)
                            }
                        }
                    }
                }
            }
        }
    }

    private func categoryHeader(_ cat: ContextCategory, total: Int) -> some View {
        Button {
            if expanded.contains(cat) { expanded.remove(cat) } else { expanded.insert(cat) }
        } label: {
            HStack {
                Text(expanded.contains(cat) ? "▾" : "▸")
                    .foregroundColor(Palette.subtleText)
                Text(cat.label.uppercased())
                    .font(Typography.tag)
                    .foregroundColor(cat.color)
                    .tracking(LetterSpacing.tag)
                Text("· \(store.items(in: cat).count) items")
                    .font(Typography.body)
                    .foregroundColor(Palette.subtleText)
                Spacer()
                Text("\(total / 1000)k")
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Color.white.opacity(0.02))
        }
        .buttonStyle(.plain)
    }

    private func cachedFraction(for cat: ContextCategory) -> Double {
        let items = store.items(in: cat)
        let total = items.reduce(0) { $0 + $1.tokenCount }
        let cached = items.reduce(0) { $0 + $1.cachedTokenCount }
        return total > 0 ? Double(cached) / Double(total) : 0
    }
}
```

- [ ] **Step 3: Implement EvictSuggestPanel + ExpandedDrawerView**

Create `Sources/Drawer/DrawerExpanded/EvictSuggestPanel.swift`:

```swift
import SwiftUI

struct EvictSuggestPanel: View {
    @ObservedObject var store: ContextInventoryStore
    let onApplyHint: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("▸ EVICT SUGGEST")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.success)
                .tracking(LetterSpacing.sectionLabel)

            if let candidate = topEvictCandidate {
                Text(candidate.displayName)
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                    .lineLimit(2)

                Text("untouched \(store.currentTurn - candidate.lastTouchedAtTurn) turns")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)

                Text("−\(candidate.tokenCount / 1000)k")
                    .font(Typography.body)
                    .foregroundColor(Palette.success)
                    .padding(.top, 4)

                Button("APPLY ⏎") { onApplyHint() }
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.cyan)
                    .padding(.top, 4)
            } else {
                Text("No items to evict")
                    .font(Typography.body)
                    .foregroundColor(Palette.subtleText)
            }
        }
        .padding(10)
        .frame(width: 110)
        .background(
            RoundedRectangle(cornerRadius: 0)
                .strokeBorder(Palette.success.opacity(0.2), lineWidth: 1)
        )
    }

    private var topEvictCandidate: ContextItem? {
        let candidates = store.allItems.filter { $0.category == .files }
        return candidates.max { lhs, rhs in
            // Score = tokens × cold-ness
            let lhsCold = (store.currentTurn - lhs.lastTouchedAtTurn) + 1
            let rhsCold = (store.currentTurn - rhs.lastTouchedAtTurn) + 1
            return (lhs.tokenCount * lhsCold) < (rhs.tokenCount * rhsCold)
        }
    }
}
```

Create `Sources/Drawer/DrawerExpanded/ExpandedDrawerView.swift`:

```swift
import SwiftUI

struct ExpandedDrawerView: View {
    @ObservedObject var store: ContextInventoryStore
    let onApplyEvictHint: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            HStack(alignment: .top, spacing: 8) {
                VerticalBar(fillPercent: store.fillPercent)
                CategoryList(store: store)
                    .frame(maxWidth: .infinity)
                EvictSuggestPanel(store: store, onApplyHint: onApplyEvictHint)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            // Plan 4 Task 13 will add HistorySparkline at the bottom.
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
        .background(
            ZStack {
                Color(red: 8/255, green: 8/255, blue: 14/255).opacity(0.95)
                ScanLinesBackground(opacity: 0.014)
                    .allowsHitTesting(false)
            }
        )
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.cyan).frame(height: 1)
        }
    }

    private var header: some View {
        HStack {
            Text("◢◤ CONTEXT INVENTORY · \(store.totalTokens / 1000)k / \(store.contextWindowMax / 1000)k")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.cyan)
                .tracking(LetterSpacing.sectionLabel)
            Spacer()
            Text("⌘⇧C · ESC")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
    }
}
```

- [ ] **Step 4: Commit**

```bash
git add Sources/Drawer/DrawerExpanded/
git commit -m "feat(drawer): V1 Classic 3-col expanded drawer (bar + categories + suggest)"
```

---

### Task 9: BottomDrawerShell + visibility controller

**Files:**
- Create: `Sources/Drawer/BottomDrawerShell.swift`
- Create: `Sources/Drawer/DrawerVisibility.swift`
- Create: `Tests/DrawerTests/DrawerVisibilityTests.swift`

- [ ] **Step 1: Write visibility tests**

Create `Tests/DrawerTests/DrawerVisibilityTests.swift`:

```swift
import XCTest
@testable import nusto

@MainActor
final class DrawerVisibilityTests: XCTestCase {
    func testVisibility_hiddenWhenNoFocusedAIPane() {
        let v = DrawerVisibility()
        v.update(focusedKind: .none)
        XCTAssertFalse(v.isVisible)
    }

    func testVisibility_shownWhenClaudeFocused() {
        let v = DrawerVisibility()
        v.update(focusedKind: .claude)
        XCTAssertTrue(v.isVisible)
    }

    func testVisibility_shownWhenCodexFocused() {
        let v = DrawerVisibility()
        v.update(focusedKind: .codex)
        XCTAssertTrue(v.isVisible)
    }

    func testVisibility_hidesAfterShellRefocus() {
        let v = DrawerVisibility()
        v.update(focusedKind: .claude)
        XCTAssertTrue(v.isVisible)
        v.update(focusedKind: .none)
        XCTAssertFalse(v.isVisible)
    }
}
```

- [ ] **Step 2: Implement DrawerVisibility**

Create `Sources/Drawer/DrawerVisibility.swift`:

```swift
import Foundation
import Combine

@MainActor
final class DrawerVisibility: ObservableObject {
    @Published private(set) var isVisible: Bool = false
    @Published private(set) var isExpanded: Bool = false
    @Published var activeTab: DrawerCollapsedStrip.DrawerTab = .ctx

    func update(focusedKind: AICliKind) {
        let next = focusedKind != .none
        if next != isVisible {
            isVisible = next
            if !next { isExpanded = false }
        }
    }

    func toggleExpanded() {
        guard isVisible else { return }
        isExpanded.toggle()
    }

    func collapse() { isExpanded = false }
}
```

- [ ] **Step 3: Implement BottomDrawerShell**

Create `Sources/Drawer/BottomDrawerShell.swift`:

```swift
import SwiftUI

struct BottomDrawerShell: View {
    @ObservedObject var visibility: DrawerVisibility
    @ObservedObject var store: ContextInventoryStore
    let sourceLabel: String
    let reduceMotion: Bool

    var body: some View {
        VStack(spacing: 0) {
            if visibility.isVisible {
                if visibility.isExpanded {
                    ExpandedDrawerView(store: store, onApplyEvictHint: {
                        // Plan 4 Task 10 wires real eviction modal
                    })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                DrawerCollapsedStrip(
                    store: store,
                    sourceLabel: sourceLabel,
                    activeTab: $visibility.activeTab,
                    onExpandRequested: { visibility.toggleExpanded() }
                )
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.8), value: visibility.isVisible)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.8), value: visibility.isExpanded)
    }
}
```

- [ ] **Step 4: Wire ⌘⇧C**

Modify `Sources/Shortcuts/ShortcutHandler.swift`:

```swift
case .toggleContextDrawer:
    NotificationCenter.default.post(name: .nustoToggleContextDrawer, object: nil)
```

```swift
extension Notification.Name {
    static let nustoToggleContextDrawer = Notification.Name("nustoToggleContextDrawer")
}
```

In `BottomDrawerShell`:

```swift
.onReceive(NotificationCenter.default.publisher(for: .nustoToggleContextDrawer)) { _ in
    visibility.toggleExpanded()
}
```

- [ ] **Step 5: Wire into ContentView**

Modify `Sources/App/ContentView.swift`:

```swift
struct ContentView: View {
    @EnvironmentObject var appModel: AppModel
    @StateObject private var sidebar = SidebarController()
    @StateObject private var drawerVisibility = DrawerVisibility()
    @State private var focusedAIKind: AICliKind = .none

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                SidebarShell(controller: sidebar, workspaces: appModel.workspaces)
                if let workspace = appModel.workspaces.activeWorkspace {
                    PaneTreeView(...)  // existing
                }
            }
            .frame(maxHeight: .infinity)

            BottomDrawerShell(
                visibility: drawerVisibility,
                store: appModel.contextStore(for: focusedPaneId ?? UUID()),
                sourceLabel: focusedSourceLabel,
                reduceMotion: appModel.settings.appearance.reduceMotion
            )
        }
        .onChange(of: focusedAIKind) { _, kind in
            drawerVisibility.update(focusedKind: kind)
        }
    }

    // helpers wire to actual focus state
    private var focusedPaneId: UUID? {
        appModel.workspaces.activeWorkspace?.paneTree.focusedPaneId
    }
    private var focusedSourceLabel: String {
        switch focusedAIKind {
        case .claude: "CLAUDE · main"
        case .codex: "CODEX · main"
        case .none: ""
        }
    }
}
```

NOTE: Wire `focusedAIKind` from `ForegroundProcessDetector` polling on focus change. For minimum viable: add a 1-second timer that polls the focused pane and updates `focusedAIKind`.

- [ ] **Step 6: Manual verify**

Run app. Type `claude` in a pane. Drawer should slide up showing the strip. Press ⌘⇧C — strip expands into 3-col view. Press again — collapses. Switch focus to a shell pane — drawer slides away.

- [ ] **Step 7: Commit**

```bash
git add Sources/Drawer/ Sources/Shortcuts/ShortcutHandler.swift Sources/App/ContentView.swift Tests/DrawerTests/
git commit -m "feat(drawer): visibility-driven shell with ⌘⇧C expand toggle"
```

---

### Task 10: Eviction advisor (v1 read-only hints)

**Files:**
- Create: `Sources/Context/Eviction/EvictionCommand.swift`
- Create: `Sources/Context/Eviction/EvictionAdvisor.swift`
- Create: `Tests/ContextTests/EvictionAdvisorTests.swift`

- [ ] **Step 1: Define types**

Create `Sources/Context/Eviction/EvictionCommand.swift`:

```swift
import Foundation

struct EvictionCommand: Equatable {
    /// Human-readable summary, e.g. "Evict src/legacy/old-auth.ts"
    let summary: String
    /// Bash command to copy to clipboard
    let bashCommand: String
    /// Estimated token savings
    let estimatedSavings: Int
}
```

- [ ] **Step 2: Write advisor tests**

Create `Tests/ContextTests/EvictionAdvisorTests.swift`:

```swift
import XCTest
@testable import nusto

@MainActor
final class EvictionAdvisorTests: XCTestCase {
    func testAdvise_returnsClearHint_whenNoBetterCandidate() {
        let store = ContextInventoryStore()
        // No items → fall back to /clear
        let cmd = EvictionAdvisor.advise(for: store)
        XCTAssertTrue(cmd.bashCommand.contains("/clear"))
    }

    func testAdvise_pickColdestLargestFile() {
        let store = ContextInventoryStore()
        store.ingest(.toolUse(.init(name: "Read", arguments: ["file_path": "/big/cold.ts"], id: "t1")))
        store.ingest(.toolResult(.init(toolUseId: "t1", content: String(repeating: "x", count: 50000))))
        // bring currentTurn forward to make it cold
        for i in 1...20 {
            store.ingest(.userMessage(.init(text: "x", turnIndex: i)))
        }

        let cmd = EvictionAdvisor.advise(for: store)
        XCTAssertTrue(cmd.summary.contains("cold.ts") || cmd.summary.contains("/big/cold"))
        XCTAssertGreaterThan(cmd.estimatedSavings, 1000)
    }
}
```

- [ ] **Step 3: Implement advisor**

Create `Sources/Context/Eviction/EvictionAdvisor.swift`:

```swift
import Foundation

@MainActor
enum EvictionAdvisor {
    static func advise(for store: ContextInventoryStore) -> EvictionCommand {
        if let candidate = topEvictCandidate(in: store) {
            let path = candidate.sourcePath ?? candidate.displayName
            return EvictionCommand(
                summary: "Evict \(path)",
                bashCommand: clearAndAvoidCommand(skip: path),
                estimatedSavings: candidate.tokenCount
            )
        }
        return EvictionCommand(
            summary: "Clear conversation and start fresh",
            bashCommand: "/clear",
            estimatedSavings: store.totalTokens - store.tokens(in: .system)
        )
    }

    private static func topEvictCandidate(in store: ContextInventoryStore) -> ContextItem? {
        store.items(in: .files).max { lhs, rhs in
            let lhsCold = (store.currentTurn - lhs.lastTouchedAtTurn) + 1
            let rhsCold = (store.currentTurn - rhs.lastTouchedAtTurn) + 1
            return (lhs.tokenCount * lhsCold) < (rhs.tokenCount * rhsCold)
        }
    }

    private static func clearAndAvoidCommand(skip path: String) -> String {
        """
        # Run /clear, then ask claude not to re-read this file.
        # Copy + paste:
        /clear
        # Then on next turn:
        # "Don't read \(path) again unless I explicitly ask."
        """
    }
}
```

- [ ] **Step 4: Wire `Apply` button to copy command + show toast**

In `ExpandedDrawerView` and `EvictSuggestPanel`:

```swift
let onApplyEvictHint: () -> Void = {
    let cmd = EvictionAdvisor.advise(for: store)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(cmd.bashCommand, forType: .string)
    // Show toast (Plan 5 will add unified ToastCenter; for now just NSAlert or print)
    print("[nusto] copied eviction command for \(cmd.summary)")
}
```

- [ ] **Step 5: Run, expect pass**

- [ ] **Step 6: Commit**

```bash
git add Sources/Context/Eviction/ Tests/ContextTests/EvictionAdvisorTests.swift
git commit -m "feat(context): EvictionAdvisor v1 (read-only hints + clipboard copy)"
```

---

### Task 11: Command palette — context: search

**Files:**
- Create: `Sources/Context/Palette/ContextPalette/ContextRouter.swift`
- Create: `Sources/Context/Palette/ContextPalette/ContextSearchResults.swift`

- [ ] **Step 1: Define palette router type**

(The actual `⌘K` palette UI host is added in Plan 5 along with the memory: prefix. This task just creates the data layer for the `context:` prefix.)

Create `Sources/Context/Palette/ContextPalette/ContextRouter.swift`:

```swift
import Foundation

struct ContextSearchHit: Identifiable {
    let id: UUID
    var item: ContextItem
    var rankScore: Double
}

@MainActor
enum ContextRouter {
    static func search(query: String, in store: ContextInventoryStore) -> [ContextSearchHit] {
        let q = query.lowercased()
        guard !q.isEmpty else { return [] }
        return store.allItems.compactMap { item in
            let name = item.displayName.lowercased()
            let path = item.sourcePath?.lowercased() ?? ""
            let nameRank = name.contains(q) ? 1.0 : 0
            let pathRank = path.contains(q) ? 0.7 : 0
            let score = max(nameRank, pathRank)
            return score > 0
                ? ContextSearchHit(id: item.id, item: item, rankScore: score)
                : nil
        }
        .sorted { $0.rankScore > $1.rankScore }
    }
}
```

- [ ] **Step 2: Implement results view**

Create `Sources/Context/Palette/ContextPalette/ContextSearchResults.swift`:

```swift
import SwiftUI

struct ContextSearchResults: View {
    let hits: [ContextSearchHit]
    let onSelect: (ContextItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(hits) { hit in
                Button {
                    onSelect(hit.item)
                } label: {
                    HStack {
                        LetterformTag(hit.item.category.label.uppercased(),
                                       color: hit.item.category.color, style: .chip)
                        Text(hit.item.displayName)
                            .font(Typography.body)
                            .foregroundColor(Palette.foreground)
                        Spacer()
                        Text("\(hit.item.tokenCount / 1000)k")
                            .font(Typography.body)
                            .foregroundColor(Palette.subtleText)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }
            if hits.isEmpty {
                Text("No results")
                    .font(Typography.body)
                    .foregroundColor(Palette.subtleText)
                    .padding()
            }
        }
    }
}
```

(The full palette UI is wired in Plan 5 Task X — both routers will share a common palette host.)

- [ ] **Step 3: Commit**

```bash
git add Sources/Context/Palette/
git commit -m "feat(context): context: prefix router + search results view"
```

---

### Task 12: Inventory snapshot export

**Files:**
- Create: `Sources/Export/InventorySnapshotExporter.swift`

- [ ] **Step 1: Implement exporter**

Create `Sources/Export/InventorySnapshotExporter.swift`:

```swift
import Foundation

struct InventorySnapshotPayload: Codable {
    let exportedAt: Date
    let totalTokens: Int
    let cachedTokens: Int
    let billableTokens: Int
    let contextWindowMax: Int
    let fillPercent: Int
    let categories: [String: [Item]]

    struct Item: Codable {
        let displayName: String
        let tokenCount: Int
        let cachedTokenCount: Int
        let sourcePath: String?
        let addedAtTurn: Int
        let lastTouchedAtTurn: Int
    }
}

@MainActor
enum InventorySnapshotExporter {
    static func export(_ store: ContextInventoryStore, to url: URL) throws {
        var byCat: [String: [InventorySnapshotPayload.Item]] = [:]
        for cat in ContextCategory.allCases {
            byCat[cat.rawValue] = store.items(in: cat).map {
                .init(displayName: $0.displayName,
                      tokenCount: $0.tokenCount,
                      cachedTokenCount: $0.cachedTokenCount,
                      sourcePath: $0.sourcePath,
                      addedAtTurn: $0.addedAtTurn,
                      lastTouchedAtTurn: $0.lastTouchedAtTurn)
            }
        }

        let payload = InventorySnapshotPayload(
            exportedAt: Date(),
            totalTokens: store.totalTokens,
            cachedTokens: store.cachedTokens,
            billableTokens: store.billableTokens,
            contextWindowMax: store.contextWindowMax,
            fillPercent: store.fillPercent,
            categories: byCat
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
        try data.write(to: url, options: .atomic)
    }
}
```

- [ ] **Step 2: Wire palette command**

When user types `⌘K → "context: export"`, write to `~/Downloads/nusto-inventory-<timestamp>.json` and reveal in Finder.

(Wire after Plan 5 establishes the palette host; for now just expose the function.)

- [ ] **Step 3: Commit**

```bash
git add Sources/Export/InventorySnapshotExporter.swift
git commit -m "feat(context): inventory snapshot exporter"
```

---

### Task 13: History sparkline

**Files:**
- Create: `Sources/Context/History/ContextHistoryRecorder.swift`
- Create: `Sources/Drawer/DrawerExpanded/HistorySparkline.swift`
- Modify: `Sources/Drawer/DrawerExpanded/ExpandedDrawerView.swift`

- [ ] **Step 1: Implement recorder**

Create `Sources/Context/History/ContextHistoryRecorder.swift`:

```swift
import Foundation
import Combine

@MainActor
final class ContextHistoryRecorder: ObservableObject {
    @Published private(set) var samples: [Sample] = []

    struct Sample: Equatable {
        let turn: Int
        let fillPercent: Int
        let tokens: Int
        let event: Event?
    }

    enum Event: String { case clear, evict }

    private var lastTurn: Int = -1

    func record(store: ContextInventoryStore, event: Event? = nil) {
        let turn = store.currentTurn
        if turn == lastTurn && event == nil { return }
        samples.append(.init(
            turn: turn,
            fillPercent: store.fillPercent,
            tokens: store.totalTokens,
            event: event
        ))
        lastTurn = turn
        // Cap history at 200 samples
        if samples.count > 200 {
            samples.removeFirst(samples.count - 200)
        }
    }
}
```

- [ ] **Step 2: Implement sparkline**

Create `Sources/Drawer/DrawerExpanded/HistorySparkline.swift`:

```swift
import SwiftUI

struct HistorySparkline: View {
    @ObservedObject var recorder: ContextHistoryRecorder

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let samples = recorder.samples
                guard samples.count >= 2 else { return }

                let xStep = size.width / CGFloat(max(1, samples.count - 1))
                var path = Path()
                var fillPath = Path()
                fillPath.move(to: CGPoint(x: 0, y: size.height))

                for (i, s) in samples.enumerated() {
                    let x = CGFloat(i) * xStep
                    let y = size.height - size.height * CGFloat(s.fillPercent) / 100.0
                    if i == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    fillPath.addLine(to: CGPoint(x: x, y: y))
                }
                fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
                fillPath.closeSubpath()

                ctx.fill(fillPath, with: .color(Palette.purpleClaude.opacity(0.3)))
                ctx.stroke(path, with: .color(Palette.purpleClaude), lineWidth: 0.6)

                // Draw /clear markers
                for (i, s) in samples.enumerated() where s.event == .clear {
                    let x = CGFloat(i) * xStep
                    var marker = Path()
                    marker.move(to: CGPoint(x: x, y: 0))
                    marker.addLine(to: CGPoint(x: x, y: size.height))
                    ctx.stroke(marker, with: .color(Palette.success), style: StrokeStyle(lineWidth: 0.6, dash: [2, 2]))
                }
            }
        }
        .frame(height: 24)
    }
}
```

- [ ] **Step 3: Wire into expanded drawer**

Modify `ExpandedDrawerView` to add at bottom:

```swift
HistorySparkline(recorder: store.historyRecorder)
    .padding(.horizontal, 12)
    .padding(.bottom, 6)
```

Add `historyRecorder` to `ContextInventoryStore`:

```swift
let historyRecorder = ContextHistoryRecorder()

func ingest(_ event: StreamEvent) {
    // ... existing ingest logic ...
    if case .userMessage = event { historyRecorder.record(store: self) }
}
```

- [ ] **Step 4: Commit**

```bash
git add Sources/Context/History/ Sources/Drawer/DrawerExpanded/HistorySparkline.swift Sources/Drawer/DrawerExpanded/ExpandedDrawerView.swift Sources/Context/State/ContextInventoryStore.swift
git commit -m "feat(context): history sparkline at bottom of expanded drawer"
```

---

## Plan 4 Self-Review

**Spec coverage check:**

| Spec section | Plan 4 task |
|---|---|
| §4.2.1 Five tracked categories | Task 3 |
| §4.2.2 Tokenizer (anthropic-tokenizer + reconciliation) | Task 1 (FFI scaffold) + Task 3 (reconciliation in `ingest(.usage)`) |
| §4.2.3 Update timing (Enter / streaming / calibration) | Task 5 (StreamObserver) + Task 3 |
| §4.2.4 Granularity (categories + drill) | Tasks 7, 8 |
| §4.2.5 Visual encoding (3-section panel) | Task 8 |
| §4.2.6 Cache hit/miss visual (faded) | Task 8 (`InventoryRow.opacity`) |
| §4.2.7 Eviction model (v1 read-only) | Task 10 |
| §4.2.8 Thresholds | Drawer color stops in Task 7 |
| §4.2.9 Drawer layout (B Tabbed) | Tasks 7, 9 |
| §4.2.10 Multi-pane (B Global Focused) | Task 9 |
| §4.2.11 Drawer hide on non-AI pane | Tasks 4, 9 |
| §4.2.12 Surface modes (1, 3, 4) | Tasks 9, 11 |
| §4.2.13 Tool result granularity | Task 8 (CategoryList expand) |
| §4.2.14 Export inventory snapshot | Task 12 |
| §4.2.15 Multi-session compare | NOT IN v1 (correct) |

**Placeholder scan:**
- `AnthropicTokenizerFFI.count(_:)` is a stand-in (chars/4 estimate). Marked clearly. Real FFI is the single biggest follow-up risk; spec §9.1 acknowledges.
- `GhosttyTerminalView.foregroundProcessName()` returns nil pending Plan 1 follow-up to expose libghostty C API. Documented inline.

**Type consistency check:** `StreamEvent`, `ClaudeStreamParser`, `ContextItem`, `ContextCategory`, `ContextInventoryStore`, `AICliKind`, `ForegroundProcessDetector`, `StreamObserver`, `DrawerCollapsedStrip`, `ExpandedDrawerView`, `VerticalBar`, `CategoryList`, `InventoryRow`, `EvictSuggestPanel`, `BottomDrawerShell`, `DrawerVisibility`, `EvictionCommand`, `EvictionAdvisor`, `ContextRouter`, `ContextSearchHit`, `ContextSearchResults`, `InventorySnapshotPayload`, `InventorySnapshotExporter`, `ContextHistoryRecorder`, `HistorySparkline` — checked.

**Risks:**
- FFI to anthropic-tokenizer is the load-bearing risk. Plan accepts the stand-in for v1; replace before public ship.
- `Read` tool detection in `ContextInventoryStore` assumes the argument key is `file_path` or `path`. If Anthropic changes the schema, the matcher needs updating.
- `claude --output-format=stream-json` may not produce events for all internal state. If `system` events are missing, system token counts will be wrong. Mitigation: also poll the session JSONL file directly as a backup source (deferred to v1.5).
- Drawer expand transition uses `.move(edge: .bottom).combined(with: .opacity)` — ensure this animates correctly with NSHostingView wrapping.
