// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

#if PERFORMANCE_HARNESS
import Combine
import Foundation

@MainActor
struct LocalPipelinePerformanceHarness {
    enum Scenario: String {
        case atlas, context, quota
    }

    private enum HarnessError: LocalizedError {
        case timedOut(String)
        case invalidMeasurement(String)

        var errorDescription: String? {
            switch self {
            case .timedOut(let detail): "Timed out: \(detail)"
            case .invalidMeasurement(let detail): "Invalid measurement: \(detail)"
            }
        }
    }

    let scenario: Scenario
    let isolatedRoot: URL
    let outputURL: URL
    let buildCommit: String
    let startGateURL: URL?

    static func resolve(environment: [String: String]) -> Self? {
        guard environment["NUSTO_PERF_FIXTURE"] == "local-pipelines",
              let scenarioName = environment["NUSTO_LOCAL_PIPELINE_SCENARIO"],
              let scenario = Scenario(rawValue: scenarioName),
              let root = environment["NUSTO_PERF_ROOT"],
              let output = environment["NUSTO_LOCAL_PIPELINE_OUTPUT"],
              let buildCommit = environment["NUSTO_BUILD_COMMIT"],
              !buildCommit.isEmpty
        else { return nil }
        return Self(
            scenario: scenario,
            isolatedRoot: URL(fileURLWithPath: root, isDirectory: true),
            outputURL: URL(fileURLWithPath: output),
            buildCommit: buildCommit,
            startGateURL: environment["NUSTO_LOCAL_PIPELINE_START_FILE"].map {
                URL(fileURLWithPath: $0)
            }
        )
    }

    func run() async {
        do {
            try FileManager.default.createDirectory(
                at: isolatedRoot,
                withIntermediateDirectories: true
            )
            if let startGateURL {
                try await waitUntil(timeout: .seconds(30), detail: "profiler start gate") {
                    FileManager.default.fileExists(atPath: startGateURL.path)
                }
            }
            let startedAt = Date()
            let measurement: [String: Any]
            switch scenario {
            case .atlas:
                measurement = try await measureAtlas()
            case .context:
                measurement = try await measureContext()
            case .quota:
                measurement = try await measureQuota()
            }
            try write([
                "schemaVersion": 1,
                "buildCommit": buildCommit,
                "scenario": scenario.rawValue,
                "startedAt": ISO8601DateFormatter().string(from: startedAt),
                "finishedAt": ISO8601DateFormatter().string(from: Date()),
                "measurement": measurement,
            ])
        } catch {
            try? write([
                "schemaVersion": 1,
                "buildCommit": buildCommit,
                "scenario": scenario.rawValue,
                "finishedAt": ISO8601DateFormatter().string(from: Date()),
                "error": error.localizedDescription,
            ])
        }
    }

