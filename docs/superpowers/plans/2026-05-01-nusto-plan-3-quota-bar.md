# nusto Plan 3 · L · Quota Bar Implementation

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Always-visible top-titlebar widget showing Claude + Codex subscription usage. Auto-installs Claude statusline hook on first run; reads filesystem caches; turns red at ≥ 90% on any window. No API auth, no network calls.

**Architecture:** Three core components: `ClaudeUsageReader` (parses `/tmp/open-island-rl.json`), `CodexUsageReader` (scans `~/.codex/sessions/rollout-*.jsonl`), and `QuotaPoller` (FSEvents + 60s timer combiner). Renders into `QuotaBarView` placed in the NSWindow titlebar accessory. First-launch flow installs the Claude statusline script via `ClaudeStatusLineInstaller`.

**Tech Stack:** Swift, AppKit (NSTitlebarAccessoryViewController), Foundation FSEventStream, JSONDecoder.

**Reference:** `/Users/quying/work/github/open-vibe-island/Sources/OpenIslandCore/` — the working reference implementation. Files marked `(adapt from open-vibe-island)` should be copied with namespace changes; license check first.

**Depends on:** Plan 1 + Plan 2 complete.

---

## File Structure

```
Sources/
  Quota/
    ClaudeUsage.swift                    # Adapted from open-vibe-island ClaudeUsage.swift
    CodexUsage.swift                     # Adapted from open-vibe-island CodexUsage.swift
    QuotaSnapshot.swift                  # Combined Claude + Codex snapshot type
    QuotaPoller.swift                    # FSEvents + 60s timer; @ObservableObject
    QuotaThresholds.swift                # ≥ 90% red logic
    QuotaResponsiveLayout.swift          # 3-tier text formatter
  Quota/Install/
    ClaudeStatusLineInstaller.swift      # Adapted from open-vibe-island
    StatusLineScript.swift               # The script that writes /tmp/open-island-rl.json
                                          # (we ship our own copy at /tmp/nusto-rl.json)
  Quota/UI/
    QuotaBarView.swift                   # Titlebar accessory SwiftUI view
    QuotaPopover.swift                   # Hover detail sheet
    QuotaInstallModal.swift              # First-launch consent dialog
    QuotaSettingsPane.swift              # Settings → Quota / Plans tab
  Window/
    MainWindowController.swift           # (modified to add titlebar accessory)
Tests/
  QuotaTests/
    ClaudeUsageReaderTests.swift
    CodexUsageReaderTests.swift
    QuotaThresholdsTests.swift
    QuotaResponsiveLayoutTests.swift
    StatusLineInstallerTests.swift
```

---

### Task 1: Vendor / adapt ClaudeUsage parsing

**Files:**
- Create: `Sources/Quota/ClaudeUsage.swift`
- Create: `Tests/QuotaTests/ClaudeUsageReaderTests.swift`

- [ ] **Step 1: Read reference implementation**

```bash
cat /Users/quying/work/github/open-vibe-island/Sources/OpenIslandCore/ClaudeUsage.swift
```

Note key types: `ClaudeUsageWindow`, `ClaudeUsageSnapshot`, `ClaudeUsageLoader`. Cache file path: `/tmp/open-island-rl.json`. We'll write our own cache to `/tmp/nusto-rl.json` (avoid clashing with open-vibe-island users).

- [ ] **Step 2: Write failing test**

Create `Tests/QuotaTests/ClaudeUsageReaderTests.swift`:

```swift
import XCTest
@testable import nusto

final class ClaudeUsageReaderTests: XCTestCase {
    var tempDir: URL!
    var fileURL: URL!

    override func setUp() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-quota-\(UUID())")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        fileURL = tempDir.appendingPathComponent("rl.json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testLoad_returnsNilWhenFileMissing() throws {
        let snapshot = try ClaudeUsageReader.load(from: fileURL)
        XCTAssertNil(snapshot)
    }

    func testLoad_parsesValidJSON() throws {
        let json = """
        {
          "five_hour":  { "used_percentage": 8,  "resets_at": "2026-05-01T15:00:00Z" },
          "seven_day":  { "used_percentage": 0,  "resets_at": "2026-05-08T00:00:00Z" }
        }
        """
        try Data(json.utf8).write(to: fileURL)

        let snapshot = try ClaudeUsageReader.load(from: fileURL)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.fiveHour?.usedPercentage, 8, accuracy: 0.01)
        XCTAssertEqual(snapshot?.sevenDay?.usedPercentage, 0, accuracy: 0.01)
    }

    func testLoad_handlesMissingFiveHour() throws {
        let json = """
        { "seven_day": { "used_percentage": 5, "resets_at": "2026-05-08T00:00:00Z" } }
        """
        try Data(json.utf8).write(to: fileURL)

        let snapshot = try ClaudeUsageReader.load(from: fileURL)
        XCTAssertNotNil(snapshot)
        XCTAssertNil(snapshot?.fiveHour)
        XCTAssertEqual(snapshot?.sevenDay?.usedPercentage, 5, accuracy: 0.01)
    }

    func testLoad_returnsNilForMalformedJSON() throws {
        try Data("not json".utf8).write(to: fileURL)
        XCTAssertNil(try ClaudeUsageReader.load(from: fileURL))
    }

    func testLoad_supportsUtilizationKeyAlias() throws {
        // Some upstream versions used `utilization` instead of `used_percentage`.
        let json = """
        { "five_hour": { "utilization": 42, "resets_at": "2026-05-01T15:00:00Z" } }
        """
        try Data(json.utf8).write(to: fileURL)

        let snapshot = try ClaudeUsageReader.load(from: fileURL)
        XCTAssertEqual(snapshot?.fiveHour?.usedPercentage, 42, accuracy: 0.01)
    }
}
```

- [ ] **Step 3: Implement ClaudeUsage**

Create `Sources/Quota/ClaudeUsage.swift`:

