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

import SwiftUI
import WebKit

struct BrowserPane: NSViewRepresentable {
    let pane: Pane
    let onWebViewReady: (WKWebView) -> Void
    let onCommandClickURL: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCommandClickURL: onCommandClickURL)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // WKProcessPool is a no-op since macOS 12 — all WKWebViews
        // already share a single process pool by default.
        // T27: capture console.* calls into window.__nustoConsole so the
        // `browser_console_logs` verb can drain them later. Main-frame-only
        // because cross-origin iframes can't reach `window.__nustoConsole`
        // anyway and we don't want their console traffic mixed in.
        let consoleScript = WKUserScript(
            source: ConsoleBuffer.injectionScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        config.userContentController.addUserScript(consoleScript)
        let webView = WKWebView(frame: .zero, configuration: config)
        // Defensive: SwiftUI's NSViewRepresentable normally resizes
        // wrapped NSViews via its hosting view, but in narrow / quickly-
        // resized pane situations the WKWebView would sometimes render
        // at a stale fixed size (visible as a centered gray block instead
        // of the loaded page). Setting an explicit autoresizing mask
        // makes the webview always track its parent's bounds.
        webView.autoresizingMask = [.width, .height]
        if #available(macOS 13.3, *) {
            webView.isInspectable = true
        }
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        if let urlString = pane.browser?.url, let url = URL(string: urlString) {
            webView.load(URLRequest(url: url))
        }
        DispatchQueue.main.async { onWebViewReady(webView) }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        // Updates handled via BrowserRegistry — Task 3 wires this.
    }

    /// Owns navigation + UI delegation for a single `WKWebView`.
    /// `@MainActor` because both delegate protocols are invoked on the
    /// main thread by WebKit and we touch SwiftUI-bound closures.
    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let onCommandClickURL: (URL) -> Void

        init(onCommandClickURL: @escaping (URL) -> Void) {
            self.onCommandClickURL = onCommandClickURL
        }

        // T17 — target=_blank / window.open: don't spawn a separate
        // WKWebView; load the URL into the existing pane instead.
        // Returning `nil` tells WebKit "no popup view created".
        func webView(_ webView: WKWebView,
                     createWebViewWith config: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        // T18 — ⌘+click on a link: cancel the current navigation and ask
        // the workspace to split out a new free browser pane carrying
        // that URL. Plain clicks fall through to .allow.
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated,
               navigationAction.modifierFlags.contains(.command),
               let url = navigationAction.request.url {
                decisionHandler(.cancel)
                onCommandClickURL(url)
            } else {
                decisionHandler(.allow)
            }
        }
    }
}
