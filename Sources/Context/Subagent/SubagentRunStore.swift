// Sources/Context/Subagent/SubagentRunStore.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine

@MainActor
final class SubagentRunStore: ObservableObject {
    @Published private(set) var runs: [SubagentRun] = []
    @Published private(set) var hasEverHadRuns: Bool = false

    var runningCount: Int { runs.filter { $0.status == .running }.count }
    var totalCount: Int { runs.count }

    func ingestDispatch(_ d: SubagentDispatch, parentModelLabel: String?) {
        // Resolution: input.model wins; else parent; else "—".
        let label: String
        if let m = d.modelOverride, !m.isEmpty { label = m }
        else if let p = parentModelLabel, !p.isEmpty { label = p }
        else { label = "—" }

        let run = SubagentRun(
            id: d.id,
            type: d.subagentType,
            modelLabel: label,
            description: d.description,
            startedAt: d.timestamp,
            finishedAt: nil,
            isError: false
        )
        // Replace if same id already exists (parser idempotency).
        if let idx = runs.firstIndex(where: { $0.id == run.id }) {
            runs[idx] = run
        } else {
            runs.insert(run, at: 0)
        }
        hasEverHadRuns = true
        sort()
    }

    func ingestResult(_ r: SubagentResult) {
        guard let idx = runs.firstIndex(where: { $0.id == r.id }) else { return }
        runs[idx].finishedAt = r.timestamp
        runs[idx].isError = r.isError
        sort()
    }

    func reset() {
        runs = []
        hasEverHadRuns = false
    }

    private func sort() {
        runs.sort { a, b in
            // running first
            if a.status == .running && b.status != .running { return true }
            if a.status != .running && b.status == .running { return false }
            // among running: newest startedAt first
            if a.status == .running && b.status == .running {
                return a.startedAt > b.startedAt
            }
            // among completed: newest finishedAt first
            return (a.finishedAt ?? a.startedAt) > (b.finishedAt ?? b.startedAt)
        }
    }
}