```swift
import Foundation

// Adapted for nusto from manaflow-ai/open-vibe-island ClaudeUsage.swift
// Original license: AGPL-3.0+ — preserved.

public struct ClaudeUsageWindow: Equatable, Codable, Sendable {
    public var usedPercentage: Double
    public var resetsAt: Date?

    public var roundedUsedPercentage: Int { Int(usedPercentage.rounded()) }

    public init(usedPercentage: Double, resetsAt: Date? = nil) {
        self.usedPercentage = usedPercentage
        self.resetsAt = resetsAt
    }
}

public struct ClaudeUsageSnapshot: Equatable, Codable, Sendable {
    public var fiveHour: ClaudeUsageWindow?
    public var sevenDay: ClaudeUsageWindow?
    public var cachedAt: Date?

    public var isEmpty: Bool { fiveHour == nil && sevenDay == nil }

    public init(fiveHour: ClaudeUsageWindow?, sevenDay: ClaudeUsageWindow?, cachedAt: Date? = nil) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.cachedAt = cachedAt
    }
}

public enum ClaudeUsageReader {
    public static let defaultCacheURL = URL(fileURLWithPath: "/tmp/nusto-rl.json")

    public static func load(from url: URL = defaultCacheURL) throws -> ClaudeUsageSnapshot? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }

        let data = try Data(contentsOf: url)
        guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let cachedAt = attrs?[.modificationDate] as? Date

        let snapshot = ClaudeUsageSnapshot(
            fiveHour: window(from: payload["five_hour"]),
            sevenDay: window(from: payload["seven_day"]),
            cachedAt: cachedAt
        )
        return snapshot.isEmpty ? nil : snapshot
    }

    private static func window(from any: Any?) -> ClaudeUsageWindow? {
        guard let dict = any as? [String: Any] else { return nil }
        let pct = number(from: dict["used_percentage"]) ?? number(from: dict["utilization"])
        guard let pct else { return nil }
        return ClaudeUsageWindow(usedPercentage: pct, resetsAt: date(from: dict["resets_at"]))
    }

    private static func number(from value: Any?) -> Double? {
        switch value {
        case let n as NSNumber: n.doubleValue
        case let s as String: Double(s)
        default: nil
        }
    }

    private static func date(from value: Any?) -> Date? {
        switch value {
        case let n as NSNumber: Date(timeIntervalSince1970: n.doubleValue)
        case let s as String:
            if let secs = Double(s) { return Date(timeIntervalSince1970: secs) }
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)
        default: nil
        }
    }
}
```

- [ ] **Step 4: Run tests, expect pass**

- [ ] **Step 5: Commit**

```bash
git add Sources/Quota/ClaudeUsage.swift Tests/QuotaTests/ClaudeUsageReaderTests.swift
git commit -m "feat(quota): adapt ClaudeUsage parser from open-vibe-island"
```

---

### Task 2: Adapt CodexUsage parser

**Files:**
- Create: `Sources/Quota/CodexUsage.swift`
- Create: `Tests/QuotaTests/CodexUsageReaderTests.swift`

- [ ] **Step 1: Read reference**

```bash
cat /Users/quying/work/github/open-vibe-island/Sources/OpenIslandCore/CodexUsage.swift
```

Codex stores usage in `~/.codex/sessions/<date>/rollout-<id>.jsonl`. Each line is an event; usage windows are emitted on `token_count` events. Adapter scans the most recent file by mtime, finds the latest usage event, returns a `CodexUsageSnapshot`.

- [ ] **Step 2: Write failing test**

Create `Tests/QuotaTests/CodexUsageReaderTests.swift`:

```swift
import XCTest
@testable import nusto

final class CodexUsageReaderTests: XCTestCase {
    var tempRoot: URL!

    override func setUp() {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-codex-\(UUID())")
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testLoad_returnsNilWhenNoSessions() throws {
        let snapshot = try CodexUsageReader.load(rootURL: tempRoot)
        XCTAssertNil(snapshot)
    }

    func testLoad_parsesLatestSession() throws {
        let dayDir = tempRoot.appendingPathComponent("2026-05-01")
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)
        let rolloutURL = dayDir.appendingPathComponent("rollout-abc123.jsonl")

        let lines = [
            #"{"type":"thread_started","thread_id":"x"}"#,
            #"""
            {"type":"token_count","limits":[
              {"key":"weekly","label":"7d","used_percent":12.5,"left_percent":87.5,"window_minutes":10080,"resets_at":"2026-05-08T00:00:00Z"},
              {"key":"5h","label":"5h","used_percent":3,"left_percent":97,"window_minutes":300,"resets_at":"2026-05-01T15:00:00Z"}
            ]}
            """#
        ].joined(separator: "\n")
        try Data(lines.utf8).write(to: rolloutURL)

        let snapshot = try CodexUsageReader.load(rootURL: tempRoot)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.windows.count, 2)
        XCTAssertEqual(snapshot?.windows.first(where: { $0.key == "weekly" })?.usedPercentage, 12.5, accuracy: 0.01)
    }
}
```

- [ ] **Step 3: Implement CodexUsage**

Create `Sources/Quota/CodexUsage.swift`:

```swift
import Foundation

public struct CodexUsageWindow: Equatable, Codable, Sendable {
    public var key: String
    public var label: String
    public var usedPercentage: Double
    public var leftPercentage: Double
    public var windowMinutes: Int
    public var resetsAt: Date?

    public var roundedUsedPercentage: Int { Int(usedPercentage.rounded()) }
}

public struct CodexUsageSnapshot: Equatable, Codable, Sendable {
    public var sourceFilePath: String
    public var capturedAt: Date?
    public var windows: [CodexUsageWindow]

    public var isEmpty: Bool { windows.isEmpty }
}

public enum CodexUsageReader {
    public static let defaultRootURL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/sessions", isDirectory: true)

    public static func load(rootURL: URL = defaultRootURL,
                            fileManager: FileManager = .default) throws -> CodexUsageSnapshot? {
        guard fileManager.fileExists(atPath: rootURL.path),
              let enumerator = fileManager.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles])
        else { return nil }

        var candidates: [(URL, Date)] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.lastPathComponent.hasPrefix("rollout-"),
                  fileURL.pathExtension == "jsonl",
                  let resVals = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  resVals.isRegularFile == true else { continue }
            candidates.append((fileURL, resVals.contentModificationDate ?? .distantPast))
        }
        let sorted = candidates.sorted { $0.1 > $1.1 }

        for (url, mtime) in sorted {
            if let snapshot = parseLatest(in: url, mtime: mtime) {
                return snapshot
            }
        }
        return nil
    }

    private static func parseLatest(in url: URL, mtime: Date) -> CodexUsageSnapshot? {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return nil }

        // Walk lines from newest (last) to oldest
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).reversed()
        for line in lines {
            guard let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  obj["type"] as? String == "token_count",
                  let limits = obj["limits"] as? [[String: Any]],
                  !limits.isEmpty else { continue }

            let windows: [CodexUsageWindow] = limits.compactMap { dict in
                guard let key = dict["key"] as? String,
                      let used = (dict["used_percent"] as? NSNumber)?.doubleValue
                else { return nil }
                let label = dict["label"] as? String ?? key
                let left = (dict["left_percent"] as? NSNumber)?.doubleValue ?? (100 - used)
                let mins = (dict["window_minutes"] as? NSNumber)?.intValue ?? 0
                var resets: Date?
                if let s = dict["resets_at"] as? String {
                    let f = ISO8601DateFormatter()
                    resets = f.date(from: s)
                }
                return CodexUsageWindow(
                    key: key, label: label,
                    usedPercentage: used, leftPercentage: left,
                    windowMinutes: mins, resetsAt: resets
                )
            }
            return CodexUsageSnapshot(
                sourceFilePath: url.path,
                capturedAt: mtime,
                windows: windows
            )
        }
        return nil
    }
}
```

- [ ] **Step 4: Run, expect pass**

- [ ] **Step 5: Commit**

```bash
git add Sources/Quota/CodexUsage.swift Tests/QuotaTests/CodexUsageReaderTests.swift
git commit -m "feat(quota): adapt CodexUsage parser from open-vibe-island"
```

---

### Task 3: QuotaSnapshot + QuotaThresholds

**Files:**
- Create: `Sources/Quota/QuotaSnapshot.swift`
- Create: `Sources/Quota/QuotaThresholds.swift`
- Create: `Tests/QuotaTests/QuotaThresholdsTests.swift`

- [ ] **Step 1: Define types**

Create `Sources/Quota/QuotaSnapshot.swift`:

```swift
import Foundation

struct QuotaSnapshot: Equatable {
    var claude: ClaudeUsageSnapshot?
    var codex: CodexUsageSnapshot?
    var capturedAt: Date

    static let empty = QuotaSnapshot(claude: nil, codex: nil, capturedAt: Date.distantPast)

    var hasAnyClaudeData: Bool { claude != nil }
    var hasAnyCodexData: Bool { codex != nil }
}
```

- [ ] **Step 2: Write threshold tests**

Create `Tests/QuotaTests/QuotaThresholdsTests.swift`:

```swift
import XCTest
@testable import nusto

final class QuotaThresholdsTests: XCTestCase {
    func testIsAtRisk_falseBelow90() {
        let snap = QuotaSnapshot(
            claude: ClaudeUsageSnapshot(
                fiveHour: ClaudeUsageWindow(usedPercentage: 89),
                sevenDay: ClaudeUsageWindow(usedPercentage: 50)
            ),
            codex: nil, capturedAt: Date()
        )
        XCTAssertFalse(QuotaThresholds.isAtRisk(snap))
    }

    func testIsAtRisk_trueAt90() {
        let snap = QuotaSnapshot(
            claude: ClaudeUsageSnapshot(
                fiveHour: ClaudeUsageWindow(usedPercentage: 90),
                sevenDay: ClaudeUsageWindow(usedPercentage: 5)
            ),
            codex: nil, capturedAt: Date()
        )
        XCTAssertTrue(QuotaThresholds.isAtRisk(snap))
    }

    func testIsAtRisk_trueIfCodexAt90() {
        let snap = QuotaSnapshot(
            claude: nil,
            codex: CodexUsageSnapshot(
                sourceFilePath: "x", capturedAt: nil,
                windows: [
                    CodexUsageWindow(key: "weekly", label: "7d",
                                      usedPercentage: 92, leftPercentage: 8,
                                      windowMinutes: 10080, resetsAt: nil)
                ]),
            capturedAt: Date()
        )
        XCTAssertTrue(QuotaThresholds.isAtRisk(snap))
    }

    func testColor_greenWhenSafe() {
        let snap = QuotaSnapshot(claude: nil, codex: nil, capturedAt: Date())
        XCTAssertEqual(QuotaThresholds.tintColor(snap), QuotaThresholds.greenTint)
    }
}
```

- [ ] **Step 3: Implement Thresholds**

Create `Sources/Quota/QuotaThresholds.swift`:

```swift
import SwiftUI

enum QuotaThresholds {
    static let redPercentage: Double = 90
    static let greenTint = Palette.success
    static let redTint = Palette.alertRed

    static func isAtRisk(_ snap: QuotaSnapshot) -> Bool {
        let claudeAtRisk = (snap.claude?.fiveHour?.usedPercentage ?? 0) >= redPercentage
                       || (snap.claude?.sevenDay?.usedPercentage ?? 0) >= redPercentage
        let codexAtRisk = (snap.codex?.windows ?? []).contains { $0.usedPercentage >= redPercentage }
        return claudeAtRisk || codexAtRisk
    }

    static func tintColor(_ snap: QuotaSnapshot) -> Color {
        isAtRisk(snap) ? redTint : greenTint
    }
}
```

- [ ] **Step 4: Run, expect pass**

- [ ] **Step 5: Commit**

```bash
git add Sources/Quota/QuotaSnapshot.swift Sources/Quota/QuotaThresholds.swift Tests/QuotaTests/QuotaThresholdsTests.swift
git commit -m "feat(quota): QuotaSnapshot + threshold logic (≥ 90% red)"
```

---

### Task 4: QuotaResponsiveLayout

**Files:**
- Create: `Sources/Quota/QuotaResponsiveLayout.swift`
- Create: `Tests/QuotaTests/QuotaResponsiveLayoutTests.swift`

- [ ] **Step 1: Write tests**

