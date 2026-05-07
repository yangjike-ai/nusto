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

import Foundation

@MainActor
final class StreamObserver {
    weak var store: ContextInventoryStore?
    weak var subagentStore: SubagentRunStore?
    /// Returns the current model label for the parent pane (for subagent dispatch fallback).
    var parentModelProvider: (() -> String?)?
    private var buffer = ""
    private var fileHandleSource: DispatchSourceRead?

    init(store: ContextInventoryStore, subagentStore: SubagentRunStore? = nil) {
        self.store = store
        self.subagentStore = subagentStore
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
            guard let event = ClaudeStreamParser.parseLine(line) else { continue }
            switch event {
            case .subagentDispatch(let d):
                subagentStore?.ingestDispatch(d, parentModelLabel: parentModelProvider?())
            case .subagentResult(let r):
                subagentStore?.ingestResult(r)
            default:
                store?.ingest(event)
            }
        }
    }
}
