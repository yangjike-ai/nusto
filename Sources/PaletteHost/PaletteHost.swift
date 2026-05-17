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

@MainActor
final class PaletteHostController: ObservableObject {
    @Published var isVisible: Bool = false
    @Published var query: String = ""
    @Published var prefix: Prefix = .all

    enum Prefix: String { case all, memory, context, pane }

    func updateFromQuery(_ q: String) {
        if q.hasPrefix("memory:") {
            prefix = .memory
            query = String(q.dropFirst("memory:".count)).trimmingCharacters(in: .whitespaces)
        } else if q.hasPrefix("context:") {
            prefix = .context
            query = String(q.dropFirst("context:".count)).trimmingCharacters(in: .whitespaces)
        } else if q.hasPrefix("pane:") {
            prefix = .pane
            query = String(q.dropFirst("pane:".count)).trimmingCharacters(in: .whitespaces)
        } else {
            prefix = .all
            query = q
        }
    }

    func reset() {
        isVisible = false
        query = ""
        prefix = .all
    }
}

/// Flat snapshot of every leaf pane across every workspace, used by the
/// `pane:` palette router. Computed on-demand from the WorkspaceController
/// so we don't need to mirror pane-tree state.
struct PaneSummary: Identifiable, Equatable {
    let id: UUID            // pane id
    let workspaceId: UUID
    let workspaceName: String
    let paneTitle: String
    let isFocused: Bool

    @MainActor
    static func snapshot(from controller: WorkspaceController) -> [PaneSummary] {
        var out: [PaneSummary] = []
        for ws in controller.workspaces {
            let activeWs = ws.id == controller.activeId
            let focusedPane = ws.activeTab?.paneTree.focusedPaneId
            guard let activeTab = ws.activeTab else { continue }
            for paneId in activeTab.paneTree.allPaneIds {
                let resolvedTitle = title(for: paneId, in: activeTab.paneTree.root)
                    ?? String(localized: "palette.pane.titleFallback")
                out.append(.init(
                    id: paneId,
                    workspaceId: ws.id,
                    workspaceName: ws.name,
                    paneTitle: resolvedTitle,
                    isFocused: activeWs && paneId == focusedPane
                ))
            }
        }
        return out
    }

    private static func title(for id: UUID, in node: PaneNode) -> String? {
        switch node {
        case .leaf(let p): return p.id == id ? p.title : nil
        case .split(_, _, _, let l, let r):
            return title(for: id, in: l) ?? title(for: id, in: r)
        }
    }
}