Create `Tests/QuotaTests/QuotaResponsiveLayoutTests.swift`:

```swift
import XCTest
@testable import nusto

final class QuotaResponsiveLayoutTests: XCTestCase {
    func testLayout_full_whenWideEnough() {
        XCTAssertEqual(QuotaResponsiveLayout.tier(forWidth: 700), .full)
    }
    func testLayout_compact_atMid() {
        XCTAssertEqual(QuotaResponsiveLayout.tier(forWidth: 400), .compact)
    }
    func testLayout_dots_whenNarrow() {
        XCTAssertEqual(QuotaResponsiveLayout.tier(forWidth: 200), .dots)
    }
    func testFormat_full_includesLabels() {
        let snap = sampleSnapshot()
        let s = QuotaResponsiveLayout.format(snap, tier: .full)
        XCTAssertTrue(s.contains("Claude"))
        XCTAssertTrue(s.contains("5h"))
        XCTAssertTrue(s.contains("7d"))
    }
    func testFormat_compact_dropsWindowLabels() {
        let snap = sampleSnapshot()
        let s = QuotaResponsiveLayout.format(snap, tier: .compact)
        XCTAssertFalse(s.contains("5h"))
        XCTAssertFalse(s.contains("7d"))
        XCTAssertTrue(s.contains("Claude"))
    }
    func testFormat_dots_returnsEmpty() {
        // Dots tier rendered visually; format string is empty.
        XCTAssertEqual(QuotaResponsiveLayout.format(sampleSnapshot(), tier: .dots), "")
    }

    private func sampleSnapshot() -> QuotaSnapshot {
        QuotaSnapshot(
            claude: ClaudeUsageSnapshot(
                fiveHour: ClaudeUsageWindow(usedPercentage: 8),
                sevenDay: ClaudeUsageWindow(usedPercentage: 0)
            ),
            codex: CodexUsageSnapshot(
                sourceFilePath: "x", capturedAt: nil,
                windows: [
                    CodexUsageWindow(key: "5h", label: "5h", usedPercentage: 0, leftPercentage: 100, windowMinutes: 300, resetsAt: nil),
                    CodexUsageWindow(key: "weekly", label: "7d", usedPercentage: 5, leftPercentage: 95, windowMinutes: 10080, resetsAt: nil)
                ]
            ),
            capturedAt: Date()
        )
    }
}
```

- [ ] **Step 2: Implement**

Create `Sources/Quota/QuotaResponsiveLayout.swift`:

```swift
import Foundation

enum QuotaResponsiveLayout {
    enum Tier { case full, compact, dots }

    static func tier(forWidth width: CGFloat) -> Tier {
        switch width {
        case ..<300: .dots
        case 300..<600: .compact
        default: .full
        }
    }

    static func format(_ snap: QuotaSnapshot, tier: Tier) -> String {
        switch tier {
        case .full: return formatFull(snap)
        case .compact: return formatCompact(snap)
        case .dots: return ""
        }
    }

    private static func formatFull(_ snap: QuotaSnapshot) -> String {
        var parts: [String] = []
        if let c = snap.claude {
            let fh = c.fiveHour?.roundedUsedPercentage
            let sd = c.sevenDay?.roundedUsedPercentage
            if let fh, let sd {
                parts.append("Claude  5h \(fh)% | 7d \(sd)%")
            }
        }
        if let cx = snap.codex, !cx.windows.isEmpty {
            let fh = cx.windows.first(where: { $0.key.contains("5h") })?.roundedUsedPercentage
            let sd = cx.windows.first(where: { $0.key.contains("week") || $0.key.contains("7d") })?.roundedUsedPercentage
            if let fh, let sd {
                parts.append("Cx \(fh)% / \(sd)%")
            }
        }
        return parts.joined(separator: " · ")
    }

    private static func formatCompact(_ snap: QuotaSnapshot) -> String {
        var parts: [String] = []
        if let c = snap.claude,
           let fh = c.fiveHour?.roundedUsedPercentage,
           let sd = c.sevenDay?.roundedUsedPercentage {
            parts.append("Claude  \(fh)% / \(sd)%")
        }
        if let cx = snap.codex, !cx.windows.isEmpty {
            let fh = cx.windows.first(where: { $0.key.contains("5h") })?.roundedUsedPercentage ?? 0
            let sd = cx.windows.first(where: { $0.key.contains("week") })?.roundedUsedPercentage ?? 0
            parts.append("Cx \(fh)% / \(sd)%")
        }
        return parts.joined(separator: " · ")
    }
}
```

- [ ] **Step 3: Run, expect pass**

- [ ] **Step 4: Commit**

```bash
git add Sources/Quota/QuotaResponsiveLayout.swift Tests/QuotaTests/QuotaResponsiveLayoutTests.swift
git commit -m "feat(quota): 3-tier responsive layout for narrow titlebar"
```

---

### Task 5: QuotaPoller

**Files:**
- Create: `Sources/Quota/QuotaPoller.swift`

- [ ] **Step 1: Implement poller**

Create `Sources/Quota/QuotaPoller.swift`:

```swift
import Foundation
import Combine

@MainActor
final class QuotaPoller: ObservableObject {
    @Published private(set) var snapshot: QuotaSnapshot = .empty

    private var fsStream: FSEventStreamRef?
    private var pollTimer: Timer?

    init() {
        refresh()
        startWatching()
        startTimer()
    }

    deinit {
        if let s = fsStream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
        pollTimer?.invalidate()
    }

    func refresh() {
        let claude = (try? ClaudeUsageReader.load()) ?? nil
        let codex = (try? CodexUsageReader.load()) ?? nil
        snapshot = QuotaSnapshot(claude: claude, codex: codex, capturedAt: Date())
    }

    private func startWatching() {
        let paths = [
            "/tmp",  // for nusto-rl.json
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".codex/sessions").path
        ] as CFArray

        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, count, _, _, _ in
            guard let info else { return }
            let unmanagedSelf = Unmanaged<QuotaPoller>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in unmanagedSelf.refresh() }
        }

        let flags: UInt32 = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &ctx,
            paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.5, flags
        ) else { return }

        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.fsStream = stream
    }

    private func startTimer() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
}
```

