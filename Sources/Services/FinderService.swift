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
import Combine

/// macOS Finder Services entry points. Registered as
/// `NSApp.servicesProvider` in `applicationWillFinishLaunching`. The
/// two `@objc` selectors are referenced by `NSMessage` keys in the
/// `NSServices` array of `Resources/Info.plist`.
@MainActor
final class FinderService: NSObject {
    private let appModel: AppModel
    /// Pending action that arrived before `appModel.isReady`. We hold a
    /// single closure (not a queue) — repeated cold-launch invocations
    /// while still hydrating are vanishingly rare, and overwriting with
    /// the latest matches the user's most recent intent.
    private var pendingAction: (() -> Void)?
    private var readinessCancellable: AnyCancellable?

    init(appModel: AppModel) {
        self.appModel = appModel
        super.init()
        // Drain pendingAction once isReady flips true. Cancels itself
        // after firing so we don't keep a strong sink around.
        readinessCancellable = appModel.$isReady
            .filter { $0 }
            .sink { [weak self] _ in
                guard let self else { return }
                self.pendingAction?()
                self.pendingAction = nil
                self.readinessCancellable?.cancel()
            }
    }

    // MARK: - Service handlers (must remain @objc with this exact shape)

    @objc func openWorkspace(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let dir = Self.firstDirectory(from: pasteboard) else {
            error.pointee = "No file or folder selected" as NSString
            return
        }
        run { [weak self] in self?.handleNewWorkspace(at: dir) }
    }

    @objc func openPane(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let dir = Self.firstDirectory(from: pasteboard) else {
            error.pointee = "No file or folder selected" as NSString
            return
        }
        run { [weak self] in self?.handleNewPane(at: dir) }
    }

    // MARK: - Action handlers

    private func handleNewWorkspace(at dir: URL) {
        if let existing = appModel.workspaces.findWorkspace(matchingCwd: dir) {
            appModel.workspaces.activate(id: existing.id)
            appModel.showFooterToast(String(
                format: String(localized: "finder.toast.reusedSpace"),
                existing.name
            ))
        } else {
            let existingNames = appModel.workspaces.workspaces.map(\.name)
            let name = Self.uniqueWorkspaceName(
                dir.lastPathComponent,
                existing: existingNames
            )
            _ = appModel.workspaces.create(name: name, cwd: dir)
        }
        Self.bringWindowForward()
    }

    private func handleNewPane(at dir: URL) {
        if let activeId = appModel.workspaces.activeId {
            appModel.workspaces.splitFocusedRight(in: activeId, cwd: dir)
        } else {
            handleNewWorkspace(at: dir)
        }
        Self.bringWindowForward()
    }

    // MARK: - Helpers

    /// If `appModel.isReady`, run on the main queue immediately; else
    /// stash the action for the readiness sink to drain.
    private func run(_ action: @escaping () -> Void) {
        if appModel.isReady {
            DispatchQueue.main.async { action() }
        } else {
            pendingAction = action
        }
    }

    /// Resolves a pasteboard payload to a directory URL. File URLs return
    /// their parent directory. Returns nil if no usable URL is present.
    static func firstDirectory(from pasteboard: NSPasteboard) -> URL? {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL],
              let first = urls.first else {
            return nil
        }
        return resolveDirectory(from: first)
    }

    /// File URL → its parent. Directory URL → itself. Both standardized.
    static func resolveDirectory(from url: URL) -> URL {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let dir: URL = (exists && isDir.boolValue)
            ? url
            : url.deletingLastPathComponent()
        return dir.standardizedFileURL
    }

    /// Returns `base` if no Workspace already uses it, else `base (2)`,
    /// `base (3)`, etc. Mirrors macOS Finder's duplicate-naming style.
    static func uniqueWorkspaceName(_ base: String, existing: [String]) -> String {
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base) (\(n))") {
            n += 1
        }
        return "\(base) (\(n))"
    }

    private static func bringWindowForward() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.canBecomeKey }?.makeKeyAndOrderFront(nil)
    }
}
