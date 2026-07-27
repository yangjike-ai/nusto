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
import Combine

@MainActor
final class WorkspaceController: ObservableObject {
    @Published private(set) var workspaces: [Workspace]
    @Published private(set) var activeId: UUID?
    private let beginWorkspaceSwitch: @MainActor (UUID) -> Void
    /// P3.1: ids of tabs whose pane trees ContentView keeps mounted for the
    /// rest of the session. Runtime-only on purpose — never persisted, so a
    /// relaunch starts lazy again (only each workspace's active tab is
    /// seeded; see `init`). Inserts happen through the guarded funnel
    /// `setActiveTab(_:in:)` or the seeding paths; removals happen only in
    /// `closeTab` (single id) and `close(id:)` (the whole entry).
    @Published private(set) var mountedTabIdsByWorkspace: [UUID: Set<UUID>]

    init(
        initial: [Workspace] = [],
        beginWorkspaceSwitch: @escaping @MainActor (UUID) -> Void = WorkspaceController.defaultBeginWorkspaceSwitch
    ) {
        self.beginWorkspaceSwitch = beginWorkspaceSwitch
        if initial.isEmpty {
            let first = Workspace(name: "Workspace 1")
            self.workspaces = [first]
            self.activeId = first.id
        } else {
            self.workspaces = initial
            self.activeId = initial.first?.id
        }
        // P3.3 restore seed: every workspace's active tab mounts immediately
        // (its PTY spawns on first render); all other tabs stay lazy.
        self.mountedTabIdsByWorkspace = [:]
        for ws in workspaces { mountedTabIdsByWorkspace[ws.id] = [ws.activeTabId] }
    }

    private static func defaultBeginWorkspaceSwitch(targetPaneId: UUID) {
        #if PERFORMANCE_HARNESS
        PerformanceSwitchTelemetry.shared.begin(targetPaneId: targetPaneId)
        #endif
    }

    /// Index of the active workspace in `workspaces`, or nil if there is
    /// no active workspace (e.g. transient state during close + recreate).
    private func activeWorkspaceIndex() -> Int? {
        guard let activeId else { return nil }
        return workspaces.firstIndex(where: { $0.id == activeId })
    }

    /// Index of the active tab inside the active workspace, or nil. Will
    /// be used by mutation helpers in Phase B; a single subscript update
    /// is `workspaces[w].tabs[t].paneTree = …`.
    private func activeTabIndex() -> (workspace: Int, tab: Int)? {
        guard let w = activeWorkspaceIndex() else { return nil }
        let ws = workspaces[w]
        guard let t = ws.tabs.firstIndex(where: { $0.id == ws.activeTabId }) else { return nil }
        return (w, t)
    }