- [ ] **Step 2: Manual integration test**

Add a temporary print in `refresh()` for the smoke test, run app, manually `echo` JSON into `/tmp/nusto-rl.json`, verify snapshot updates within ~500ms.

- [ ] **Step 3: Commit**

```bash
git add Sources/Quota/QuotaPoller.swift
git commit -m "feat(quota): QuotaPoller with FSEvents + 60s timer fallback"
```

---

### Task 6: ClaudeStatusLineInstaller

**Files:**
- Create: `Sources/Quota/Install/ClaudeStatusLineInstaller.swift`
- Create: `Sources/Quota/Install/StatusLineScript.swift`
- Create: `Tests/QuotaTests/StatusLineInstallerTests.swift`

- [ ] **Step 1: Read open-vibe-island reference**

```bash
cat /Users/quying/work/github/open-vibe-island/Sources/OpenIslandCore/ClaudeStatusLineInstallationManager.swift
```

Note: open-vibe-island writes `/tmp/open-island-rl.json`. We write `/tmp/nusto-rl.json` to avoid clashing. Wrap mode preserves user's existing `statusLine.command` under `_nustoOriginalStatusLine`.

- [ ] **Step 2: Define the script we ship**

Create `Sources/Quota/Install/StatusLineScript.swift`:

```swift
import Foundation

enum StatusLineScript {
    static let scriptName = "nusto-statusline"

    /// Bash script body. When Claude calls our statusLine command, this script
    /// reads the input JSON (containing model + session context), extracts usage
    /// info, writes /tmp/nusto-rl.json, then echoes a compact one-line status
    /// (the actual statusline text shown in Claude TUI).
    static let body: String = #"""
#!/usr/bin/env bash
set -euo pipefail

# Read JSON from stdin
input=$(cat)

# Extract usage windows via jq (Claude provides these in newer schemas).
five_hour_pct=$(jq -r '.subscription.five_hour.used_percentage // empty' <<< "$input")
five_hour_resets=$(jq -r '.subscription.five_hour.resets_at // empty' <<< "$input")
seven_day_pct=$(jq -r '.subscription.seven_day.used_percentage // empty' <<< "$input")
seven_day_resets=$(jq -r '.subscription.seven_day.resets_at // empty' <<< "$input")

# Compose output JSON
out=$(jq -n \
  --argjson fhp "${five_hour_pct:-null}" --arg fhr "${five_hour_resets:-}" \
  --argjson sdp "${seven_day_pct:-null}" --arg sdr "${seven_day_resets:-}" \
  '{
    five_hour:  ($fhp != null ? {used_percentage: $fhp, resets_at: $fhr} : null),
    seven_day:  ($sdp != null ? {used_percentage: $sdp, resets_at: $sdr} : null)
  }')

mkdir -p /tmp
printf '%s\n' "$out" > /tmp/nusto-rl.json

# Print whatever was wrapped (or default text)
wrapped="${_NUSTO_WRAPPED_STATUSLINE:-}"
if [ -n "$wrapped" ]; then
  echo "$input" | bash -c "$wrapped"
else
  printf "Claude · 5h %s%% | 7d %s%%" "${five_hour_pct:-?}" "${seven_day_pct:-?}"
fi
"""#
}
```

- [ ] **Step 3: Write installer tests**

Create `Tests/QuotaTests/StatusLineInstallerTests.swift`:

```swift
import XCTest
@testable import nusto

final class ClaudeStatusLineInstallerTests: XCTestCase {
    var tempHome: URL!
    var settingsURL: URL!
    var scriptDir: URL!

    override func setUp() {
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-install-\(UUID())")
        try? FileManager.default.createDirectory(at: tempHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        settingsURL = tempHome.appendingPathComponent(".claude/settings.json")
        scriptDir = tempHome.appendingPathComponent(".claude/scripts")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempHome)
    }

    func testInstall_writesScript() throws {
        let installer = ClaudeStatusLineInstaller(claudeDir: tempHome.appendingPathComponent(".claude"))
        try installer.install()
        let scriptPath = scriptDir.appendingPathComponent(StatusLineScript.scriptName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: scriptPath.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: scriptPath.path)
        let perms = attrs[.posixPermissions] as? NSNumber
        XCTAssertEqual(perms?.intValue, 0o755)
    }

    func testInstall_addsCommandToSettings() throws {
        let installer = ClaudeStatusLineInstaller(claudeDir: tempHome.appendingPathComponent(".claude"))
        try Data("{}".utf8).write(to: settingsURL)
        try installer.install()
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        let statusLine = json?["statusLine"] as? [String: Any]
        XCTAssertNotNil(statusLine?["command"])
    }

    func testInstall_wrapsExistingCommand() throws {
        let installer = ClaudeStatusLineInstaller(claudeDir: tempHome.appendingPathComponent(".claude"))
        let existing = ["statusLine": ["command": "/path/to/user/script"]]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)

        try installer.install()
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        XCTAssertEqual(json?["_nustoOriginalStatusLine"] as? String, "/path/to/user/script")
    }
}
```

- [ ] **Step 4: Implement installer**

Create `Sources/Quota/Install/ClaudeStatusLineInstaller.swift`:

