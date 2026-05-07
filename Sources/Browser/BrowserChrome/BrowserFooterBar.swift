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

    @ObservedObject private var registry: BrowserRegistry = .shared
    @StateObject private var observer = BrowserFooterObserver()
    @State private var showingEditPopover = false

    var body: some View {
        HStack(spacing: 8) {
            // Owner swatch slot — placeholder until T11.
            Color.clear.frame(width: 3)

            NavigationButtons(
                canGoBack: observer.canGoBack,
                canGoForward: observer.canGoForward,
                onBack: { registry.webView(for: pane.id)?.goBack() },
                onForward: { registry.webView(for: pane.id)?.goForward() },
                onReload: { registry.webView(for: pane.id)?.reload() }
            )

            URLRow(url: observer.url, onClick: { showingEditPopover = true })
                .popover(isPresented: $showingEditPopover, arrowEdge: .bottom) {
                    URLEditPopover(initial: observer.url) { result in
                        showingEditPopover = false
                        if let url = URL(string: result),
                           let webView = registry.webView(for: pane.id) {
                            webView.load(URLRequest(url: url))
                        }
                    }
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    Color(red: 160/255, green: 140/255, blue: 255/255).opacity(0.20),
                    lineWidth: 1
                )
        )
        .onChange(of: registry.webView(for: pane.id)) { newWebView in
            if let wv = newWebView { observer.attach(wv) }
        }
        .onAppear {
            if let wv = registry.webView(for: pane.id) { observer.attach(wv) }
        }
    }
}

/// Owns the KVO observers on a `WKWebView` and republishes the pieces
/// the footer cares about. Lives as a `@StateObject` next to the footer
/// view so SwiftUI tracks `@Published` mutations.
///
/// `KeyValueObservation`'s callback is not main-actor-isolated, so each
/// observer hops back via `Task { @MainActor in ... }` before touching
/// `@Published` state.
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
                let value = wv.url?.absoluteString ?? ""
                Task { @MainActor in self?.url = value }
            },
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] wv, _ in
                let value = wv.canGoBack
                Task { @MainActor in self?.canGoBack = value }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] wv, _ in
                let value = wv.canGoForward
                Task { @MainActor in self?.canGoForward = value }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] wv, _ in
                let value = wv.isLoading
                Task { @MainActor in self?.isLoading = value }
            }
        ]
    }

    deinit {
        observers.forEach { $0.invalidate() }
    }
}
