// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import OSLog

enum PerformanceSignposts {
    static let log = OSLog(subsystem: "ai.nusto.app", category: "PerformanceGate")
    static let switchBegin = StaticString("workspace_switch_begin")
    static let usableInput = StaticString("workspace_switch_usable_input")
}

struct PerformanceSwitchGenerationTracker {
    private(set) var generation: UInt64 = 0
    private var pending: (paneId: UUID, generation: UInt64)?

    mutating func begin(targetPaneId: UUID) -> UInt64 {
        generation &+= 1
        pending = (targetPaneId, generation)
        return generation
    }

    func pendingGeneration(for paneId: UUID) -> UInt64? {
        guard pending?.paneId == paneId else { return nil }
        return pending?.generation
    }

    mutating func acceptedInput(paneId: UUID, generation: UInt64) -> Bool {
        guard pending?.paneId == paneId, pending?.generation == generation else {
            return false
        }
        pending = nil
        return true
    }
}

struct PerformanceSwitchInputToken {
    let paneId: UUID
    let generation: UInt64
}

@MainActor
final class PerformanceSwitchTelemetry {
    static let shared = PerformanceSwitchTelemetry()

    private var tracker = PerformanceSwitchGenerationTracker()
    private var signpostIds: [UInt64: OSSignpostID] = [:]

    @discardableResult
    func begin(targetPaneId: UUID) -> UInt64 {
        let generation = tracker.begin(targetPaneId: targetPaneId)
        let signpostId = OSSignpostID(log: PerformanceSignposts.log)
        signpostIds[generation] = signpostId
        os_signpost(
            .event,
            log: PerformanceSignposts.log,
            name: PerformanceSignposts.switchBegin,
            signpostID: signpostId,
            "generation=%llu pane=%{public}s",
            generation,
            targetPaneId.uuidString
        )
        return generation
    }

    func pendingInputToken(forSurface surface: UnsafeMutableRawPointer) -> PerformanceSwitchInputToken? {
        guard let paneId = PaneTerminalRegistry.shared.paneId(forSurface: surface),
              let generation = tracker.pendingGeneration(for: paneId) else { return nil }
        return PerformanceSwitchInputToken(paneId: paneId, generation: generation)
    }

    func usableInputAccepted(_ token: PerformanceSwitchInputToken) {
        guard tracker.acceptedInput(paneId: token.paneId, generation: token.generation),
              let signpostId = signpostIds.removeValue(forKey: token.generation) else { return }
        os_signpost(
            .event,
            log: PerformanceSignposts.log,
            name: PerformanceSignposts.usableInput,
            signpostID: signpostId,
            "generation=%llu pane=%{public}s",
            token.generation,
            token.paneId.uuidString
        )
    }
}