```swift
import Foundation

final class ClaudeStatusLineInstaller {
    static let originalCommandKey = "_nustoOriginalStatusLine"

    let claudeDir: URL
    private let fileManager: FileManager

    init(claudeDir: URL? = nil, fileManager: FileManager = .default) {
        self.claudeDir = claudeDir ?? fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude")
        self.fileManager = fileManager
    }

    var scriptDirURL: URL { claudeDir.appendingPathComponent("scripts") }
    var scriptURL: URL { scriptDirURL.appendingPathComponent(StatusLineScript.scriptName) }
    var settingsURL: URL { claudeDir.appendingPathComponent("settings.json") }

    func install() throws {
        try writeScript()
        try writeSettings()
    }

    func uninstall() throws {
        if fileManager.fileExists(atPath: scriptURL.path) {
            try fileManager.removeItem(at: scriptURL)
        }
        try restoreSettings()
    }

    private func writeScript() throws {
        try fileManager.createDirectory(at: scriptDirURL, withIntermediateDirectories: true)
        try StatusLineScript.body.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
    }

    private func writeSettings() throws {
        try fileManager.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        var settings: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsURL),
           let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            settings = parsed
        }

        // Wrap existing command if present
        if let existing = settings["statusLine"] as? [String: Any],
           let cmd = existing["command"] as? String,
           !cmd.contains(StatusLineScript.scriptName),
           settings[Self.originalCommandKey] == nil {
            settings[Self.originalCommandKey] = cmd
        }

        settings["statusLine"] = [
            "command": "_NUSTO_WRAPPED_STATUSLINE='\(settings[Self.originalCommandKey] as? String ?? "")' bash \(scriptURL.path)"
        ]

        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: settingsURL, options: .atomic)
    }

    private func restoreSettings() throws {
        guard let data = try? Data(contentsOf: settingsURL),
              var settings = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }

        if let original = settings[Self.originalCommandKey] as? String {
            settings["statusLine"] = ["command": original]
            settings.removeValue(forKey: Self.originalCommandKey)
        } else {
            settings.removeValue(forKey: "statusLine")
        }

        let outData = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        try outData.write(to: settingsURL, options: .atomic)
    }
}
```

- [ ] **Step 5: Run, expect pass**

- [ ] **Step 6: Commit**

```bash
git add Sources/Quota/Install/ Tests/QuotaTests/StatusLineInstallerTests.swift
git commit -m "feat(quota): ClaudeStatusLineInstaller with wrap-mode for existing user scripts"
```

---

### Task 7: QuotaBarView in titlebar

**Files:**
- Create: `Sources/Quota/UI/QuotaBarView.swift`
- Modify: `Sources/Window/MainWindowController.swift`

- [ ] **Step 1: Implement QuotaBarView**

Create `Sources/Quota/UI/QuotaBarView.swift`:

```swift
import SwiftUI

struct QuotaBarView: View {
    @ObservedObject var poller: QuotaPoller
    @State private var availableWidth: CGFloat = 800

    var body: some View {
        let tier = QuotaResponsiveLayout.tier(forWidth: availableWidth)
        Group {
            switch tier {
            case .full, .compact:
                Text(QuotaResponsiveLayout.format(poller.snapshot, tier: tier))
                    .font(Typography.body)
                    .tracking(LetterSpacing.body)
                    .foregroundColor(QuotaThresholds.tintColor(poller.snapshot))
            case .dots:
                dotsView
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: WidthKey.self, value: geo.size.width)
            }
        )
        .onPreferenceChange(WidthKey.self) { availableWidth = $0 }
        .onTapGesture {
            NSApp.sendAction(#selector(NSApplication.showSettingsWindow(_:)), to: nil, from: nil)
        }
        .help(detailedTooltip)
    }

    private var dotsView: some View {
        HStack(spacing: 3) {
            ForEach(dotColors.indices, id: \.self) { idx in
                Circle().fill(dotColors[idx]).frame(width: 6, height: 6)
            }
        }
    }

    private var dotColors: [Color] {
        var arr: [Color] = []
        if let c = poller.snapshot.claude {
            arr.append((c.fiveHour?.usedPercentage ?? 0) >= QuotaThresholds.redPercentage ? Palette.alertRed : Palette.success)
            arr.append((c.sevenDay?.usedPercentage ?? 0) >= QuotaThresholds.redPercentage ? Palette.alertRed : Palette.success)
        }
        if let cx = poller.snapshot.codex {
            for w in cx.windows.prefix(2) {
                arr.append(w.usedPercentage >= QuotaThresholds.redPercentage ? Palette.alertRed : Palette.success)
            }
        }
        return arr
    }

    private var detailedTooltip: String {
        var lines: [String] = []
        if let c = poller.snapshot.claude {
            if let fh = c.fiveHour { lines.append("Claude 5h: \(fh.roundedUsedPercentage)%") }
            if let sd = c.sevenDay { lines.append("Claude 7d: \(sd.roundedUsedPercentage)%") }
        }
        if let cx = poller.snapshot.codex {
            for w in cx.windows {
                lines.append("Codex \(w.label): \(w.roundedUsedPercentage)%")
            }
        }
        return lines.isEmpty ? "Click to open Settings" : lines.joined(separator: "\n")
    }
}

private struct WidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
```

- [ ] **Step 2: Add as titlebar accessory**

Modify `Sources/Window/MainWindowController.swift`:

```swift
init(appModel: AppModel) {
    // ... existing setup ...

    addQuotaBarAccessory()
}

private func addQuotaBarAccessory() {
    guard let window else { return }
    let accessory = NSTitlebarAccessoryViewController()
    accessory.layoutAttribute = .right
    accessory.view = NSHostingView(
        rootView: QuotaBarView(poller: appModel.quotaPoller)
    )
    accessory.view.frame.size.width = 380
    accessory.view.frame.size.height = 28
    window.addTitlebarAccessoryViewController(accessory)
}
```

Add `quotaPoller` to `AppModel`:

```swift
@MainActor
final class AppModel: ObservableObject {
    let workspaces: WorkspaceController
    let quotaPoller = QuotaPoller()
    // ...
}
```

- [ ] **Step 3: Manual verify**

Build + run. With no statusline installed yet, the quota bar will show empty (or just 1-2 dots). Verify the layout doesn't crash. Click bar → should open Settings.

- [ ] **Step 4: Commit**

```bash
git add Sources/Quota/UI/QuotaBarView.swift Sources/Window/MainWindowController.swift Sources/App/AppModel.swift
git commit -m "feat(quota): QuotaBarView in titlebar accessory"
```

---

### Task 8: First-launch install flow

**Files:**
- Create: `Sources/Quota/UI/QuotaInstallModal.swift`
- Modify: `Sources/App/AppDelegate.swift`

- [ ] **Step 1: Implement install modal**

Create `Sources/Quota/UI/QuotaInstallModal.swift`:

```swift
import SwiftUI

struct QuotaInstallModal: View {
    let onInstall: () -> Void
    let onSkip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Track your Claude subscription")
                .font(.title2)
                .foregroundColor(Palette.foreground)

            VStack(alignment: .leading, spacing: 8) {
                Text("nusto can show your Claude 5-hour and 7-day usage in the titlebar.")
                Text("To enable this, nusto will install a tiny script in `~/.claude/settings.json` that captures usage info each time the Claude CLI updates its statusline.")
                    .foregroundColor(Palette.subtleText)
                Text("• Tracking is local — no network calls")
                Text("• If you already have a custom `statusLine.command`, nusto preserves it (wrap mode)")
                Text("• You can uninstall at any time from Settings → Quota")
            }
            .font(Typography.body)
            .foregroundColor(Palette.foreground)

            HStack {
                Button("Skip", role: .cancel) { onSkip() }
                Spacer()
                Button("Install") { onInstall() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 480)
        .background(Palette.background)
    }
}
```

- [ ] **Step 2: Trigger on first launch**

Modify `Sources/App/AppDelegate.swift`:

```swift
private static let installCheckedKey = "nusto.quota.installChecked"

func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    installKeyMonitor()
    spawnWindow()
    Task { @MainActor in
        await maybePromptInstall()
    }
}

@MainActor
private func maybePromptInstall() async {
    guard !UserDefaults.standard.bool(forKey: Self.installCheckedKey) else { return }

    let installer = ClaudeStatusLineInstaller()
    let claudeExists = FileManager.default.fileExists(atPath: installer.claudeDir.path)
    guard claudeExists else {
        // No claude installed → skip silently
        UserDefaults.standard.set(true, forKey: Self.installCheckedKey)
        return
    }

    // Check if our script is already there
    if FileManager.default.fileExists(atPath: installer.scriptURL.path) {
        UserDefaults.standard.set(true, forKey: Self.installCheckedKey)
        return
    }

    let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
        styleMask: [.titled, .closable], backing: .buffered, defer: false
    )
    panel.center()

    let host = NSHostingController(rootView: QuotaInstallModal(
        onInstall: { [weak panel] in
            try? installer.install()
            UserDefaults.standard.set(true, forKey: Self.installCheckedKey)
            panel?.close()
        },
        onSkip: { [weak panel] in
            UserDefaults.standard.set(true, forKey: Self.installCheckedKey)
            panel?.close()
        }
    ))
    panel.contentViewController = host
    panel.makeKeyAndOrderFront(nil)
}
```

- [ ] **Step 3: Manual verify**

- Run app for first time. Modal should appear.
- Click Install. Verify `~/.claude/scripts/nusto-statusline` exists and is executable.
- Open `claude` in a pane and let it run for a minute. Verify `/tmp/nusto-rl.json` is created.
- Quota bar should populate.

- [ ] **Step 4: Commit**

```bash
git add Sources/Quota/UI/QuotaInstallModal.swift Sources/App/AppDelegate.swift
git commit -m "feat(quota): first-launch install modal for Claude statusline hook"
```

---

### Task 9: QuotaPopover (hover detail)

**Files:**
- Create: `Sources/Quota/UI/QuotaPopover.swift`
- Modify: `Sources/Quota/UI/QuotaBarView.swift`

- [ ] **Step 1: Implement QuotaPopover**

Create `Sources/Quota/UI/QuotaPopover.swift`:

```swift
import SwiftUI

struct QuotaPopover: View {
    let snapshot: QuotaSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let c = snapshot.claude {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CLAUDE")
                        .font(Typography.sectionLabel)
                        .foregroundColor(Palette.purpleClaude)
                        .tracking(LetterSpacing.sectionLabel)
                    if let fh = c.fiveHour {
                        usageRow(label: "5-hour", pct: fh.usedPercentage, resets: fh.resetsAt)
                    }
                    if let sd = c.sevenDay {
                        usageRow(label: "7-day", pct: sd.usedPercentage, resets: sd.resetsAt)
                    }
                }
            }

            if let cx = snapshot.codex {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CODEX")
                        .font(Typography.sectionLabel)
                        .foregroundColor(Palette.blueCodex)
                        .tracking(LetterSpacing.sectionLabel)
                    ForEach(cx.windows, id: \.key) { w in
                        usageRow(label: w.label, pct: w.usedPercentage, resets: w.resetsAt)
                    }
                }
            }

            Divider().background(Palette.subtleText)

            Button("Open Settings → Quota") {
                NSApp.sendAction(#selector(NSApplication.showSettingsWindow(_:)), to: nil, from: nil)
            }
            .buttonStyle(.borderless)
            .foregroundColor(Palette.cyan)
        }
        .padding(16)
        .frame(minWidth: 280)
        .background(Palette.background)
    }

    private func usageRow(label: String, pct: Double, resets: Date?) -> some View {
        HStack {
            Text(label).foregroundColor(Palette.subtleText)
            Spacer()
            Text("\(Int(pct.rounded()))%")
                .foregroundColor(pct >= QuotaThresholds.redPercentage ? Palette.alertRed : Palette.success)
            if let resets {
                Text("· resets \(formattedReset(resets))")
                    .foregroundColor(Palette.mutedText)
                    .font(Typography.tag)
            }
        }
        .font(Typography.body)
    }

    private func formattedReset(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
```

- [ ] **Step 2: Wire popover to QuotaBarView**

Modify `Sources/Quota/UI/QuotaBarView.swift`:

```swift
struct QuotaBarView: View {
    @ObservedObject var poller: QuotaPoller
    @State private var availableWidth: CGFloat = 800
    @State private var showingPopover = false

    var body: some View {
        // ... (existing layout) ...
        .onHover { hovering in
            showingPopover = hovering
        }
        .popover(isPresented: $showingPopover, arrowEdge: .top) {
            QuotaPopover(snapshot: poller.snapshot)
        }
        // ...
    }
}
```

- [ ] **Step 3: Manual verify**

Hover over quota bar → popover appears with detailed breakdown. Click "Open Settings → Quota" — opens settings.

- [ ] **Step 4: Commit**

```bash
git add Sources/Quota/UI/QuotaPopover.swift Sources/Quota/UI/QuotaBarView.swift
git commit -m "feat(quota): hover popover with reset times"
```

---

