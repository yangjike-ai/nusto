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

/// Q6 = v1 (Card / clean). Header with breadcrumb, source/project chips,
/// rendered markdown body, stats row, list of connected memories,
/// actions row. Edit toggles to a TextEditor with ⌘S to save back to
/// the underlying file.
struct AtlasDetailPanel: View {
    @ObservedObject var store: MemoryStore
    let selectedNodeId: UUID?
    /// Called when the user clicks a row in the connections list. Lets
    /// AtlasFullMode change `selectedNodeId` without coupling this view
    /// to graph state.
    var onJump: (UUID) -> Void = { _ in }

    @State private var isEditing: Bool = false
    @State private var draft: String = ""
    @State private var saveError: String?
    /// Body is collapsed by default so the stats / connections rows stay
    /// visible in the upper half of the panel. Long memories (obsidian
    /// HTML blobs especially) used to push everything below them off the
    /// scroll viewport. Reset to collapsed whenever the selected node
    /// changes, so a fresh selection starts in the compact view too.
    @State private var isBodyExpanded: Bool = false
    /// Unbounded intrinsic height of the rendered body, measured via a
    /// GeometryReader background. We compare against `collapsedBodyHeight`
    /// to decide whether the toggle button is even worth rendering — short
    /// bodies don't need a "展开" affordance.
    @State private var measuredBodyHeight: CGFloat = 0
    /// Tuned for a 320pt-wide panel: ~12 lines of 12pt mono body text
    /// (Typography.body) lands around 200pt. Enough to read the gist of
    /// most memories without crowding the stats row.
    private let collapsedBodyHeight: CGFloat = 200

    /// Cache of parsed markdown bodies keyed by node id. Written ONLY
    /// from the `.task(id:)` hook, never from inside `body` — writing
    /// @State during body evaluation would feed back into another body
    /// re-eval and freeze the app (which it did, until this comment was
    /// added). Cleared on rescan via .onChange.
    @State private var markdownCache: [UUID: AttributedString] = [:]
    /// Above this length we parse markdown on a background task and
    /// show the raw text immediately to keep the click feeling snappy.
    /// Small enough to cover obsidian HTML imports / long meeting notes
    /// while still letting most memories render synchronously without
    /// the brief "raw → rendered" flicker.
    private let asyncMarkdownThreshold: Int = 5_000

    var body: some View {
        Group {
            if let id = selectedNodeId,
               let node = store.nodes.first(where: { $0.id == id }) {
                content(for: node)
            } else {
                placeholder
            }
        }
        .frame(width: 320)
        // Transparent so the Atlas backdrop (windowOpacity + CGS blur)
        // shows through. Left hairline separates from the graph area.
        .background(Color.clear)
        .overlay(
            Rectangle().fill(Color.white.opacity(0.04)).frame(width: 1),
            alignment: .leading
        )
        // Rescans replace MemoryNode instances; their content may have
        // changed under the same id, so the parsed-markdown cache has
        // to be flushed to avoid serving stale text.
        .onChange(of: store.nodes) { _ in
            markdownCache.removeAll(keepingCapacity: true)
        }
        // Cache-write side of the markdown render — running OUTSIDE body
        // so we can mutate @State without re-entering view evaluation.
        // `.task(id:)` auto-cancels the previous run when selectedNodeId
        // flips, so rapid clicks don't pile up parses.
        .task(id: selectedNodeId) {
            await primeMarkdownCache()
        }
    }

    // MARK: - Empty

    private var placeholder: some View {
        VStack(spacing: 8) {
            Text("◢◤")
                .font(.title)
                .foregroundColor(Palette.cyan.opacity(0.4))
            Text(String(localized: "atlas.detail.placeholder"))
                .font(Typography.body)
                .foregroundColor(Palette.subtleText)
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Selected

    @ViewBuilder
    private func content(for node: MemoryNode) -> some View {
        if isEditing {
            // Edit mode hides everything else and gives the editor the
            // full panel height — header / chips / stats / connections /
            // footer all reappear after Save or Cancel.
            editingChrome(for: node)
        } else {
            VStack(spacing: 0) {
                header(node)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        renderedBody(node)
                        statsRow(node)
                        connectionsList(for: node)
                    }
                    .padding(14)
                }
                footer(node)
            }
            .onChange(of: node.id) { _ in
                // Switching nodes drops any unsaved draft. v1 silently
                // discards — save as you go.
                isEditing = false
                draft = ""
                saveError = nil
                isBodyExpanded = false
                measuredBodyHeight = 0
            }
        }
    }

