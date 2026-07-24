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
import AppKit

@MainActor
final class WorkspaceTabRenameVM: ObservableObject {
    @Published var draft: String
    @Published var isEditing: Bool = false
    /// The last committed name. Tracks across edits so the cancel target
    /// follows the workspace's current name. Was a `let` set at
    /// construction time, which left a renamed workspace's edit field
    /// pre-populated with its long-stale "Workspace N" original.
    private(set) var committedName: String

    /// The one edit session currently active across all callers (sidebar
    /// workspace headers, tab rows, the top tab bar). Weak so a released
    /// VM can't pin the slot; the next `startEditing` simply takes over.
    private static weak var active: WorkspaceTabRenameVM?

    /// Write-through callback installed by `TabRenameField` so a session
    /// committed from the outside (`commitActive` / single-active
    /// enforcement) still persists its name — `commit()` alone only
    /// updates VM state, the model write lives in the field's callback.
    var onCommitted: ((String) -> Void)?

    init(initialName: String) {
        self.committedName = initialName
        self.draft = initialName
    }

    func startEditing(currentName: String) {
        // Only one edit session at a time: opening a new one commits the
        // previous (confirm-and-exit), same semantics as click-away.
        Self.commitActive()
        Self.active = self
        committedName = currentName
        draft = currentName
        isEditing = true
    }

    @discardableResult
    func commit() -> String? {
        guard isEditing else { return nil }
        defer { isEditing = false }
        if Self.active === self { Self.active = nil }
        do {
            try Workspace.validateName(draft)
            let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            committedName = trimmed
            return trimmed
        } catch {
            draft = committedName
            return nil
        }
    }

    func cancel() {
        guard isEditing else { return }
        if Self.active === self { Self.active = nil }
        draft = committedName
        isEditing = false
    }

    /// Commits the currently active edit session (if any), persisting its
    /// name. App-level "click anywhere else confirms" guarantee that does
    /// not rely on the AppKit click monitor in `NustoRenameField`.
    static func commitActive() {
        guard let vm = active, vm.isEditing else { return }
        if let name = vm.commit() {
            vm.onCommitted?(name)
        }
    }
}

/// AppKit text field backing `TabRenameField`. Owns its key-equivalent
/// dispatch because `NSMenu.performKeyEquivalent` doesn't reach Edit-menu
/// items reliably in a SwiftUI app that declares a `Settings` Scene —
/// the same root cause `GhosttyTerminalView.performKeyEquivalent`
/// (Sources/Terminal/GhosttyTerminalView.swift:320-339) documents.
final class NustoRenameTextField: NSTextField {

    /// When true, grabs first responder the first time the view lands in
    /// a window (mirrors the old SwiftUI `.onAppear { isFocused = true }`).
    /// NSTextField's becomeFirstResponder selects the whole contents, so
    /// the rename field opens with all text selected, as before.
    var focusOnAppear = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard focusOnAppear, window != nil else { return }
        focusOnAppear = false
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    enum EditCommand: Equatable {
        case paste, cut, copy, selectAll
    }

    /// Maps a key equivalent to an editing command: ⌘V/⌘X/⌘C/⌘A only.
    /// ⌘Z intentionally returns nil so the event keeps walking the
    /// responder chain to the field editor's own undo manager (I2.3).
    static func editCommand(for event: NSEvent) -> EditCommand? {
        guard event.type == .keyDown else { return nil }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods == .command else { return nil }
        switch event.charactersIgnoringModifiers {
        case "v": return .paste
        case "x": return .cut
        case "c": return .copy
        case "a": return .selectAll
        default: return nil
        }
    }

    /// Only consumes the event while our field editor is the window's
    /// first responder, so other panes / text fields keep their own ⌘V.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let editor = currentEditor(),
              window?.firstResponder === editor,
              let command = Self.editCommand(for: event) else {
            return super.performKeyEquivalent(with: event)
        }
        switch command {
        case .paste: editor.paste(nil)
        case .cut: editor.cut(nil)
        case .copy: editor.copy(nil)
        case .selectAll: editor.selectAll(nil)
        }
        return true
    }
}

/// `NSViewRepresentable` bridge between SwiftUI state and
/// `NustoRenameTextField` (I2.1/I2.2). The Coordinator is the field's
/// delegate: it pushes edits into the `text` binding, commits on
/// end-editing (Return / focus loss — same behaviour as the old SwiftUI
/// `.onSubmit` + focus-loss commit), and cancels on Esc.
struct NustoRenameFieldRepresentable: NSViewRepresentable {
    @Binding var text: String
    var onCommit: () -> Void
    var onCancel: () -> Void
    var becomeFirstResponderOnAppear: Bool = true