struct PaletteHostView: View {
    @ObservedObject var host: PaletteHostController
    @EnvironmentObject var appModel: AppModel
    @State private var inputText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            inputField
            resultsArea
        }
        .frame(width: 600)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Palette.background.opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Palette.cyan.opacity(0.3), lineWidth: 1)
                )
        )
        .onExitCommand { host.reset() }
    }

    private var inputField: some View {
        HStack {
            Text(host.prefix == .all ? "" : "\(host.prefix.rawValue):")
                .foregroundColor(Palette.cyan)
            TextField(String(localized: "palette.placeholder"), text: $inputText)
                .textFieldStyle(.plain)
                .onChange(of: inputText) { new in host.updateFromQuery(new) }
            Spacer()
            Text("ESC").foregroundColor(Palette.subtleText)
        }
        .padding(12)
        .background(Color.white.opacity(0.02))
    }

    @ViewBuilder
    private var resultsArea: some View {
        ZStack {
            switch host.prefix {
            case .memory:
                memoryResults
                    .transition(.opacity)
            case .context:
                Text(String(localized: "palette.context.routing"))
                    .padding()
                    .transition(.opacity)
            case .pane:
                paneResults
                    .transition(.opacity)
            case .all:
                Text(String(localized: "palette.hint"))
                    .padding()
                    .foregroundColor(Palette.subtleText)
                    .transition(.opacity)
            }
        }
        .animation(
            nustoAnimation(.nustoInline, reduceMotion: appModel.settings.appearance.reduceMotion),
            value: host.prefix
        )
    }

    private var memoryResults: some View {
        let hits = MemoryPaletteRouter.search(query: host.query, in: appModel.memoryStore)
        return ScrollView {
            ForEach(hits) { hit in
                Button {
                    host.reset()
                    inputText = ""
                    NotificationCenter.default.post(name: .nustoOpenAtlasFullMode, object: nil)
                } label: {
                    HStack {
                        LetterformTag(hit.node.source.label.uppercased(),
                                       color: hit.node.source.color, style: .chip)
                        Text(hit.node.displayName)
                            .foregroundColor(Palette.foreground)
                        Spacer()
                        Text(String(format: String(localized: "palette.memory.hits"), hit.node.hitCount))
                            .foregroundColor(Palette.subtleText)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxHeight: 360)
    }

    private var paneResults: some View {
        let summary = PaneSummary.snapshot(from: appModel.workspaces)
        let q = host.query.lowercased()
        let activeId = appModel.workspaces.activeId
        let filtered = q.isEmpty
            ? summary
            : summary.filter {
                $0.workspaceName.lowercased().contains(q)
                    || $0.paneTitle.lowercased().contains(q)
            }
        // Plan 3 Task 14: when the user is searching for "close" or
        // similar destructive verbs, surface the close-pane actions
        // from the active workspace plus the "Close other panes" bulk
        // action. The lighter "focus this pane" rows above keep their
        // existing layout.
        let showsClose = q.contains("close") || q.contains("关闭") || q.contains("kill")
        let activePanes = filtered.filter { $0.workspaceId == activeId }
        return ScrollView {
            if filtered.isEmpty && !showsClose {
                Text(String(localized: "palette.pane.noMatch"))
                    .foregroundColor(Palette.subtleText)
                    .padding()
            } else {
                ForEach(filtered) { pane in
                    Button {
                        appModel.workspaces.activate(id: pane.workspaceId)
                        appModel.workspaces.focusPane(pane.id, in: pane.workspaceId)
                        host.reset()
                        inputText = ""
                    } label: {
                        HStack(spacing: 8) {
                            LetterformTag(pane.workspaceName.prefix(3).uppercased(),
                                           color: Palette.cyan, style: .chip)
                            Text(pane.paneTitle)
                                .foregroundColor(Palette.foreground)
                            if pane.isFocused {
                                Text(String(localized: "palette.pane.focused"))
                                    .foregroundColor(Palette.cyan)
                                    .font(Typography.tag)
                            }
                            Spacer()
                            Text(pane.workspaceName)
                                .foregroundColor(Palette.subtleText)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }

                if showsClose {
                    if !activePanes.isEmpty {
                        Divider()
                            .background(Color.white.opacity(0.06))
                            .padding(.vertical, 4)
                    }
                    ForEach(activePanes) { pane in
                        Button {
                            appModel.closePaneCascading(paneId: pane.id)
                            host.reset()
                            inputText = ""
                        } label: {
                            HStack(spacing: 8) {
                                Text("×")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(Palette.alertRed)
                                    .frame(width: 18)
                                Text("\(String(localized: "palette.pane.close")): \(pane.paneTitle)")
                                    .foregroundColor(Palette.foreground)
                                Spacer()
                                Text("⌘W")
                                    .font(Typography.tag)
                                    .foregroundColor(Palette.subtleText)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                    }
                    if activePanes.count > 1 {
                        Button {
                            NotificationCenter.default.post(
                                name: .nustoCloseOtherPanes, object: nil
                            )
                            host.reset()
                            inputText = ""
                        } label: {
                            HStack(spacing: 8) {
                                Text("×")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(Palette.alertRed)
                                    .frame(width: 18)
                                Text(String(localized: "palette.pane.closeOthers"))
                                    .foregroundColor(Palette.foreground)
                                Spacer()
                                Text("⌘⌥W")
                                    .font(Typography.tag)
                                    .foregroundColor(Palette.subtleText)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxHeight: 360)
    }
}
