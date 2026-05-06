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