    /// P3.2: the single write path for `Workspace.activeTabId` at runtime.
    /// Assigns the id and records the tab in `mountedTabIdsByWorkspace` so
    /// ContentView keeps its pane tree mounted from here on. The guarded
    /// insert keeps repeat activations from re-publishing the dictionary.
    /// Seeding paths (init / create(name:) / close(id:) replacement) insert
    /// directly instead — they set `activeTabId` without going through here.
    private func setActiveTab(_ tabId: UUID, in workspaceId: UUID) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
        guard workspaces[w].tabs.contains(where: { $0.id == tabId }) else { return }
        workspaces[w].activeTabId = tabId
        var set = mountedTabIdsByWorkspace[workspaceId] ?? []
        if !set.contains(tabId) {
            set.insert(tabId)
            mountedTabIdsByWorkspace[workspaceId] = set
        }
    }

    @discardableResult
    func create(name: String, cwd: URL? = nil) -> Workspace {
        let ws = Workspace(name: name, cwd: cwd)
        workspaces.append(ws)
        activeId = ws.id
        // P3.3: the new workspace's main tab is active immediately — seed it.
        mountedTabIdsByWorkspace[ws.id] = [ws.activeTabId]
        return ws
    }

    func activate(id: UUID) {
        guard activeId != id,
              let workspace = workspaces.first(where: { $0.id == id }) else { return }
        if let paneId = workspace.activeTab?.paneTree.focusedPaneId,
           workspace.activeTab?.paneTree.allPanes.contains(where: {
               $0.id == paneId && $0.kind == .terminal
           }) == true {
            beginWorkspaceSwitch(paneId)
        }
        activeId = id
    }

    @discardableResult
    func close(id: UUID) -> [UUID] {
        guard let idx = workspaces.firstIndex(where: { $0.id == id }) else { return [] }
        let wasActive = activeId == id
        let closingPaneIds = workspaces[idx].tabs.flatMap { $0.paneTree.allPaneIds }
        // Tear down every pane's terminal view; workspace closure is one
        // of the only paths that should actually kill PTYs (the other is
        // closeFocusedPane).
        for paneId in closingPaneIds {
            PaneTerminalRegistry.shared.dispose(paneId: paneId)
        }
        workspaces.remove(at: idx)
        // P3.4: drop the closed workspace's mounted-tab bookkeeping so the
        // dictionary can't leak entries across a long session.
        mountedTabIdsByWorkspace.removeValue(forKey: id)

        if workspaces.isEmpty {
            // Always keep at least one workspace; create a replacement.
            let replacement = Workspace(name: "Workspace 1")
            workspaces.append(replacement)
            activeId = replacement.id
            // P3.3: the replacement workspace's active tab is seeded.
            mountedTabIdsByWorkspace[replacement.id] = [replacement.activeTabId]
            return closingPaneIds
        }

        if wasActive {
            // Focus the neighbor (next, falling back to previous).
            let nextIdx = min(idx, workspaces.count - 1)
            activeId = workspaces[nextIdx].id
        }
        return closingPaneIds
    }

    func rename(id: UUID, to newName: String) throws {
        try Workspace.validateName(newName)
        guard let idx = workspaces.firstIndex(where: { $0.id == id }) else { return }
        workspaces[idx].name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func reorder(id: UUID, to newIndex: Int) {
        guard let oldIdx = workspaces.firstIndex(where: { $0.id == id }) else { return }
        guard newIndex >= 0 && newIndex < workspaces.count else { return }
        let ws = workspaces.remove(at: oldIdx)
        workspaces.insert(ws, at: newIndex)
    }

    // MARK: - Pane mutators (used by ShortcutHandler)

    func splitFocusedRight(in workspaceId: UUID, cwd: URL? = nil) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.id == workspaces[w].activeTabId })
        else { return }
        let pane = Pane(kind: .terminal, cwd: cwd?.path)
        // Plan 3 §A.9: an empty workspace has no focused pane to split
        // off. Treat the request as "reseed the workspace" and fall
        // through to the splitRight path which detects the empty case
        // and reinstalls the new leaf as root.
        if workspaces[w].tabs[t].paneTree.isEmpty {
            workspaces[w].tabs[t].paneTree.reseedIfEmpty(with: pane)
            return
        }
        guard let focused = workspaces[w].tabs[t].paneTree.focusedPaneId else { return }
        workspaces[w].tabs[t].paneTree.splitRight(of: focused, with: pane)
    }

    /// Plan 3 §A.9: explicit reseed for the EmptyWorkspaceView CTA.
    /// Equivalent to splitFocusedRight from the empty state but doesn't
    /// require a focused-pane lookup.
    func reseedEmptyTree(in workspaceId: UUID, cwd: URL? = nil) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.id == workspaces[w].activeTabId })
        else { return }
        let pane = Pane(kind: .terminal, cwd: cwd?.path)
        workspaces[w].tabs[t].paneTree.reseedIfEmpty(with: pane)
    }

    func splitFocusedDown(in workspaceId: UUID) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.id == workspaces[w].activeTabId }),
              let focused = workspaces[w].tabs[t].paneTree.focusedPaneId
        else { return }
        workspaces[w].tabs[t].paneTree.splitDown(of: focused, with: Pane(kind: .terminal))
    }

    func splitFocusedLeft(in workspaceId: UUID) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.id == workspaces[w].activeTabId }),
              let focused = workspaces[w].tabs[t].paneTree.focusedPaneId
        else { return }
        workspaces[w].tabs[t].paneTree.splitLeft(of: focused, with: Pane(kind: .terminal))
    }

    func splitFocusedUp(in workspaceId: UUID) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.id == workspaces[w].activeTabId }),
              let focused = workspaces[w].tabs[t].paneTree.focusedPaneId
        else { return }
        workspaces[w].tabs[t].paneTree.splitUp(of: focused, with: Pane(kind: .terminal))
    }

    @discardableResult
    func closeFocusedPane(in workspaceId: UUID) -> UUID? {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.id == workspaces[w].activeTabId })
        else { return nil }
        guard workspaces[w].tabs[t].paneTree.leafCount > 1 else { return nil }
        guard let focused = workspaces[w].tabs[t].paneTree.focusedPaneId else { return nil }
        workspaces[w].tabs[t].paneTree.close(paneId: focused)
        guard !workspaces[w].tabs[t].paneTree.allPaneIds.contains(focused) else { return nil }
        // Pane is gone from the tree; release its terminal view so the
        // PTY is reaped. Without this, the registry would hold the view
        // forever (closed-pane leak).
        PaneTerminalRegistry.shared.dispose(paneId: focused)
        return focused
    }

    // MARK: - Plan 3 undo support

    /// Detach a pane from the visible tree without disposing its
    /// `PaneTerminalRegistry` entry. The PTY survives; the leaf simply
    /// disappears from `paneTree.allPaneIds`. AppModel's undo buffer
    /// holds the snapshot for 5s and either restores via `restorePane`
    /// or finalizes via `PaneTerminalRegistry.dispose(paneId:)`.
    ///
    /// Returns `true` if the pane was found and removed from the tree.
    /// Caller is responsible for capturing the undo snapshot first.
    @discardableResult
    func detachPaneFromTree(paneId: UUID, in workspaceId: UUID) -> Bool {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return false }
        guard let t = workspaces[w].tabs.firstIndex(where: { $0.paneTree.allPaneIds.contains(paneId) })
        else { return false }
        workspaces[w].tabs[t].paneTree.close(paneId: paneId)
        return true
    }

    /// Re-insert a pane into its workspace at the captured tree position.
    /// No-op if the workspace is gone, or if the originating tab has since
    /// been closed and the close was NOT the automatic side effect of
    /// emptying it — a deliberately closed tab stays closed rather than
    /// silently landing the pane in a different tab. When the tab WAS
    /// auto-closed by the pane close (plan A, `tabAutoClosed`), undo
    /// recreates it with the same id, name and index and installs the
    /// pane as its root (the pane was the tab's last one, so the snapshot
    /// is the root case); the recreated tab becomes active in its
    /// workspace, which never changes `activeId`. A sibling-splice batch
    /// restore then lands on top of the recreated root as usual.
    func restorePane(_ snapshot: PaneUndoSnapshot) {
        guard let w = workspaces.firstIndex(where: { $0.id == snapshot.workspaceId }) else { return }
        // Use the originating tab, not the currently active one.
        guard let t = workspaces[w].tabs.firstIndex(where: { $0.id == snapshot.tabId }) else {
            guard snapshot.tabAutoClosed, let tabName = snapshot.tabName else { return }
            let index = min(snapshot.tabIndex ?? workspaces[w].tabs.count, workspaces[w].tabs.count)
            // `PaneTree(.leaf(pane))` is exactly `restoreFromUndo`'s
            // empty-tree root case: pane as root, focused, not empty.
            let recreated = WorkspaceTab(
                id: snapshot.tabId,
                name: tabName,
                paneTree: PaneTree(.leaf(snapshot.pane))
            )
            workspaces[w].tabs.insert(recreated, at: index)
            // Bring the recreated tab forward so the undo is visible;
            // scoped to its own workspace — never steals the user's
            // active workspace.
            setActiveTab(snapshot.tabId, in: snapshot.workspaceId)
            return
        }
        workspaces[w].tabs[t].paneTree.restoreFromUndo(
            pane: snapshot.pane,
            parentSplit: snapshot.parentSplit,
            siblingFingerprintLeafId: snapshot.siblingFingerprintLeafId
        )
    }

    func focusPane(_ paneId: UUID, in workspaceId: UUID) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.paneTree.allPaneIds.contains(paneId) })
        else { return }
        // Activate the destination tab if it isn't already active, so
        // focusing a pane in a non-active tab brings that tab forward.
        let destinationTabId = workspaces[w].tabs[t].id
        if workspaces[w].activeTabId != destinationTabId {
            setActiveTab(destinationTabId, in: workspaceId)
        }
        workspaces[w].tabs[t].paneTree.focus(paneId: paneId)
    }

    /// Update a specific divider's ratio in the named workspace. No-op if
    /// either id is unknown. The single `@Published workspaces` mutation
    /// here triggers exactly once per drag-end (drag-while-moving updates
    /// stay in `SplitNodeView`'s local `@State`), so observers downstream
    /// of `objectWillChange` only see one redraw per resize gesture.
    func setSplitRatio(in workspaceId: UUID, splitId: UUID, to ratio: Double) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.id == workspaces[w].activeTabId })
        else { return }
        workspaces[w].tabs[t].paneTree.setSplitRatio(splitId: splitId, to: ratio)
    }

    /// Splits the workspace containing `near` and inserts a new browser
    /// pane next to it. Direction is fixed to split-right — matching the
    /// existing `splitFocusedRight` shape; the controller has no view
    /// geometry, so we don't try to pick the longer dimension here.
    /// Returns the new pane's id, or `nil` if `near` doesn't resolve to
    /// any workspace.
    @discardableResult
    func spawnBrowserPane(
        near: UUID,
        url: String? = nil,
        owner: Pane.BrowserState.Owner = .free
    ) -> UUID? {
        guard let w = workspaces.firstIndex(where: { $0.tabs.contains(where: { $0.paneTree.allPaneIds.contains(near) }) }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.paneTree.allPaneIds.contains(near) })
        else { return nil }
        let newPane = Pane(
            kind: .browser,
            browser: .init(url: url ?? "", owner: owner)
        )
        workspaces[w].tabs[t].paneTree.splitRight(of: near, with: newPane)
        return newPane.id
    }

    /// Open or focus the browser pane bonded to a given AI session, with
    /// fall-through behavior for the unbonded cases. Used by the globe
    /// button on AI terminal footers.
    ///
    /// Three cases, evaluated in order:
    /// 1. A browser pane already owned by this `sessionId` exists in the
    ///    workspace → focus it; return its id.
    /// 2. A `.free` browser pane exists in the workspace → adopt it
    ///    (set owner to `.agent(sessionId)`) and focus it; return its id.
    /// 3. No browser pane in the workspace → spawn a new one to the right
    ///    of `near`, owned by this session; return the new pane id.
    ///
    /// Returns `nil` when `near` does not resolve to any workspace.
    @discardableResult
    func openOrFocusBondedBrowser(
        near: UUID,
        sessionId: UUID
    ) -> UUID? {
        guard let w = workspaces.firstIndex(where: { $0.tabs.contains(where: { $0.paneTree.allPaneIds.contains(near) }) }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.paneTree.allPaneIds.contains(near) })
        else { return nil }

        let wsId = workspaces[w].id

        // PaneTree exposes only allPaneIds; collect Panes via a read-only walk.
        var panes: [Pane] = []
        Self.walkLeaves(in: workspaces[w].tabs[t].paneTree.root) { pane in
            panes.append(pane)
        }

        // Case 1: already bonded to this session.
        if let bonded = panes.first(where: {
            $0.kind == .browser && $0.browser?.owner == .agent(sessionId)
        }) {
            workspaces[w].tabs[t].paneTree.focus(paneId: bonded.id)
            return bonded.id
        }

        // Case 2: a free browser exists — adopt the first in tree order.
        if let free = panes.first(where: {
            $0.kind == .browser && $0.browser?.owner == .free
        }) {
            updatePaneBrowserOwner(paneId: free.id, owner: .agent(sessionId))
            // Re-fetch the workspace and tab indices because updatePaneBrowserOwner
            // mutates the published array; be defensive.
            if let sw = workspaces.firstIndex(where: { $0.id == wsId }),
               let st = workspaces[sw].tabs.firstIndex(where: { $0.paneTree.allPaneIds.contains(free.id) }) {
                workspaces[sw].tabs[st].paneTree.focus(paneId: free.id)
            }
            return free.id
        }

        // Case 3: no browser anywhere — spawn one bonded to this session
        // with a sensible default homepage so the webview isn't blank.
        return spawnBrowserPane(
            near: near,
            url: "https://www.google.com",
            owner: .agent(sessionId)
        )
    }

    /// Mutates the owner field of a single browser pane wherever it lives
    /// in the workspace list. No-op if `paneId` doesn't resolve to a
    /// browser-kind leaf. Used by the right-click hand/release menu in
    /// `BrowserFooterBar`. Goes through `paneTree.updateLeaves` so the
    /// `@Published workspaces` array sees a single mutation and SwiftUI
    /// redraws.
    func updatePaneBrowserOwner(paneId: UUID, owner: Pane.BrowserState.Owner) {
        for w in workspaces.indices {
            for t in workspaces[w].tabs.indices
            where workspaces[w].tabs[t].paneTree.allPaneIds.contains(paneId) {
                workspaces[w].tabs[t].paneTree.updateLeaves { pane in
                    guard pane.id == paneId, pane.kind == .browser else { return pane }
                    var updated = pane
                    if updated.browser != nil {
                        updated.browser?.owner = owner
                    } else {
                        updated.browser = Pane.BrowserState(url: "", owner: owner)
                    }
                    return updated
                }
                return
            }
        }
    }

    /// Mutates the persisted `url` field of a single browser pane. Used by
    /// the URL-click router (Plan 5) so a smart-reused free browser pane
    /// has its restore-url updated when re-navigated. Sibling of
    /// `updatePaneBrowserOwner`. No-op for non-browser leaves or unknown ids.
    func updatePaneBrowserURL(paneId: UUID, url: String) {
        for w in workspaces.indices {
            for t in workspaces[w].tabs.indices
            where workspaces[w].tabs[t].paneTree.allPaneIds.contains(paneId) {
                workspaces[w].tabs[t].paneTree.updateLeaves { pane in
                    guard pane.id == paneId, pane.kind == .browser else { return pane }
                    var updated = pane
                    if updated.browser != nil {
                        updated.browser?.url = url
                    } else {
                        updated.browser = Pane.BrowserState(url: url, owner: .free)
                    }
                    return updated
                }
                return
            }
        }
    }

    /// Walks every workspace's pane tree, reads the current working
    /// directory of each pane's foreground process via libproc, and
    /// writes it into `pane.cwd`. Called right before `AppModel.saveState`
    /// at app-quit time so the next launch can reopen each pane back at
    /// its last directory. No-op for panes whose terminal view isn't
    /// alive yet (e.g. an inactive workspace whose surfaces never got
    /// realized in this session — those panes keep whatever cwd they
    /// had when last persisted).
    func captureCurrentCwds(terminals: PaneTerminalRegistry = .shared) {
        for w in workspaces.indices {
            for t in workspaces[w].tabs.indices {
                workspaces[w].tabs[t].paneTree.updateLeaves { pane in
                    guard pane.kind == .terminal,
                          let view = terminals.view(for: pane.id),
                          let pid = view.foregroundPID,
                          let cwd = ProcUtils.processCwd(pid: pid)
                    else { return pane }
                    var updated = pane
                    updated.cwd = cwd
                    return updated
                }
            }
        }
    }

    /// Returns the most-recently-created Workspace whose `cwd`, after symlink
    /// resolution and standardization, matches `target`. Returns nil if no
    /// such Workspace exists. Used by the Finder service to reuse an existing
    /// Space rather than create a duplicate when the user picks
    /// "New Workspace in Nusto Here" on a folder that's already open.
    func findWorkspace(matchingCwd target: URL) -> Workspace? {
        let canonical = Self.canonicalizeCwd(target)
        return workspaces.last { ws in
            ws.cwd.map(Self.canonicalizeCwd) == canonical
        }
    }

    private static func canonicalizeCwd(_ url: URL) -> String {
        // Compare via .path (String) rather than URL: URL equality is
        // trailing-slash-sensitive — `URL(fileURLWithPath: "/tmp/")` and
        // `URL(fileURLWithPath: "/tmp")` produce non-equal standardizedFileURLs
        // even though they refer to the same directory. .path collapses that.
        // The trailing-slash strip catches a caller passing "/tmp/" directly;
        // .path itself emits a trailing slash only for root ("/").
        var path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if path.hasSuffix("/") && path.count > 1 { path.removeLast() }
        return path
    }

    /// Walks every browser pane in every workspace and resets owners
    /// whose `.agent(sid)` references a pane that's no longer present
    /// in any workspace tree. Used at app-launch time, before the
    /// controller is built, so a browser bonded to a terminal that was
    /// closed in a previous session (or whose paneId never makes it
    /// back into the tree on restart) ends up `.free` rather than
    /// referencing a dead session. Browsers bonded to terminals that
    /// ARE still in the tree are left untouched — the AI may attach
    /// later, or the pane may stay a plain shell, either is fine.
    nonisolated static func reconcilingBrowserOwnership(in workspaces: [Workspace]) -> [Workspace] {
        let allPaneIds = Set(workspaces.flatMap { $0.tabs.flatMap { $0.paneTree.allPaneIds } })
        var result = workspaces
        for w in result.indices {
            for t in result[w].tabs.indices {
                result[w].tabs[t].paneTree.updateLeaves { pane in
                    guard pane.kind == .browser,
                          case .agent(let sid) = pane.browser?.owner,
                          !allPaneIds.contains(sid)
                    else { return pane }
                    var updated = pane
                    updated.browser?.owner = .free
                    return updated
                }
            }
        }
        return result
    }

    /// Current name of the tab containing `paneId`, searched live across all
    /// workspaces. Read on every Remote publish tick so a manual tab rename
    /// propagates without re-registering the pane's terminal handle.
    func tabName(containingPaneId paneId: UUID) -> String? {
        for ws in workspaces {
            for tab in ws.tabs where tab.paneTree.allPaneIds.contains(paneId) {
                return tab.name
            }
        }
        return nil
    }

    /// Browser-pane ids whose owner is `.agent(terminalPaneId)` — i.e.
    /// browsers bonded to the given terminal. Returns an empty array for
    /// non-terminal panes (or terminals with no bonded browser). Used by
    /// the cascade-close path to find what comes down with a terminal.
    func bondedBrowserIds(forTerminalPane terminalPaneId: UUID) -> [UUID] {
        var out: [UUID] = []
        for ws in workspaces {
            for tab in ws.tabs where tab.paneTree.allPaneIds.contains(terminalPaneId) {
                Self.walkLeaves(in: tab.paneTree.root) { pane in
                    guard pane.kind == .browser,
                          case .agent(let sid) = pane.browser?.owner,
                          sid == terminalPaneId
                    else { return }
                    out.append(pane.id)
                }
            }
        }
        return out
    }

    /// True if closing `terminalPaneId` should prompt the user before
    /// taking down its bonded browser(s). Equivalent to "any bonded
    /// browser has navigated past its blank initial URL". Pure decision
    /// so the cascade-close orchestration in AppModel stays thin.
    func shouldConfirmCascadeClose(forTerminalPane terminalPaneId: UUID) -> Bool {
        var needsConfirm = false
        for ws in workspaces {
            for tab in ws.tabs where tab.paneTree.allPaneIds.contains(terminalPaneId) {
                Self.walkLeaves(in: tab.paneTree.root) { pane in
                    guard pane.kind == .browser,
                          case .agent(let sid) = pane.browser?.owner,
                          sid == terminalPaneId,
                          let url = pane.browser?.url, !url.isEmpty
                    else { return }
                    needsConfirm = true
                }
            }
        }
        return needsConfirm
    }

    private static func walkLeaves(in node: PaneNode, _ visit: (Pane) -> Void) {
        switch node {
        case .leaf(let p): visit(p)
        case .split(_, _, _, let l, let r):
            walkLeaves(in: l, visit)
            walkLeaves(in: r, visit)
        }
    }

    // MARK: - Tabs

    @discardableResult
    func createTab(in workspaceId: UUID, name: String) -> WorkspaceTab {
        let tab = WorkspaceTab(name: name)
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
            // Caller passed a stale id; return the un-anchored tab so the
            // type signature is satisfied. UI shouldn't get here.
            return tab
        }
        workspaces[w].tabs.append(tab)
        return tab
    }

    func activateTab(tabId: UUID, in workspaceId: UUID) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }),
              workspaces[w].activeTabId != tabId,
              let tab = workspaces[w].tabs.first(where: { $0.id == tabId }) else { return }
        if activeId == workspaceId,
           let paneId = tab.paneTree.focusedPaneId,
           tab.paneTree.allPanes.contains(where: { $0.id == paneId && $0.kind == .terminal }) {
            beginWorkspaceSwitch(paneId)
        }
        // P3.2: all runtime activeTabId writes go through the funnel so the
        // newly active tab is recorded as mounted. The funnel no-ops on
        // unknown workspace / tab ids.
        setActiveTab(tabId, in: workspaceId)
        // PTY spawn for the new tab's panes happens automatically when
        // SwiftUI renders the new pane tree (TerminalPane.makeNSView
        // either reuses an existing GhosttyTerminalView from
        // PaneTerminalRegistry or creates one). No controller-driven
        // spawn helper is needed.
    }

    func toggleGroupCollapse(groupId: UUID, in workspaceId: UUID) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
        guard let g = workspaces[w].tabGroups.firstIndex(where: { $0.id == groupId }) else { return }
        workspaces[w].tabGroups[g].collapsed.toggle()
    }

    @discardableResult
    func closeTab(tabId: UUID, in workspaceId: UUID) -> [UUID] {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return [] }
        guard let t = workspaces[w].tabs.firstIndex(where: { $0.id == tabId }) else { return [] }

        // Tear down every PTY in the closing tab. Mirrors the
        // workspace-close path (line ~75) which already does the same
        // across all tabs.
        let tearingDown = workspaces[w].tabs[t].paneTree.allPaneIds
        for paneId in tearingDown {
            PaneTerminalRegistry.shared.dispose(paneId: paneId)
        }
        let wasActive = workspaces[w].activeTabId == tabId
        workspaces[w].tabs.remove(at: t)
        // P3.4: unmount the closed tab. Reached by both the direct and the
        // confirm-pending close paths, so a cancelled confirmation never
        // unmounts anything.
        mountedTabIdsByWorkspace[workspaceId]?.remove(tabId)

        if workspaces[w].tabs.isEmpty {
            // Closing the last tab closes the workspace. This honours the
            // F2.9 spec rule and reuses the existing close(id:) invariant
            // that the controller always keeps one workspace alive.
            close(id: workspaceId)
            return tearingDown
        }

        if wasActive {
            let nextIdx = min(t, workspaces[w].tabs.count - 1)
            setActiveTab(workspaces[w].tabs[nextIdx].id, in: workspaceId)
        }
        return tearingDown
    }

    /// Plan A: close a tab whose tree was just emptied by an undo-able
    /// pane close, but only when the workspace still has other tabs — a
    /// workspace down to its last tab keeps the EmptyWorkspaceView
    /// placeholder instead. Reuses `closeTab`, which is safe here: an
    /// empty tree's `allPaneIds` is empty, so no PTYs are torn down (the
    /// quarantined panes stay alive for undo) while the mounted-set
    /// cleanup and neighbor-activation rule still run. An emptied
    /// background tab closes silently without touching `activeTabId`.
    /// Returns true when the tab was auto-closed.
    @discardableResult
    func closeTabIfEmptiedByPaneClose(tabId: UUID, in workspaceId: UUID) -> Bool {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.id == tabId }),
              workspaces[w].tabs[t].paneTree.isEmpty,
              workspaces[w].tabs.count > 1
        else { return false }
        closeTab(tabId: tabId, in: workspaceId)
        return true
    }

    /// Validates + applies a tab rename. Throws Workspace.NameError on
    /// invalid (empty / too-long). No-op when workspace or tab id is unknown.
    @discardableResult
    func renameTab(tabId: UUID, in workspaceId: UUID, to newName: String) throws -> Bool {
        try Workspace.validateName(newName)
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return false }
        guard let t = workspaces[w].tabs.firstIndex(where: { $0.id == tabId }) else { return false }
        workspaces[w].tabs[t].name = trimmed
        return true
    }

    /// Moves a tab within a workspace. `toIndex` is the index in the
    /// array AFTER removal — the same convention as `reorder(id:to:)`
    /// for workspaces. No-op when the workspace id is unknown, either
    /// index is out of range, or the move would change nothing.
    /// `activeTabId` is id-based, so the active tab follows the reorder
    /// on its own; `mountedTabIdsByWorkspace` is id-keyed too and needs
    /// no update. Persistence is the caller's job (`AppModel.saveState`).
    func moveTab(in workspaceId: UUID, fromIndex: Int, toIndex: Int) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
        guard fromIndex >= 0, fromIndex < workspaces[w].tabs.count,
              toIndex >= 0, toIndex < workspaces[w].tabs.count,
              fromIndex != toIndex else { return }
        let tab = workspaces[w].tabs.remove(at: fromIndex)
        workspaces[w].tabs.insert(tab, at: toIndex)
    }

    /// Moves a pane within one tab of a workspace, following the DFS leaf
    /// order the sidebar displays (`Workspace.paneItems(for:using:)`).
    /// `toIndex` is the index in the array AFTER removal — the same
    /// convention as `moveTab`. No-op when the workspace or tab id is
    /// unknown, either index is out of range, or the move would change
    /// nothing. Only leaf payloads are permuted; the split skeleton (and
    /// therefore the layout shape) is untouched.
    /// Persistence is the caller's job (`AppModel.saveState`).
    func movePane(in workspaceId: UUID, tabId: UUID, fromIndex: Int, toIndex: Int) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.id == tabId }) else { return }
        var ids = workspaces[w].tabs[t].paneTree.allPaneIds
        guard fromIndex >= 0, fromIndex < ids.count,
              toIndex >= 0, toIndex < ids.count,
              fromIndex != toIndex else { return }
        let paneId = ids.remove(at: fromIndex)
        ids.insert(paneId, at: toIndex)
        workspaces[w].tabs[t].paneTree.reorderLeaves(orderedPaneIds: ids)
    }

    /// Activates the tab at `index` in the currently-active workspace.
    /// No-op if no active workspace, or if the index is out of bounds.
    func activateTab(atIndex index: Int) {
        guard let activeId,
              let w = workspaces.firstIndex(where: { $0.id == activeId }),
              index >= 0, index < workspaces[w].tabs.count else { return }
        activateTab(tabId: workspaces[w].tabs[index].id, in: activeId)
    }

    /// Cycles to the next tab in the active workspace (wraps around).
    func cycleToNextTab() {
        guard let activeId,
              let w = workspaces.firstIndex(where: { $0.id == activeId }) else { return }
        let tabs = workspaces[w].tabs
        guard !tabs.isEmpty,
              let currentIdx = tabs.firstIndex(where: { $0.id == workspaces[w].activeTabId }) else { return }
        let nextIdx = (currentIdx + 1) % tabs.count
        activateTab(tabId: tabs[nextIdx].id, in: activeId)
    }

    /// Cycles to the previous tab in the active workspace (wraps around).
    func cycleToPrevTab() {
        guard let activeId,
              let w = workspaces.firstIndex(where: { $0.id == activeId }) else { return }
        let tabs = workspaces[w].tabs
        guard !tabs.isEmpty,
              let currentIdx = tabs.firstIndex(where: { $0.id == workspaces[w].activeTabId }) else { return }
        let prevIdx = (currentIdx - 1 + tabs.count) % tabs.count
        activateTab(tabId: tabs[prevIdx].id, in: activeId)
    }

    /// Cycles to the next workspace (wraps around).
    func cycleToNextWorkspace() {
        guard !workspaces.isEmpty,
              let activeId,
              let currentIdx = workspaces.firstIndex(where: { $0.id == activeId }) else { return }
        let nextIdx = (currentIdx + 1) % workspaces.count
        activate(id: workspaces[nextIdx].id)
    }

    /// Cycles to the previous workspace (wraps around).
    func cycleToPrevWorkspace() {
        guard !workspaces.isEmpty,
              let activeId,
              let currentIdx = workspaces.firstIndex(where: { $0.id == activeId }) else { return }
        let prevIdx = (currentIdx - 1 + workspaces.count) % workspaces.count
        activate(id: workspaces[prevIdx].id)
    }

    /// Adds three AI panes (Claude Code + Codex + Kimi) to the workspace so
    /// the sidebar subtitle list has something to render before the real
    /// AI-spawn flow is wired up. Used from the workspace tab context
    /// menu — explicit, dev-only affordance.
    func injectDemoAIPanes(in workspaceId: UUID) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }),
              let t = workspaces[w].tabs.firstIndex(where: { $0.id == workspaces[w].activeTabId })
        else { return }
        let home = NSString(string: NSHomeDirectory()).expandingTildeInPath
        guard let focused = workspaces[w].tabs[t].paneTree.focusedPaneId else { return }
        let cc = Pane(
            kind: .terminal, title: "claude",
            aiKind: .claudeCode,
            cwd: home + "/work/gitlab/nusto"
        )
        workspaces[w].tabs[t].paneTree.splitRight(of: focused, with: cc)
        // Split again off the new claude pane so we end up with four
        // panes in the workspace: original shell, claude, codex, kimi.
        let cx = Pane(
            kind: .terminal, title: "codex",
            aiKind: .codex,
            cwd: home + "/work/gitlab/nusto-infra"
        )
        workspaces[w].tabs[t].paneTree.splitRight(of: cc.id, with: cx)
        let km = Pane(
            kind: .terminal, title: "kimi",
            aiKind: .kimi,
            cwd: home + "/work/gitlab/nusto-web"
        )
        workspaces[w].tabs[t].paneTree.splitRight(of: cx.id, with: km)
    }
}
