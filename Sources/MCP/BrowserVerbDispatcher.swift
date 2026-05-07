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

/// Routes JSON-RPC verb calls to the right `BrowserPane` (via its pane id),
/// applying the ownership rules from the spec. T24 only resolves the id and
/// implements `browser_list`; navigation/DOM verbs land in T25-T27.
@MainActor
struct BrowserVerbDispatcher {
    weak var registry: BrowserRegistry?
    weak var workspaceController: WorkspaceController?
    weak var aiRegistry: PaneAIRegistry?

    /// JSON-RPC error codes used by resolution failures. -32100 is reserved
    /// for the auto-spawn signal: callers (T25) catch it specifically and
    /// invoke `WorkspaceController.spawnBrowserPane`. The other codes
    /// surface as plain errors to the agent.
    enum ResolveErrorCode {
        static let browserIdNotFound = -32000
        static let noCallerSession = -32001
        static let noBondedBrowser = -32002
        static let autoSpawnRequired = -32100
    }

    enum Resolution: Equatable {
        case ok(UUID)
        case err(JSONRPCError)

        static func == (lhs: Resolution, rhs: Resolution) -> Bool {
            switch (lhs, rhs) {
            case (.ok(let a), .ok(let b)): return a == b
            case (.err(let a), .err(let b)): return a.code == b.code
            default: return false
            }
        }
    }

    /// Pick the target browser pane id for a verb call.
    ///
    /// Order of resolution (per spec):
    /// 1. Explicit `browser_id` wins. Must be a UUID and must point at an
    ///    actual browser pane currently in the registry.
    /// 2. No explicit id → use the caller's bonded browser (any browser
    ///    pane whose `owner == .agent(callerSessionId)`).
    /// 3. No bonded browser → only `browser_navigate` triggers auto-spawn;
    ///    every other method returns `no_bonded_browser`.
    func resolveBrowserPaneId(
        callerSessionId: UUID?,
        explicitId: String?,
        method: String
    ) -> Resolution {
        if let raw = explicitId {
            guard let uuid = UUID(uuidString: raw) else {
                return .err(JSONRPCError(
                    code: ResolveErrorCode.browserIdNotFound,
                    message: "browser_id is not a valid UUID"
                ))
            }
            if registry?.webView(for: uuid) != nil {
                return .ok(uuid)
            }
            // Even without a registry attached we can fall through to
            // workspace lookup; some clients may want to address browser
            // panes that aren't yet realized in the WKWebView registry.
            if bondedBrowserPaneId(byId: uuid) != nil {
                return .ok(uuid)
            }
            return .err(JSONRPCError(
                code: ResolveErrorCode.browserIdNotFound,
                message: "browser_id not found"
            ))
        }

        guard let sid = callerSessionId else {
            return .err(JSONRPCError(
                code: ResolveErrorCode.noCallerSession,
                message: "no agent session id and no explicit browser_id"
            ))
        }

        if let bonded = bondedBrowserPaneId(forSession: sid) {
            return .ok(bonded)
        }

        if method == "browser_navigate" {
            return .err(JSONRPCError(
                code: ResolveErrorCode.autoSpawnRequired,
                message: "auto_spawn_required"
            ))
        }

        return .err(JSONRPCError(
            code: ResolveErrorCode.noBondedBrowser,
            message: "no_bonded_browser"
        ))
    }

    /// Walks every workspace's pane tree looking for the browser pane
    /// bonded to `sid`. Returns the first match — v1 keeps one bonded
    /// browser per session.
    private func bondedBrowserPaneId(forSession sid: UUID) -> UUID? {
        guard let workspaces = workspaceController?.workspaces else { return nil }
        var found: UUID?
        for ws in workspaces {
            BrowserVerbDispatcher.walkLeaves(in: ws.paneTree.root) { pane in
                guard found == nil,
                      pane.kind == .browser,
                      case .agent(let owner) = pane.browser?.owner,
                      owner == sid
                else { return }
                found = pane.id
            }
            if found != nil { break }
        }
        return found
    }

    /// Returns the pane id if it exists as a browser-kind leaf in any
    /// workspace. Used as a fallback when the WKWebView registry hasn't
    /// realized the pane yet (e.g. workspace just restored).
    private func bondedBrowserPaneId(byId id: UUID) -> UUID? {
        guard let workspaces = workspaceController?.workspaces else { return nil }
        for ws in workspaces {
            for paneId in ws.paneTree.allPaneIds where paneId == id {
                var match: UUID?
                BrowserVerbDispatcher.walkLeaves(in: ws.paneTree.root) { pane in
                    if pane.id == id, pane.kind == .browser {
                        match = pane.id
                    }
                }
                if let match { return match }
            }
        }
        return nil
    }

    private static func walkLeaves(in node: PaneNode, _ visit: (Pane) -> Void) {
        switch node {
        case .leaf(let p): visit(p)
        case .split(_, _, let l, let r):
            walkLeaves(in: l, visit)
            walkLeaves(in: r, visit)
        }
    }

    /// JSON-RPC method dispatch. T24 only wires `browser_list`; all other
    /// methods return `Method not found`. T25/T26/T27 fill in navigation,
    /// DOM, and console verbs.
    func dispatch(
        method: String,
        params: [String: AnyCodable]?,
        id: Int?,
        callerSessionId: UUID?
    ) async -> JSONRPCResponse {
        switch method {
        case "browser_list":
            return browserList(id: id, callerSessionId: callerSessionId)
        default:
            return JSONRPCResponse(
                id: id, result: nil,
                error: JSONRPCError(code: -32601, message: "Method not found: \(method)")
            )
        }
    }

    /// Returns one entry per browser pane in the caller's workspace.
    /// Each entry: { id, url, title, owner, paired_terminal_id?, focused }.
    /// "Caller's workspace" = the workspace that contains the caller's
    /// terminal pane. With no caller session id, returns every browser
    /// across all workspaces (used by tools that ride the socket without
    /// an agent context).
    private func browserList(id: Int?, callerSessionId: UUID?) -> JSONRPCResponse {
        guard let workspaces = workspaceController?.workspaces else {
            return JSONRPCResponse(id: id, result: AnyCodable([] as [Any]))
        }

        var entries: [[String: Any]] = []
        let targetWorkspaces: [Workspace]
        if let sid = callerSessionId,
           let ws = workspaces.first(where: { $0.paneTree.allPaneIds.contains(sid) })
        {
            targetWorkspaces = [ws]
        } else {
            targetWorkspaces = workspaces
        }

        for ws in targetWorkspaces {
            let focused = ws.paneTree.focusedPaneId
            BrowserVerbDispatcher.walkLeaves(in: ws.paneTree.root) { pane in
                guard pane.kind == .browser else { return }
                var entry: [String: Any] = [
                    "id": pane.id.uuidString,
                    "url": pane.browser?.url ?? "",
                    "title": pane.title,
                    "focused": focused == pane.id
                ]
                switch pane.browser?.owner {
                case .agent(let s):
                    entry["owner"] = "agent"
                    entry["paired_terminal_id"] = s.uuidString
                case .free:
                    entry["owner"] = "free"
                case .none:
                    entry["owner"] = "free"
                }
                entries.append(entry)
            }
        }

        return JSONRPCResponse(id: id, result: AnyCodable(entries))
    }
}
