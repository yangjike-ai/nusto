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

import AppKit
import Foundation
import WebKit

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

    /// Walks every workspace's pane tree (all tabs, not just the active
    /// one) looking for the browser pane bonded to `sid`. Returns the
    /// first match — v1 keeps one bonded browser per session.
    private func bondedBrowserPaneId(forSession sid: UUID) -> UUID? {
        guard let workspaces = workspaceController?.workspaces else { return nil }
        var found: UUID?
        outer: for ws in workspaces {
            for tab in ws.tabs {
                BrowserVerbDispatcher.walkLeaves(in: tab.paneTree.root) { pane in
                    guard found == nil,
                          pane.kind == .browser,
                          case .agent(let owner) = pane.browser?.owner,
                          owner == sid
                    else { return }
                    found = pane.id
                }
                if found != nil { break outer }
            }
        }
        return found
    }

    /// Returns the pane id if it exists as a browser-kind leaf in any
    /// workspace (all tabs, not just the active one). Used as a fallback
    /// when the WKWebView registry hasn't realized the pane yet (e.g.
    /// workspace just restored).
    private func bondedBrowserPaneId(byId id: UUID) -> UUID? {
        guard let workspaces = workspaceController?.workspaces else { return nil }
        for ws in workspaces {
            for tab in ws.tabs {
                var match: UUID?
                BrowserVerbDispatcher.walkLeaves(in: tab.paneTree.root) { pane in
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
        case .split(_, _, _, let l, let r):
            walkLeaves(in: l, visit)
            walkLeaves(in: r, visit)
        }
    }

    /// JSON-RPC method dispatch. Routes each verb to its handler and
    /// returns the framed JSON-RPC response.
    ///
    /// Resolution policy lives in `resolveBrowserPaneId`; verbs that
    /// don't need a pane (`browser_list`) bypass it, and `browser_navigate`
    /// catches the auto-spawn sentinel to create a new bonded pane.
    func dispatch(
        method: String,
        params: [String: AnyCodable]?,
        id: Int?,
        callerSessionId: UUID?
    ) async -> JSONRPCResponse {
        switch method {
        case "browser_list":
            return browserList(id: id, callerSessionId: callerSessionId)
        case "browser_navigate":
            return await browserNavigate(id: id, params: params, callerSessionId: callerSessionId)
        case "browser_back":
            return resolveAndCallVoid(id: id, params: params, callerSessionId: callerSessionId,
                                      method: method) { $0.goBack() }
        case "browser_forward":
            return resolveAndCallVoid(id: id, params: params, callerSessionId: callerSessionId,
                                      method: method) { $0.goForward() }
        case "browser_reload":
            return resolveAndCallVoid(id: id, params: params, callerSessionId: callerSessionId,
                                      method: method) { $0.reload() }
        case "browser_url":
            return browserURL(id: id, params: params, callerSessionId: callerSessionId)
        case "browser_title":
            return browserTitle(id: id, params: params, callerSessionId: callerSessionId)
        case "browser_snapshot":
            return await browserSnapshot(id: id, params: params, callerSessionId: callerSessionId)
        case "browser_click":
            return await browserClick(id: id, params: params, callerSessionId: callerSessionId)
        case "browser_fill":
            return await browserFill(id: id, params: params, callerSessionId: callerSessionId)
        case "browser_evaluate":
            return await browserEvaluate(id: id, params: params, callerSessionId: callerSessionId)
        case "browser_screenshot":
            return await browserScreenshot(id: id, params: params, callerSessionId: callerSessionId)
        case "browser_console_logs":
            return await browserConsoleLogs(id: id, params: params, callerSessionId: callerSessionId)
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
           let ws = workspaces.first(where: { $0.tabs.contains(where: { $0.paneTree.allPaneIds.contains(sid) }) })
        {
            targetWorkspaces = [ws]
        } else {
            targetWorkspaces = workspaces
        }

        for ws in targetWorkspaces {
            for tab in ws.tabs {
                let focused = tab.paneTree.focusedPaneId
                BrowserVerbDispatcher.walkLeaves(in: tab.paneTree.root) { pane in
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
        }

        return JSONRPCResponse(id: id, result: AnyCodable(entries))
    }

    // MARK: - Navigation verbs (T25)

    /// `browser_navigate(url, browser_id?)` — load `url` in the resolved
    /// pane. If the caller has no bonded browser yet, auto-spawn a new
    /// browser pane next to the caller's terminal and bond it.
    private func browserNavigate(
        id: Int?, params: [String: AnyCodable]?, callerSessionId: UUID?
    ) async -> JSONRPCResponse {
        let url = stringParam(params, "url") ?? ""
        let explicitId = stringParam(params, "browser_id")
        let resolution = resolveBrowserPaneId(
            callerSessionId: callerSessionId,
            explicitId: explicitId,
            method: "browser_navigate"
        )
        switch resolution {
        case .ok(let paneId):
            guard let webView = registry?.webView(for: paneId) else {
                return errorResponse(id, code: -32004, message: "no_webview")
            }
            if let parsed = URL(string: url) {
                webView.load(URLRequest(url: parsed))
            } else {
                return errorResponse(id, code: -32602, message: "invalid_url")
            }
            return successResponse(id, ["browser_id": paneId.uuidString, "url": url])
        case .err(let err) where err.code == ResolveErrorCode.autoSpawnRequired:
            guard let sid = callerSessionId,
                  let workspaceController,
                  findTerminalForSession(sid) != nil
            else {
                return errorResponse(id, code: -32001, message: "no_caller_terminal")
            }
            // v1: caller's terminal id is the session id (paneId == sid).
            guard let newId = workspaceController.spawnBrowserPane(
                near: sid, url: url, owner: .agent(sid)
            ) else {
                return errorResponse(id, code: -32003, message: "spawn_failed")
            }
            // The new BrowserPane.makeNSView loads `url` via its
            // configured `pane.browser?.url`; we don't need to call
            // `webView.load` explicitly here.
            return successResponse(id, ["browser_id": newId.uuidString, "url": url])
        case .err(let err):
            return JSONRPCResponse(id: id, result: nil, error: err)
        }
    }

    /// Returns the live WKWebView's URL when registered; falls back to
    /// the workspace's persisted pane URL otherwise so callers see
    /// something sensible right after restore (before `makeNSView`).
    private func browserURL(
        id: Int?, params: [String: AnyCodable]?, callerSessionId: UUID?
    ) -> JSONRPCResponse {
        switch resolve(params: params, callerSessionId: callerSessionId, method: "browser_url") {
        case .ok(let paneId):
            if let webView = registry?.webView(for: paneId),
               let live = webView.url?.absoluteString
            {
                return successResponse(id, ["url": live])
            }
            return successResponse(id, ["url": paneURL(for: paneId) ?? ""])
        case .err(let err):
            return JSONRPCResponse(id: id, result: nil, error: err)
        }
    }

    /// Returns the live WKWebView title when registered; falls back to
    /// the persisted pane title.
    private func browserTitle(
        id: Int?, params: [String: AnyCodable]?, callerSessionId: UUID?
    ) -> JSONRPCResponse {
        switch resolve(params: params, callerSessionId: callerSessionId, method: "browser_title") {
        case .ok(let paneId):
            if let webView = registry?.webView(for: paneId),
               let live = webView.title, !live.isEmpty
            {
                return successResponse(id, ["title": live])
            }
            return successResponse(id, ["title": paneTitle(for: paneId) ?? ""])
        case .err(let err):
            return JSONRPCResponse(id: id, result: nil, error: err)
        }
    }

    // MARK: - DOM verbs (T26)

    /// Walks the live DOM via `AccessibilitySnapshot.buildTreeJS` and
    /// returns the parsed tree. The JS marks each visited element with
    /// `data-nusto-ref` so subsequent click/fill calls find the same
    /// element without re-snapshotting.
    private func browserSnapshot(
        id: Int?, params: [String: AnyCodable]?, callerSessionId: UUID?
    ) async -> JSONRPCResponse {
        switch resolve(params: params, callerSessionId: callerSessionId, method: "browser_snapshot") {
        case .ok(let paneId):
            guard let webView = registry?.webView(for: paneId) else {
                return errorResponse(id, code: -32004, message: "no_webview")
            }
            let raw = await evaluateJS(webView: webView, AccessibilitySnapshot.buildTreeJS)
            guard case .ok(let value) = raw else {
                return errorResponse(id, code: -32010, message: "evaluate_error")
            }
            // The JS returns a JSON string; decode into Any so JSONRPC
            // can encode it back.
            guard let json = value as? String,
                  let data = json.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            else {
                return successResponse(id, ["tree": NSNull()])
            }
            return successResponse(id, ["tree": parsed])
        case .err(let err):
            return JSONRPCResponse(id: id, result: nil, error: err)
        }
    }

    /// Click an element previously surfaced by `browser_snapshot` via its
    /// `data-nusto-ref` attribute.
    private func browserClick(
        id: Int?, params: [String: AnyCodable]?, callerSessionId: UUID?
    ) async -> JSONRPCResponse {
        guard let ref = stringParam(params, "ref") else {
            return errorResponse(id, code: -32602, message: "missing ref")
        }
        switch resolve(params: params, callerSessionId: callerSessionId, method: "browser_click") {
        case .ok(let paneId):
            guard let webView = registry?.webView(for: paneId) else {
                return errorResponse(id, code: -32004, message: "no_webview")
            }
            let escaped = jsString(ref)
            let js = "(function(){var el=document.querySelector('[data-nusto-ref=\(escaped)]');if(!el)return false;el.click();return true;})()"
            let result = await evaluateJS(webView: webView, js)
            switch result {
            case .ok(let value):
                let clicked = (value as? Bool) ?? false
                return successResponse(id, ["clicked": clicked])
            case .err:
                return errorResponse(id, code: -32010, message: "evaluate_error")
            }
        case .err(let err):
            return JSONRPCResponse(id: id, result: nil, error: err)
        }
    }

    /// Set `.value` on `<input>` / `<textarea>` matched by `ref` and fire
    /// `input` + `change` so React-style controlled components observe
    /// the change.
    private func browserFill(
        id: Int?, params: [String: AnyCodable]?, callerSessionId: UUID?
    ) async -> JSONRPCResponse {
        guard let ref = stringParam(params, "ref") else {
            return errorResponse(id, code: -32602, message: "missing ref")
        }
        let text = stringParam(params, "text") ?? ""
        switch resolve(params: params, callerSessionId: callerSessionId, method: "browser_fill") {
        case .ok(let paneId):
            guard let webView = registry?.webView(for: paneId) else {
                return errorResponse(id, code: -32004, message: "no_webview")
            }
            let js = """
            (function(){
                var el = document.querySelector('[data-nusto-ref=\(jsString(ref))]');
                if (!el) return false;
                el.value = \(jsString(text));
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
                return true;
            })()
            """
            let result = await evaluateJS(webView: webView, js)
            switch result {
            case .ok(let value):
                let filled = (value as? Bool) ?? false
                return successResponse(id, ["filled": filled])
            case .err:
                return errorResponse(id, code: -32010, message: "evaluate_error")
            }
        case .err(let err):
            return JSONRPCResponse(id: id, result: nil, error: err)
        }
    }

    /// Run arbitrary JS via `evaluateJavaScript`. Errors come back as a
    /// JSON-RPC `evaluate_error` so the caller can distinguish them from
    /// resolution failures.
    private func browserEvaluate(
        id: Int?, params: [String: AnyCodable]?, callerSessionId: UUID?
    ) async -> JSONRPCResponse {
        guard let js = stringParam(params, "js") else {
            return errorResponse(id, code: -32602, message: "missing js")
        }
        switch resolve(params: params, callerSessionId: callerSessionId, method: "browser_evaluate") {
        case .ok(let paneId):
            guard let webView = registry?.webView(for: paneId) else {
                return errorResponse(id, code: -32004, message: "no_webview")
            }
            switch await evaluateJS(webView: webView, js) {
            case .ok(let value):
                return successResponse(id, ["result": value as Any])
            case .err(let message):
                return errorResponse(id, code: -32010, message: "evaluate_error: \(message)")
            }
        case .err(let err):
            return JSONRPCResponse(id: id, result: nil, error: err)
        }
    }

    /// `WKWebView.takeSnapshot` returning PNG (default) or JPEG bytes
    /// base64-encoded. Format defaults to PNG when omitted or unknown.
    private func browserScreenshot(
        id: Int?, params: [String: AnyCodable]?, callerSessionId: UUID?
    ) async -> JSONRPCResponse {
        let format = (stringParam(params, "format") ?? "png").lowercased()
        switch resolve(params: params, callerSessionId: callerSessionId, method: "browser_screenshot") {
        case .ok(let paneId):
            guard let webView = registry?.webView(for: paneId) else {
                return errorResponse(id, code: -32004, message: "no_webview")
            }
            let snapshotConfig = WKSnapshotConfiguration()
            let image: NSImage? = await withCheckedContinuation { cont in
                webView.takeSnapshot(with: snapshotConfig) { img, _ in
                    cont.resume(returning: img)
                }
            }
            guard let image,
                  let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff)
            else {
                return errorResponse(id, code: -32011, message: "snapshot_failed")
            }
            let data: Data?
            if format == "jpeg" || format == "jpg" {
                data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
            } else {
                data = rep.representation(using: .png, properties: [:])
            }
            guard let imageData = data else {
                return errorResponse(id, code: -32011, message: "encode_failed")
            }
            let outFormat = (format == "jpeg" || format == "jpg") ? "jpeg" : "png"
            return successResponse(id, [
                "data": imageData.base64EncodedString(),
                "format": outFormat
            ])
        case .err(let err):
            return JSONRPCResponse(id: id, result: nil, error: err)
        }
    }

    // MARK: - Console buffer (T27)

    /// Drain `window.__nustoConsole` entries newer than `since` (millis
    /// since epoch). When `since` is omitted, returns the full buffer.
    private func browserConsoleLogs(
        id: Int?, params: [String: AnyCodable]?, callerSessionId: UUID?
    ) async -> JSONRPCResponse {
        let since: Double = (params?["since"]?.value as? Double)
            ?? Double(params?["since"]?.value as? Int ?? 0)
        switch resolve(params: params, callerSessionId: callerSessionId, method: "browser_console_logs") {
        case .ok(let paneId):
            guard let webView = registry?.webView(for: paneId) else {
                return errorResponse(id, code: -32004, message: "no_webview")
            }
            let js = "JSON.stringify((window.__nustoConsole || []).filter(function(e){return e.ts > \(since);}))"
            switch await evaluateJS(webView: webView, js) {
            case .ok(let value):
                guard let json = value as? String,
                      let data = json.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
                else {
                    return successResponse(id, ["entries": [] as [Any]])
                }
                return successResponse(id, ["entries": parsed])
            case .err:
                return errorResponse(id, code: -32010, message: "evaluate_error")
            }
        case .err(let err):
            return JSONRPCResponse(id: id, result: nil, error: err)
        }
    }

    // MARK: - Helpers

    /// Resolve `browser_id` from params (explicit or implicit via session)
    /// for verbs that always need a pane id.
    private func resolve(
        params: [String: AnyCodable]?, callerSessionId: UUID?, method: String
    ) -> Resolution {
        resolveBrowserPaneId(
            callerSessionId: callerSessionId,
            explicitId: stringParam(params, "browser_id"),
            method: method
        )
    }

    /// Resolve + invoke a void main-actor closure on the matched
    /// WKWebView. Used by back/forward/reload.
    private func resolveAndCallVoid(
        id: Int?,
        params: [String: AnyCodable]?,
        callerSessionId: UUID?,
        method: String,
        body: (WKWebView) -> Void
    ) -> JSONRPCResponse {
        switch resolve(params: params, callerSessionId: callerSessionId, method: method) {
        case .ok(let paneId):
            guard let webView = registry?.webView(for: paneId) else {
                return errorResponse(id, code: -32004, message: "no_webview")
            }
            body(webView)
            return successResponse(id, [:])
        case .err(let err):
            return JSONRPCResponse(id: id, result: nil, error: err)
        }
    }

    /// Look up the persisted pane URL across every workspace (all tabs,
    /// not just the active one). Used by `browser_url` as a fallback
    /// when the WKWebView isn't registered yet (right after restore).
    private func paneURL(for paneId: UUID) -> String? {
        guard let workspaces = workspaceController?.workspaces else { return nil }
        for ws in workspaces {
            for tab in ws.tabs {
                var url: String?
                BrowserVerbDispatcher.walkLeaves(in: tab.paneTree.root) { pane in
                    if pane.id == paneId { url = pane.browser?.url }
                }
                if url != nil { return url }
            }
        }
        return nil
    }

    /// Look up the persisted pane title across every workspace (all tabs).
    /// Mirror of `paneURL(for:)`.
    private func paneTitle(for paneId: UUID) -> String? {
        guard let workspaces = workspaceController?.workspaces else { return nil }
        for ws in workspaces {
            for tab in ws.tabs {
                var title: String?
                BrowserVerbDispatcher.walkLeaves(in: tab.paneTree.root) { pane in
                    if pane.id == paneId { title = pane.title }
                }
                if title != nil { return title }
            }
        }
        return nil
    }

    /// Search every workspace (all tabs) for a terminal pane whose id
    /// equals `sid`. In v1 the agent session id is the terminal pane id,
    /// so this is just a presence check; kept as a separate helper so
    /// the auto-spawn site reads cleanly and so v2 can refine the
    /// mapping without rewriting the call site.
    private func findTerminalForSession(_ sid: UUID) -> UUID? {
        guard let workspaces = workspaceController?.workspaces else { return nil }
        for ws in workspaces {
            for tab in ws.tabs {
                var match: UUID?
                BrowserVerbDispatcher.walkLeaves(in: tab.paneTree.root) { pane in
                    if pane.id == sid, pane.kind == .terminal {
                        match = pane.id
                    }
                }
                if let match { return match }
            }
        }
        return nil
    }

    /// Pull a `String` value out of a JSON-RPC params map.
    private func stringParam(_ params: [String: AnyCodable]?, _ key: String) -> String? {
        params?[key]?.value as? String
    }

    /// Quote a string for embedding as a JS string literal. Uses
    /// `JSONSerialization` so we get correct escaping for embedded
    /// quotes, backslashes, and unicode.
    private func jsString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: [value], options: [.fragmentsAllowed]
        ) else {
            return "\"\""
        }
        // The JSON encoding of a single-element array is `["..."]`; trim
        // the brackets and we're left with a quoted JS-safe literal.
        guard let s = String(data: data, encoding: .utf8) else { return "\"\"" }
        let trimmed = s.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return trimmed
    }

    /// Result wrapper around `evaluateJavaScript`; turns thrown errors
    /// into a string we can surface as `evaluate_error`. Splitting the
    /// success/failure path keeps the verb sites concise.
    ///
    /// `Any?` carrying the JS return value can't be checked for Sendable
    /// (its dynamic type is whatever the page returned: NSNumber, NSString,
    /// NSDictionary, NSArray, NSNull). The continuation hands the value
    /// straight back to the dispatcher on the main actor — no further
    /// hops — so the unchecked annotation reflects actual runtime safety.
    private enum EvalResult: @unchecked Sendable {
        case ok(Any?)
        case err(String)
    }

    /// Awaitable wrapper around `WKWebView.evaluateJavaScript`. Always
    /// resumes the continuation exactly once.
    private func evaluateJS(webView: WKWebView, _ js: String) async -> EvalResult {
        await withCheckedContinuation { cont in
            webView.evaluateJavaScript(js) { value, error in
                if let error {
                    cont.resume(returning: .err(error.localizedDescription))
                } else {
                    cont.resume(returning: .ok(value))
                }
            }
        }
    }

    /// Build a successful JSON-RPC response with `result` set to a JSON
    /// object built from `payload`.
    private func successResponse(_ id: Int?, _ payload: [String: Any]) -> JSONRPCResponse {
        JSONRPCResponse(id: id, result: AnyCodable(payload))
    }

    /// Build an error JSON-RPC response.
    private func errorResponse(_ id: Int?, code: Int, message: String) -> JSONRPCResponse {
        JSONRPCResponse(id: id, result: nil, error: JSONRPCError(code: code, message: message))
    }
}