    func makeNSView(context: Context) -> NustoRenameTextField {
        let field = NustoRenameTextField(frame: .zero)
        field.stringValue = text
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        field.textColor = .white
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.focusOnAppear = becomeFirstResponderOnAppear
        return field
    }

    func updateNSView(_ field: NustoRenameTextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onCommit = onCommit
        context.coordinator.onCancel = onCancel
        // Don't fight the field editor while the user is typing — the
        // coordinator pushes edits into the binding; this branch only
        // covers external resets (e.g. cancel restoring the old draft).
        if field.currentEditor() == nil, field.stringValue != text {
            field.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onCommit: onCommit, onCancel: onCancel)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onCommit: () -> Void
        var onCancel: () -> Void
        /// True between begin- and end-editing. Guards against the
        /// duplicate `controlTextDidEndEditing` that fires when SwiftUI
        /// removes the field mid-session (commit/cancel swaps the view
        /// out and AppKit ends editing during teardown).
        private var isActiveSession = false
        /// Set by the Esc path so the ensuing end-editing notification
        /// doesn't also commit the abandoned draft.
        private var didCancel = false
        /// Click-away-to-commit: installed while the field edits. AppKit
        /// only ends editing when focus MOVES — clicks on non-focusable
        /// blank areas (sidebar dead space) leave the field editing
        /// forever, which reads as "rename won't close". The monitor
        /// yanks first responder on any mouse-down outside the field, so
        /// click-away commits exactly like Return.
        private var clickMonitor: Any?
        private weak var field: NSTextField?

        init(text: Binding<String>, onCommit: @escaping () -> Void, onCancel: @escaping () -> Void) {
            self.text = text
            self.onCommit = onCommit
            self.onCancel = onCancel
        }

        deinit {
            if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        }

        func controlTextDidBeginEditing(_ note: Notification) {
            isActiveSession = true
            field = note.object as? NSTextField
            installClickMonitor()
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func controlTextDidEndEditing(_ note: Notification) {
            removeClickMonitor()
            guard isActiveSession else { return }
            isActiveSession = false
            if didCancel {
                didCancel = false
                return
            }
            if let field = note.object as? NSTextField {
                text.wrappedValue = field.stringValue
            }
            onCommit()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                didCancel = true
                onCancel()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                // Return with an UNMODIFIED draft never triggers
                // controlTextDidEndEditing (AppKit sees nothing to end),
                // which read as "Enter doesn't exit". Commit explicitly —
                // idempotent against the end-editing path via the VM's
                // isEditing guard.
                text.wrappedValue = textView.string
                onCommit()
                return true
            }
            return false
        }

        // MARK: - Click-away commit

        private func installClickMonitor() {
            guard clickMonitor == nil else { return }
            clickMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                guard let self, let field = self.field, let window = field.window else { return event }
                if event.window !== window {
                    // Click landed in another window — treat as outside.
                    window.makeFirstResponder(nil)
                    return event
                }
                let pointInField = field.convert(event.locationInWindow, from: nil)
                if !field.bounds.contains(pointInField) {
                    window.makeFirstResponder(nil)
                }
                return event
            }
        }

        private func removeClickMonitor() {
            if let monitor = clickMonitor {
                NSEvent.removeMonitor(monitor)
                clickMonitor = nil
            }
            field = nil
        }
    }
}

/// Inline rename field. Public surface unchanged: same `vm` + `onCommit`
/// as the previous SwiftUI-TextField version (I2 spec, component
/// contracts). Internals are now the NSTextField bridge above so that
/// ⌘V/⌘X/⌘C/⌘A work (I2). The SwiftUI pill styling is kept (I2.5).
struct TabRenameField: View {
    @ObservedObject var vm: WorkspaceTabRenameVM
    let onCommit: (String) -> Void

    var body: some View {
        NustoRenameFieldRepresentable(
            text: $vm.draft,
            onCommit: {
                if let name = vm.commit() { onCommit(name) }
            },
            onCancel: { vm.cancel() },
            becomeFirstResponderOnAppear: true
        )
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.black.opacity(0.45))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Palette.cyan.opacity(0.55), lineWidth: 1)
                )
        )
        // Lets `WorkspaceTabRenameVM.commitActive()` persist this session's
        // name when it is committed from the outside (single-active
        // enforcement / app-level click-away).
        .onAppear { vm.onCommitted = onCommit }
        .onDisappear {
            if vm.onCommitted != nil { vm.onCommitted = nil }
        }
    }
}
