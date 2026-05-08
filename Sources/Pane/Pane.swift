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

struct Pane: Identifiable, Equatable, Codable {
    let id: UUID
    var kind: Kind
    var title: String
    /// AI flavor for terminal panes spawned from a recognized AI CLI
    /// (claude-code, codex, gemini, …). `nil` for plain shells and for
    /// browser panes. Drives the per-space subtitle rows in the sidebar.
    var aiKind: AIKind?
    /// Working directory associated with this pane. Cached from the
    /// spawn-time `TerminalProcess.cwd` so the sidebar can show a path
    /// without holding a reference to the running process.
    var cwd: String?
    /// Per-pane browser state. Only meaningful when `kind == .browser`;
    /// encoded into JSON only in that case so terminal-pane payloads
    /// stay byte-identical to their pre-browser shape.
    var browser: BrowserState?

    enum Kind: String, Codable {
        case terminal
        case browser
    }

    struct BrowserState: Equatable, Codable {
        var url: String
        var owner: Owner

        enum Owner: Equatable {
            case agent(UUID)
            case free
        }
    }

    init(
        id: UUID = UUID(),
        kind: Kind,
        title: String = "",
        aiKind: AIKind? = nil,
        cwd: String? = nil,
        browser: BrowserState? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title.isEmpty ? Self.defaultTitle(for: kind) : title
        self.aiKind = aiKind
        self.cwd = cwd
        self.browser = browser
    }

    private static func defaultTitle(for kind: Kind) -> String {
        switch kind {
        case .terminal: "Terminal"
        case .browser: "Browser"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, aiKind, cwd, browser
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.kind = try c.decode(Kind.self, forKey: .kind)
        self.title = try c.decode(String.self, forKey: .title)
        self.aiKind = try c.decodeIfPresent(AIKind.self, forKey: .aiKind)
        self.cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        self.browser = try c.decodeIfPresent(BrowserState.self, forKey: .browser)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(aiKind, forKey: .aiKind)
        try c.encodeIfPresent(cwd, forKey: .cwd)
        // Only emit `browser` for browser panes — keeps terminal-pane JSON
        // byte-identical to its pre-browser shape.
        if kind == .browser {
            try c.encodeIfPresent(browser, forKey: .browser)
        }
    }
}

extension Pane.BrowserState.Owner: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, sessionId
    }

    private enum OwnerType: String, Codable {
        case agent, free
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(OwnerType.self, forKey: .type)
        switch type {
        case .agent:
            let sid = try c.decode(UUID.self, forKey: .sessionId)
            self = .agent(sid)
        case .free:
            self = .free
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .agent(let sid):
            try c.encode(OwnerType.agent, forKey: .type)
            try c.encode(sid, forKey: .sessionId)
        case .free:
            try c.encode(OwnerType.free, forKey: .type)
        }
    }
}
