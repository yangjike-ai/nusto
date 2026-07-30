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

/// Per-browser-pane footer strip: owner swatch slot + navigation buttons +
/// URL row. Mirrors `PaneFooterBar` styling primitives (purple strokeBorder
/// + ultraThinMaterial backdrop).
struct BrowserFooterBar: View {
    let pane: Pane

    @EnvironmentObject private var appModel: AppModel
    @ObservedObject private var registry: BrowserRegistry = .shared
    @ObservedObject private var aiRegistry: PaneAIRegistry = .shared
    @StateObject private var observer = BrowserFooterObserver()

    var body: some View {
        HStack(spacing: 8) {
            // Owner swatch slot — visible 3pt hue bar when bonded, blank
            // when free. The 12pt frame doubles as the right-click target
            // for the owner context menu so users don't have to land on
            // the 3pt line itself.
            OwnerSwatch(owner: pane.browser?.owner ?? .free)
                .frame(width: 12, alignment: .leading)
                .contentShape(Rectangle())
                .contextMenu {
                    OwnerContextMenu(
                        pane: pane,
                        availableAgents: availableAgents,
                        onHand: { sid in
                            appModel.workspaces.updatePaneBrowserOwner(
                                paneId: pane.id,
                                owner: .agent(sid)
                            )
                        },
                        onRelease: {
                            appModel.workspaces.updatePaneBrowserOwner(
                                paneId: pane.id,
                                owner: .free
                            )
                        }
                    )
                }

            NavigationButtons(
                canGoBack: observer.canGoBack,
                canGoForward: observer.canGoForward,
                onBack: { registry.webView(for: pane.id)?.goBack() },
                onForward: { registry.webView(for: pane.id)?.goForward() },
                onReload: { registry.webView(for: pane.id)?.reload() }
            )

            URLRow(url: observer.url) { result in
                if let url = URL(string: result),
                   let webView = registry.webView(for: pane.id) {
                    webView.load(URLRequest(url: url))
                }
            }
        }
        .padding(.horizontal, 10)
        .background(Color.black.opacity(0.40))
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1),
            alignment: .top
        )
        .overlay(alignment: .top) {
            BondingTopAccent(pane: pane)
        }
        .overlay(alignment: .top) {
            LoadingStripe(isLoading: observer.isLoading)
        }
        .frame(height: 24)
        .onChange(of: registry.webView(for: pane.id)) { newWebView in
            if let wv = newWebView { observer.attach(wv) }
        }
        .onAppear {
            if let wv = registry.webView(for: pane.id) { observer.attach(wv) }
        }
    }

    /// Active AI sessions in the workspace that owns this browser pane,
    /// ordered by tab then left-to-right tree position so the menu's
    /// `T1` / `T2` labels match the visual layout. Flattens across all
    /// tabs of the workspace (not just the active one) so agents in
    /// non-active tabs are still visible. The label format mirrors the
    /// spec's example ("claude (T1)"). Falls back to a UUID-tail label
    /// if the registry doesn't expose an `aiKind` for the pane.
    private var availableAgents: [OwnerContextMenu.AvailableAgent] {
        guard let workspace = appModel.workspaces.workspaces.first(where: { ws in
            ws.tabs.contains(where: { $0.paneTree.allPaneIds.contains(pane.id) })
        }) else { return [] }
        var out: [OwnerContextMenu.AvailableAgent] = []
        var idx = 0
        for tab in workspace.tabs {
            for paneId in tab.paneTree.allPaneIds {
                guard let sessionId = aiRegistry.aiSessionId(for: paneId) else { continue }
                let kindLabel = aiRegistry.aiKindByPaneId[paneId]?.displayName
                    ?? String(paneId.uuidString.prefix(4))
                let label = "\(kindLabel) (T\(idx + 1))"
                out.append(.init(sessionId: sessionId, label: label))
                idx += 1
            }
        }
        return out
    }
}

/// 1.5pt indeterminate bar that slides left-to-right while the page is
/// loading. Stays in the view hierarchy at opacity 0 when idle so the
/// footer never reflows. Cyan to mirror `PaneProgressLine`.
private struct LoadingStripe: View {
    let isLoading: Bool
    @State private var phase: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let stripeWidth: CGFloat = geo.size.width * 0.3
            Rectangle()
                .fill(Palette.cyan.opacity(0.55))
                .frame(width: stripeWidth, height: 1.5)
                .offset(x: phase * (geo.size.width + stripeWidth) - stripeWidth)
                .opacity(isLoading ? 1 : 0)
                .animation(.linear(duration: 0.25), value: isLoading)
        }
        .frame(height: 1.5)
        .onChange(of: isLoading) { newValue in
            if newValue {
                phase = 0
                withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
        }
    }
}

/// 2pt hue-colored line at the top edge of the footer when this
/// browser pane is bonded to an agent. Mirrors the terminal's
/// link-icon hue to make the pairing readable across panes.
private struct BondingTopAccent: View {
    let pane: Pane

    var body: some View {
        if case .agent(let sid) = pane.browser?.owner {
            Rectangle()
                .fill(SessionHue.color(for: sid))
                .frame(height: 2)
        }
    }
}

/// Owns the KVO observers on a `WKWebView` and republishes the pieces
/// the footer cares about. Lives as a `@StateObject` next to the footer
/// view so SwiftUI tracks `@Published` mutations.
///
/// WKWebView's KVO change notifications fire on the main thread (WebKit
/// only mutates webview state from main), so each observer reads the
/// new value and writes the @Published mirror inside
/// `MainActor.assumeIsolated` — the strict-concurrency checker can't
/// see the runtime invariant on its own.
@MainActor
final class BrowserFooterObserver: ObservableObject {
    @Published var url: String = ""
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false

    private var observers: [NSKeyValueObservation] = []

    func attach(_ webView: WKWebView) {
        observers.forEach { $0.invalidate() }
        observers = [
            webView.observe(\.url, options: [.initial, .new]) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    self?.url = wv.url?.absoluteString ?? ""
                }
            },
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    self?.canGoBack = wv.canGoBack
                }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    self?.canGoForward = wv.canGoForward
                }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    self?.isLoading = wv.isLoading
                }
            }
        ]
    }

    deinit {
        observers.forEach { $0.invalidate() }
    }
}