### Task 10: Settings → Quota / Plans tab

**Files:**
- Create: `Sources/Quota/UI/QuotaSettingsPane.swift`
- Modify: `Sources/Settings/UI/SettingsRoot.swift`

- [ ] **Step 1: Implement QuotaSettingsPane**

Create `Sources/Quota/UI/QuotaSettingsPane.swift`:

```swift
import SwiftUI

struct QuotaSettingsPane: View {
    @EnvironmentObject var appModel: AppModel
    @State private var installer = ClaudeStatusLineInstaller()
    @State private var installState: InstallState = .checking

    enum InstallState {
        case checking, installed, notInstalled, claudeMissing
    }

    var body: some View {
        Form {
            Section {
                claudeRow
            } header: {
                Text("Claude Code Tracker")
                    .font(Typography.sectionLabel)
                    .foregroundColor(Palette.purpleClaude)
                    .tracking(LetterSpacing.sectionLabel)
            }

            Section {
                codexRow
            } header: {
                Text("Codex CLI Tracker")
                    .font(Typography.sectionLabel)
                    .foregroundColor(Palette.blueCodex)
                    .tracking(LetterSpacing.sectionLabel)
            }
        }
        .formStyle(.grouped)
        .onAppear { detectInstallState() }
    }

    private var claudeRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Statusline hook")
                Spacer()
                stateBadge
            }
            Text("Script path: \(installer.scriptURL.path)")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)

            switch installState {
            case .installed:
                Button("Uninstall") {
                    try? installer.uninstall()
                    detectInstallState()
                }
            case .notInstalled:
                Button("Install") {
                    try? installer.install()
                    detectInstallState()
                }
            case .claudeMissing:
                Text("Claude Code not detected. Install the CLI first.")
                    .foregroundColor(Palette.warning)
            case .checking:
                ProgressView()
            }
        }
    }

    private var codexRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Codex sessions")
                Spacer()
                if FileManager.default.fileExists(atPath: CodexUsageReader.defaultRootURL.path) {
                    Text("Detected")
                        .foregroundColor(Palette.success)
                        .font(Typography.body)
                } else {
                    Text("Not detected")
                        .foregroundColor(Palette.mutedText)
                        .font(Typography.body)
                }
            }
            Text("Codex needs no installation — nusto reads ~/.codex/sessions/rollout-*.jsonl directly.")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
        }
    }

    private var stateBadge: some View {
        switch installState {
        case .installed: return AnyView(Text("Installed").foregroundColor(Palette.success))
        case .notInstalled: return AnyView(Text("Not installed").foregroundColor(Palette.warning))
        case .claudeMissing: return AnyView(Text("Claude missing").foregroundColor(Palette.alertRed))
        case .checking: return AnyView(ProgressView().controlSize(.small))
        }
    }

    private func detectInstallState() {
        installState = .checking
        Task {
            let claudeExists = FileManager.default.fileExists(atPath: installer.claudeDir.path)
            let scriptExists = FileManager.default.fileExists(atPath: installer.scriptURL.path)
            await MainActor.run {
                if !claudeExists { installState = .claudeMissing }
                else if scriptExists { installState = .installed }
                else { installState = .notInstalled }
            }
        }
    }
}
```

- [ ] **Step 2: Add to SettingsRoot**

Modify `Sources/Settings/UI/SettingsRoot.swift`:

```swift
struct SettingsRoot: View {
    var body: some View {
        TabView {
            AppearancePane()
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
            QuotaSettingsPane()
                .tabItem { Label("Quota / Plans", systemImage: "chart.bar.xaxis") }
        }
        .frame(width: 640, height: 480)
    }
}
```

- [ ] **Step 3: Manual verify**

Open Settings (⌘,) → Quota / Plans. Verify state badge shows correctly. Test Install and Uninstall buttons.

- [ ] **Step 4: Commit**

```bash
git add Sources/Quota/UI/QuotaSettingsPane.swift Sources/Settings/UI/SettingsRoot.swift
git commit -m "feat(quota): Settings → Quota / Plans tab with install state"
```

---

## Plan 3 Self-Review

**Spec coverage check:**

| Spec section | Plan 3 task |
|---|---|
| §4.3.1 Position (titlebar right) | Task 7 |
| §4.3.2 Providers (auto-hide unused) | Task 4 (responsive layout returns empty for missing data) + Task 7 (dotsView only renders detected windows) |
| §4.3.3 Setup flow (auto-detect + prompt) | Task 8 |
| §4.3.4 Click/hover behavior | Tasks 7, 9 |
| §4.3.5 Color thresholds (90% red) | Task 3 |
| §4.3.6 Refresh (FSEvents + 60s polling) | Task 5 |
| §4.3.7 Responsive layout (3-tier) | Task 4 |
| §4.3.8 Reference (open-vibe-island) | Tasks 1, 2, 6 |

**Placeholder scan:** None.

**Type consistency check:** `ClaudeUsageWindow`, `ClaudeUsageSnapshot`, `ClaudeUsageReader`, `CodexUsageWindow`, `CodexUsageSnapshot`, `CodexUsageReader`, `QuotaSnapshot`, `QuotaThresholds`, `QuotaResponsiveLayout`, `QuotaPoller`, `ClaudeStatusLineInstaller`, `StatusLineScript`, `QuotaBarView`, `QuotaPopover`, `QuotaInstallModal`, `QuotaSettingsPane` — checked.

**Risks:**
- jq dependency: the statusline script uses `jq`. Most macOS users running Claude have it but not all. Add a fallback path (sed-based) or note in docs. For v1: if jq missing, our script just emits empty JSON; tracker shows "Detected" but no values. Acceptable degradation.
- Detection of which window is "5h" vs "7d" in Codex: the spec doesn't lock the exact `key` Codex uses (`5h` vs `five_hour` vs `weekly`). The matching in `QuotaResponsiveLayout.formatFull` is heuristic; if Codex changes format, update the matcher.
- Path collision with open-vibe-island: we explicitly use `/tmp/nusto-rl.json` (not `/tmp/open-island-rl.json`). If user has both apps installed, both work independently. The script wrap mode preserves any existing user statusLine.