    private func editingChrome(for node: MemoryNode) -> some View {
        VStack(spacing: 0) {
            // Compact title strip so the user remembers what they're editing.
            HStack(spacing: 8) {
                Text(node.displayName)
                    .font(Typography.body.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(String(localized: "atlas.detail.editing"))
                    .font(Typography.tag)
                    .foregroundColor(Palette.cyan)
                    .tracking(LetterSpacing.sectionLabel)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .overlay(
                Rectangle().fill(Color.white.opacity(0.04)).frame(height: 1),
                alignment: .bottom
            )

            // Editor fills the rest of the panel.
            TextEditor(text: $draft)
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white.opacity(0.02))

            if let err = saveError {
                Text(err)
                    .font(Typography.tag)
                    .foregroundColor(.red)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08))
            }

            HStack(spacing: 8) {
                Button(String(localized: "atlas.detail.save")) { saveDraft(to: node) }
                    .keyboardShortcut("s", modifiers: .command)
                Button(String(localized: "atlas.detail.cancel")) { cancelEdit() }
                    .keyboardShortcut(.escape, modifiers: [])
                Spacer()
                Text(String(localized: "atlas.detail.editHint"))
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            }
            .buttonStyle(.borderless)
            .foregroundColor(Palette.cyan)
            .font(Typography.body)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .overlay(
                Rectangle().fill(Color.white.opacity(0.04)).frame(height: 1),
                alignment: .top
            )
            .background(Color.black.opacity(0.25))
        }
    }

    // MARK: - Header

    private func header(_ node: MemoryNode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(node.displayName)
                .font(Typography.body.weight(.bold))
                .foregroundColor(.white)
            // Breadcrumb: home-relative path + section path.
            Text(breadcrumb(node))
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .lineLimit(2)
                .truncationMode(.head)
            HStack(spacing: 6) {
                LetterformTag(node.source.label.uppercased(),
                               color: node.source.color, style: .chip)
                if let cwd = node.projectCwd {
                    Text((cwd as NSString).lastPathComponent)
                        .font(Typography.tag)
                        .foregroundColor(Palette.subtleText)
                }
                Spacer()
                Text(node.modifiedAt.formatted(date: .abbreviated, time: .omitted))
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            }
        }
        .padding(14)
        .overlay(
            Rectangle().fill(Color.white.opacity(0.04)).frame(height: 1),
            alignment: .bottom
        )
    }

    private func breadcrumb(_ node: MemoryNode) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var path = node.filePath
        if path.hasPrefix(home) { path = "~" + path.dropFirst(home.count) }
        if let sec = node.sectionPath, !sec.isEmpty {
            return path + " › " + sec.joined(separator: " › ")
        }
        return path
    }

    // MARK: - Body (rendered or editing)

    /// Body block with a default-collapsed cap + bottom fade + 展开/收起
    /// toggle. Intrinsic content height is measured via a GeometryReader
    /// background; the toggle only renders when the content actually
    /// overflows the cap, so short memories don't show a useless button.
    @ViewBuilder
    private func renderedBody(_ node: MemoryNode) -> some View {
        let overflows = measuredBodyHeight > collapsedBodyHeight
        // Read-only cache lookup — actual parse + cache write happens in
        // `.task(id: selectedNodeId)` below so we never mutate @State
        // during body evaluation.
        let display = markdownCache[node.id] ?? AttributedString(node.content)
        VStack(alignment: .leading, spacing: 6) {
            Text(display)
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: BodyHeightKey.self,
                            value: proxy.size.height
                        )
                    }
                )
                .frame(
                    maxHeight: (isBodyExpanded || !overflows) ? .infinity : collapsedBodyHeight,
                    alignment: .top
                )
                .clipped()
                .overlay(alignment: .bottom) {
                    // Bottom fade hints at hidden content; suppressed when
                    // expanded or when the body already fits, so it never
                    // lies about what's there.
                    if overflows && !isBodyExpanded {
                        LinearGradient(
                            colors: [Color.clear, Color.black.opacity(0.45)],
                            startPoint: .top, endPoint: .bottom
                        )
                        .frame(height: 28)
                        .allowsHitTesting(false)
                    }
                }
                .onPreferenceChange(BodyHeightKey.self) { h in
                    measuredBodyHeight = h
                }

            if overflows {
                Button {
                    isBodyExpanded.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text(isBodyExpanded
                             ? String(localized: "atlas.detail.collapse")
                             : String(localized: "atlas.detail.expand"))
                        Text(isBodyExpanded ? "▴" : "▾")
                    }
                    .font(Typography.tag)
                    .foregroundColor(Palette.cyan)
                    .tracking(LetterSpacing.tag)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Populate `markdownCache[id]` for the currently selected node.
    /// Invoked from `.task(id: selectedNodeId)` — outside body evaluation
    /// — so it can safely mutate @State. Small bodies parse synchronously
    /// on the main actor; bodies over `asyncMarkdownThreshold` hop to a
    /// detached task so the click feels instant (the body view shows the
    /// raw text via the cache miss path until the parse completes and
    /// the cache entry causes a re-render).
    private func primeMarkdownCache() async {
        guard let id = selectedNodeId,
              let node = store.nodes.first(where: { $0.id == id }) else { return }
        if markdownCache[id] != nil { return }
        if node.content.count < asyncMarkdownThreshold {
            markdownCache[id] = Self.parseMarkdown(node.content)
            return
        }
        let content = node.content
        let parsed = await Task.detached(priority: .userInitiated) {
            Self.parseMarkdown(content)
        }.value
        // `.task(id:)` cancels this closure when selectedNodeId changes;
        // bail before writing so we don't poison a cache entry the user
        // is no longer looking at (in practice the write is benign — they
        // may come back — but the explicit guard documents intent).
        guard !Task.isCancelled else { return }
        markdownCache[id] = parsed
    }

    nonisolated private static func parseMarkdown(_ markdown: String) -> AttributedString {
        do {
            return try AttributedString(
                markdown: markdown,
                options: AttributedString.MarkdownParsingOptions(
                    interpretedSyntax: .inlineOnlyPreservingWhitespace
                )
            )
        } catch {
            return AttributedString(markdown)
        }
    }

    // MARK: - Stats

    private func statsRow(_ node: MemoryNode) -> some View {
        HStack(spacing: 0) {
            statCell("\(connectionCount(for: node))", String(localized: "atlas.detail.connections"))
            statCell("\(node.hitCount)", String(localized: "atlas.detail.hits7d"))
            statCell("\(node.charCount)", String(localized: "atlas.detail.chars"))
        }
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.025))
        )
    }

    private func statCell(_ value: String, _ key: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 17, design: .monospaced))
                .foregroundColor(.white)
            Text(key.uppercased())
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(0.5)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }

    // MARK: - Connections

    private func connectionCount(for node: MemoryNode) -> Int {
        store.adjacency[node.id]?.count ?? 0
    }

    @ViewBuilder
    private func connectionsList(for node: MemoryNode) -> some View {
        let conns = connections(for: node)
        if !conns.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "atlas.detail.connected"))
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
                    .tracking(LetterSpacing.sectionLabel)
                ForEach(conns, id: \.peer.id) { conn in
                    Button { onJump(conn.peer.id) } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(conn.peer.source.color.opacity(0.6))
                                .frame(width: 6, height: 6)
                            Text(conn.peer.displayName)
                                .font(Typography.body)
                                .foregroundColor(Palette.foreground)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(conn.label)
                                .font(Typography.tag)
                                .foregroundColor(Palette.subtleText)
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private struct Connection {
        let peer: MemoryNode
        let label: String
    }

    private func connections(for node: MemoryNode) -> [Connection] {
        // Pre-grouped edges-by-node — iterate only incident edges instead
        // of the full graph.
        guard let incidents = store.edgesByNode[node.id] else { return [] }
        var out: [Connection] = []
        out.reserveCapacity(incidents.count)
        for e in incidents {
            let peerId = e.from == node.id ? e.to : e.from
            guard let peer = store.nodes.first(where: { $0.id == peerId }) else { continue }
            let label: String
            switch e.kind {
            case .explicit: label = String(localized: "atlas.detail.edge.ref")
            case .similarity: label = String(format: "sim %.2f", e.weight)
            }
            out.append(.init(peer: peer, label: label))
        }
        return out
    }

    // MARK: - Footer

    private func footer(_ node: MemoryNode) -> some View {
        HStack(spacing: 6) {
            if isEditing {
                Button(String(localized: "atlas.detail.save")) { saveDraft(to: node) }
                Button(String(localized: "atlas.detail.cancel")) { cancelEdit() }
            } else {
                Button(String(localized: "atlas.detail.edit")) { startEditing(node) }
            }
            Spacer()
            Button(String(localized: "atlas.detail.showInFinder")) {
                NSWorkspace.shared.activateFileViewerSelecting(
                    [URL(fileURLWithPath: node.filePath)]
                )
            }
        }
        .buttonStyle(.borderless)
        .foregroundColor(Palette.cyan)
        .font(Typography.tag)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .overlay(
            Rectangle().fill(Color.white.opacity(0.04)).frame(height: 1),
            alignment: .top
        )
        .background(Color.black.opacity(0.25))
    }

    // MARK: - Edit lifecycle

    private func startEditing(_ node: MemoryNode) {
        // Section nodes can't be edited in place — we'd need to surgically
        // replace just the section in the parent file, and v1 doesn't.
        if node.sectionPath?.isEmpty == false {
            saveError = String(localized: "atlas.detail.editingSectionError")
            return
        }
        draft = node.content
        saveError = nil
        isEditing = true
    }

    private func cancelEdit() {
        isEditing = false
        draft = ""
        saveError = nil
    }

    private func saveDraft(to node: MemoryNode) {
        do {
            try draft.write(
                toFile: node.filePath, atomically: true, encoding: .utf8
            )
            isEditing = false
            draft = ""
            saveError = nil
            Task { await store.refresh() }
        } catch {
            saveError = String(format: String(localized: "atlas.detail.saveFailed"),
                               error.localizedDescription)
        }
    }
}

/// Used by `renderedBody` to read the intrinsic (unbounded) height of
/// the body Text without an extra render pass. The view is wrapped in
/// `.fixedSize(vertical: true)` so the GeometryReader sits behind the
/// natural-height Text — the outer `.frame(maxHeight:)` caps the visible
/// region but the preference still reports the underlying content size.
private struct BodyHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