    private func measureAtlas() async throws -> [String: Any] {
        let source = isolatedRoot.appendingPathComponent("atlas-source", isDirectory: true)
        let layout = isolatedRoot.appendingPathComponent("atlas-layout", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for index in 0..<300 {
            let body = "# Node \(index)\nunique atlas performance fixture \(index)\n"
            try body.write(
                to: source.appendingPathComponent(String(format: "node-%03d.md", index)),
                atomically: false,
                encoding: .utf8
            )
        }

        var enabled = Dictionary(uniqueKeysWithValues: MemorySource.allCases.map { ($0, false) })
        enabled[.customPath] = true
        let scope = AtlasScanInput(
            enabledSources: enabled,
            customPaths: [source.path],
            obsidianVaultPath: nil,
            customPathExtensions: ["md"],
            workspaceCwds: []
        )
        let stallMonitor = MainThreadStallMonitor()
        stallMonitor.start()
        try await Task.sleep(for: .milliseconds(50))

        let store = MemoryStore(
            homeDirectory: isolatedRoot,
            layoutStore: LayoutPersistence(directory: layout),
            startsBackgroundServices: true,
            initialScope: scope
        )
        var buildCount = 0
        let observation = store.$viewSnapshot.dropFirst().sink { snapshot in
            guard !snapshot.isStale else { return }
            buildCount = min(buildCount + 1, 16)
        }
        try await waitUntil(timeout: .seconds(90), detail: "Atlas first 300-node scan") {
            buildCount >= 1 && store.nodes.count == 300 && !store.isScanning
        }

        let changed = source.appendingPathComponent("node-150.md")
        try "# Node 150\nchanged atlas performance fixture 150\n".write(
            to: changed,
            atomically: false,
            encoding: .utf8
        )
        try await waitUntil(timeout: .seconds(45), detail: "Atlas changed-file event") {
            buildCount >= 2 && store.nodes.count == 300 && !store.isScanning
        }
        try await Task.sleep(for: .milliseconds(100))
        let stall = stallMonitor.stop()
        withExtendedLifetime(observation) {}

        guard buildCount == 2 else {
            throw HarnessError.invalidMeasurement("Atlas expected exactly 2 builds, got \(buildCount)")
        }
        guard stall.maxStallMS > 0, stall.sampleCount > 0 else {
            throw HarnessError.invalidMeasurement("Atlas main-thread stall was not sampled")
        }
        return [
            "nodeCount": store.nodes.count,
            "burstBuildCount": buildCount,
            "maxMainThreadStallMS": stall.maxStallMS,
            "stallSampleCount": stall.sampleCount,
            "stallExpectedIntervalMS": stall.expectedIntervalMS,
            "stallObservationSeconds": stall.observationSeconds,
        ]
    }

    private func measureContext() async throws -> [String: Any] {
        let cwd = isolatedRoot.appendingPathComponent("context-cwd", isDirectory: true)
        let projects = isolatedRoot.appendingPathComponent("claude-projects", isDirectory: true)
        let project = projects.appendingPathComponent("fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let transcript = project.appendingPathComponent("session.jsonl")
        let toolUse: [String: Any] = [
            "type": "assistant",
            "cwd": cwd.path,
            "message": [
                "model": "claude-sonnet-4-5",
                "content": [[
                    "type": "tool_use",
                    "id": "tool-large",
                    "name": "Bash",
                    "input": ["command": "generate-large-result"],
                ]],
                "usage": [
                    "input_tokens": 100,
                    "output_tokens": 10,
                    "cache_creation_input_tokens": 0,
                    "cache_read_input_tokens": 0,
                ],
            ],
        ]
        try jsonLine(toolUse).write(to: transcript)

        let largeText = String(repeating: "tool-result-payload ", count: 65_536)
        let toolResult: [String: Any] = [
            "type": "user",
            "cwd": cwd.path,
            "message": [
                "content": [[
                    "type": "tool_result",
                    "tool_use_id": "tool-large",
                    "content": largeText,
                ]],
            ],
        ]
        let toolResultData = try jsonLine(toolResult)

        let paneID = UUID()
        let registry = PaneAIRegistry.shared
        registry.applyScan(
            kinds: [paneID: .claudeCode],
            cwds: [paneID: cwd.path],
            livePIDs: [paneID]
        )
        defer { registry.releasePaneData(for: paneID) }
        let store = ContextInventoryStore()
        let scanner = ClaudeTranscriptScanner(
            projectsURL: projects,
            registry: registry,
            storeProvider: { _ in store },
            subagentStoreProvider: { _ in SubagentRunStore() }
        )
        scanner.start()
        try await waitUntil(timeout: .seconds(20), detail: "Claude tool_use bootstrap") {
            store.tokens(in: .toolUseInput) > 0
        }

        let stallMonitor = MainThreadStallMonitor()
        stallMonitor.start()
        try await Task.detached {
            let handle = try FileHandle(forWritingTo: transcript)
            try handle.seekToEnd()
            try handle.write(contentsOf: toolResultData)
            try handle.close()
        }.value
        try await waitUntil(timeout: .seconds(30), detail: "large Claude tool_result append") {
            store.tokens(in: .toolResults) > 0
        }

        try await waitUntil(timeout: .seconds(10), detail: "Context one-shot stale deadline") {
            store.isStale && store.performanceStaleDeadlineFireCount == 1
        }
        try await Task.sleep(for: .seconds(6))
        let stall = stallMonitor.stop()
        let deadlineFirings = store.performanceStaleDeadlineFireCount
        let periodicIdleTicks = max(0, deadlineFirings - 1)

        guard deadlineFirings == 1, periodicIdleTicks == 0 else {
            throw HarnessError.invalidMeasurement(
                "Context stale scheduler fired \(deadlineFirings) times"
            )
        }
        guard stall.maxStallMS > 0, stall.sampleCount > 0 else {
            throw HarnessError.invalidMeasurement("Context main-thread stall was not sampled")
        }
        return [
            "toolResultBytes": largeText.utf8.count,
            "toolResultTokens": store.tokens(in: .toolResults),
            "staleDeadlineFirings": deadlineFirings,
            "perPaneIdleTicks": periodicIdleTicks,
            "idleObservationSeconds": 6,
            "maxMainThreadStallMS": stall.maxStallMS,
            "stallSampleCount": stall.sampleCount,
            "stallExpectedIntervalMS": stall.expectedIntervalMS,
            "stallObservationSeconds": stall.observationSeconds,
        ]
    }

    private func measureQuota() async throws -> [String: Any] {
        let quotaRoot = isolatedRoot.appendingPathComponent("quota", isDirectory: true)
        let codexRoot = quotaRoot.appendingPathComponent("codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexRoot, withIntermediateDirectories: true)
        let configuration = QuotaLoaderConfiguration(
            claudePrimaryURL: quotaRoot.appendingPathComponent("nusto-rl.json"),
            claudeFallbackURL: quotaRoot.appendingPathComponent("open-island-rl.json"),
            codexRootURL: codexRoot
        )
        let countingLoader = LocalPipelineCountingQuotaLoader(
            base: QuotaSnapshotLoader(configuration: configuration, kimiFetch: { nil })
        )
        let poller = QuotaPoller(loader: countingLoader, startsAutomatically: true)
        var duplicatePublications = 0
        let observation = poller.$snapshot.dropFirst().sink { _ in
            duplicatePublications = min(duplicatePublications + 1, 16)
        }
        try await waitUntilAsync(timeout: .seconds(10), detail: "Quota initial full scan") {
            await countingLoader.measurement().forceFullScanTimes.count >= 1
        }

        let startUptime = ProcessInfo.processInfo.systemUptime
        let churn = Task.detached {
            var iteration = 0
            while ProcessInfo.processInfo.systemUptime - startUptime < 120.0 {
                let url = quotaRoot.appendingPathComponent("unrelated-\(iteration % 8).tmp")
                try? Data("churn-\(iteration)".utf8).write(to: url)
                try? FileManager.default.removeItem(at: url)
                iteration += 1
                try? await Task.sleep(for: .milliseconds(250))
            }
            return iteration
        }
        try await Task.sleep(for: .milliseconds(120_500))
        let churnEvents = await churn.value
        let measurement = await countingLoader.measurement()
        withExtendedLifetime(observation) {}

        let intervals = zip(
            measurement.forceFullScanTimes,
            measurement.forceFullScanTimes.dropFirst()
        ).map { $1 - $0 }
        guard let measuredFallback = intervals.first, measuredFallback > 0 else {
            throw HarnessError.invalidMeasurement("Quota 60-second fallback was not observed")
        }
        guard measurement.incrementalLoads == 0 else {
            throw HarnessError.invalidMeasurement(
                "unrelated churn caused \(measurement.incrementalLoads) incremental loads"
            )
        }
        guard duplicatePublications == 0 else {
            throw HarnessError.invalidMeasurement(
                "Quota emitted \(duplicatePublications) duplicate snapshots"
            )
        }
        return [
            "unrelatedEventLoads": measurement.incrementalLoads,
            "fallbackSeconds": measuredFallback,
            "forcedFullScans": measurement.forceFullScanTimes.count,
            "duplicatePublications": duplicatePublications,
            "churnEvents": churnEvents,
            "idleSeconds": ProcessInfo.processInfo.systemUptime - startUptime,
        ]
    }

    private func waitUntil(
        timeout: Duration,
        detail: String,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw HarnessError.timedOut(detail)
    }

    private func waitUntilAsync(
        timeout: Duration,
        detail: String,
        condition: @escaping @Sendable () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw HarnessError.timedOut(detail)
    }

    private func jsonLine(_ object: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        data.append(0x0A)
        return data
    }

    private func write(_ object: [String: Any]) throws {
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: outputURL, options: .atomic)
    }
}

@MainActor
private final class MainThreadStallMonitor {
    struct Measurement {
        let maxStallMS: Double
        let sampleCount: Int
        let expectedIntervalMS: Double
        let observationSeconds: Double
    }

    private let interval: TimeInterval = 0.01
    private var timer: Timer?
    private var startedUptime: TimeInterval = 0
    private var lastUptime: TimeInterval = 0
    private var maxStallMS: Double = 0
    private var sampleCount = 0

    func start() {
        startedUptime = ProcessInfo.processInfo.systemUptime
        lastUptime = startedUptime
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    func stop() -> Measurement {
        sample()
        timer?.invalidate()
        timer = nil
        return Measurement(
            maxStallMS: maxStallMS,
            sampleCount: sampleCount,
            expectedIntervalMS: interval * 1_000,
            observationSeconds: ProcessInfo.processInfo.systemUptime - startedUptime
        )
    }

    private func sample() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastUptime
        lastUptime = now
        sampleCount = min(sampleCount + 1, 1_000_000)
        maxStallMS = max(maxStallMS, max(0, elapsed - interval) * 1_000)
    }
}

private actor LocalPipelineCountingQuotaLoader: QuotaLoading {
    struct Measurement: Sendable {
        let incrementalLoads: Int
        let forceFullScanTimes: [TimeInterval]
    }

    nonisolated let configuration: QuotaLoaderConfiguration
    private let base: QuotaSnapshotLoader
    private var incrementalLoads = 0
    private var forceFullScanTimes: [TimeInterval] = []

    init(base: QuotaSnapshotLoader) {
        self.base = base
        self.configuration = base.configuration
    }

    func load(changedURLs: [URL], forceFullScan: Bool) async -> QuotaLoadResult {
        if forceFullScan {
            if forceFullScanTimes.count < 8 {
                forceFullScanTimes.append(ProcessInfo.processInfo.systemUptime)
            }
        } else {
            incrementalLoads = min(incrementalLoads + 1, 16)
        }
        return await base.load(changedURLs: changedURLs, forceFullScan: forceFullScan)
    }

    func freshness(at now: Date) async -> QuotaFreshness {
        await base.freshness(at: now)
    }

    func markUncertain() async {
        await base.markUncertain()
    }

    func measurement() -> Measurement {
        Measurement(
            incrementalLoads: incrementalLoads,
            forceFullScanTimes: forceFullScanTimes
        )
    }
}
#endif
