// nusto - AGPL-3.0+ — Adapted for nusto from manaflow-ai/cmux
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
import GhosttyKit

/// AppKit view that hosts a libghostty surface. Owns a `TerminalSurface`,
/// forwards key + mouse + focus + resize events into it, and acts as the
/// drawable surface ghostty's renderer composites into.
///
/// Minimum viable port from cmux's 13 K-line GhosttyNSView. Deliberately
/// excludes: search overlay, drag-and-drop, image transfer, SSH detection,
/// link hit-testing, scrollbar custom rendering, keyboard copy mode,
/// quicklook, IME composition beyond default insertText, accessibility
/// extras. These are all post-MVP.
@MainActor
final class GhosttyTerminalView: NSView {
    // Configuration captured at start() time, read by viewDidMoveToWindow.
    private(set) var executable: String?
    private(set) var args: [String] = []
    private(set) var cwd: URL?
    private(set) var env: [String: String] = [:]

    private var surface: TerminalSurface?
    private var refreshScheduled = false

    /// `true` once start(...) has been called. The actual ghostty surface is
    /// only created when the view is in a window (so it has a backing layer
    /// and a sensible initial size).
    private var didStart = false

    /// Optional click hook so the SwiftUI parent can sync its focused-pane
    /// state with whatever AppKit considers first responder.
    var onMouseDown: (() -> Void)?

    // MARK: - Lifecycle

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        // Backing layer must exist before the surface is created — ghostty
        // installs its CAMetalLayer as a sublayer of `self.layer`.
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GhosttyTerminalView does not support NSCoder.")
    }

    deinit {
        // Surface holds a weak reference to us; tear it down explicitly so
        // the child PTY is reaped before our layer goes away. deinit can run
        // off-main; teardown hops to main via the surface's own deinit.
        // No additional work needed here.
    }

    // MARK: - Public surface

    func start(
        executable: String,
        args: [String] = [],
        cwd: URL? = nil,
        env: [String: String] = [:]
    ) {
        self.executable = executable
        self.args = args
        self.cwd = cwd
        self.env = env
        self.didStart = true
        // If we're already in a window, create the surface now; otherwise
        // viewDidMoveToWindow will do it.
        if window != nil { createSurfaceIfNeeded() }
    }

    func refreshLayoutAfterRemount() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
            self.layer?.frame = self.bounds
            self.applyCurrentSizeAndScale()
        }
    }

    private func createSurfaceIfNeeded() {
        guard surface == nil, didStart, window != nil else { return }
        // Stitch executable + args into a single "command" string. ghostty
        // will pass this to /bin/sh -c.
        var command: String?
        if let exe = executable, !exe.isEmpty {
            if args.isEmpty {
                command = exe
            } else {
                command = ([exe] + args).joined(separator: " ")
            }
        }
        surface = TerminalSurface(
            view: self,
            command: command,
            workingDirectory: cwd,
            env: env
        )
        // Initial size + scale push.
        applyCurrentSizeAndScale()
    }

    private func applyCurrentSizeAndScale() {
        guard let surface else { return }
        let scale = window?.backingScaleFactor ?? 2.0
        surface.setContentScale(x: scale, y: scale)
        let size = bounds.size
        let pixelW = UInt32(max(1, size.width * scale))
        let pixelH = UInt32(max(1, size.height * scale))
        surface.setSize(width: pixelW, height: pixelH)
    }

    // MARK: - View lifecycle

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            createSurfaceIfNeeded()
            refreshLayoutAfterRemount()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyCurrentSizeAndScale()
    }

    override func layout() {
        super.layout()
        layer?.frame = bounds
        applyCurrentSizeAndScale()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyCurrentSizeAndScale()
    }

    // MARK: - Focus

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { surface?.setFocus(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { surface?.setFocus(false) }
        return ok
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        guard let surface else { super.keyDown(with: event); return }
        let mods = ghosttyMods(from: event.modifierFlags)
        // Send the key + the resolved text in one shot. ghostty handles ASCII
        // and most printable keys this way without us needing to plumb
        // interpretKeyEvents / NSTextInputClient. IME composition is a
        // post-MVP follow-up.
        let textForKey: String? = event.characters
        _ = surface.sendKey(
            action: GHOSTTY_ACTION_PRESS,
            mods: mods,
            keycode: UInt32(event.keyCode),
            text: textForKey
        )
    }

    override func keyUp(with event: NSEvent) {
        guard let surface else { super.keyUp(with: event); return }
        let mods = ghosttyMods(from: event.modifierFlags)
        let none: String? = nil
        _ = surface.sendKey(
            action: GHOSTTY_ACTION_RELEASE,
            mods: mods,
            keycode: UInt32(event.keyCode),
            text: none
        )
    }

    override func flagsChanged(with event: NSEvent) {
        // Modifier-only press (e.g. Shift). ghostty wants this so it can
        // track mod state for things like shift-click to extend selection.
        guard let surface else { super.flagsChanged(with: event); return }
        let mods = ghosttyMods(from: event.modifierFlags)
        let none: String? = nil
        _ = surface.sendKey(
            action: GHOSTTY_ACTION_PRESS,
            mods: mods,
            keycode: UInt32(event.keyCode),
            text: none
        )
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        // Make ourselves first responder so keyDown reaches us afterwards.
        window?.makeFirstResponder(self)
        // Tell the SwiftUI parent so it can sync its focused-pane state
        // (without this, clicking a different pane sends keys here but
        // the focus dim stays on the previously focused pane).
        onMouseDown?()
        forwardMouseButton(event: event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
    }

    override func mouseUp(with event: NSEvent) {
        forwardMouseButton(event: event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
    }

    override func rightMouseDown(with event: NSEvent) {
        forwardMouseButton(event: event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT)
    }

    override func rightMouseUp(with event: NSEvent) {
        forwardMouseButton(event: event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT)
    }

    override func mouseDragged(with event: NSEvent) {
        forwardMousePos(event: event)
    }

    override func mouseMoved(with event: NSEvent) {
        forwardMousePos(event: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        // ghostty wants scroll deltas in pixels, positive y = scroll up.
        var dx = event.scrollingDeltaX
        var dy = event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas {
            dx *= 10
            dy *= 10
        }
        surface.sendMouseScroll(x: dx, y: dy, mods: 0)
    }

    private func forwardMouseButton(event: NSEvent,
                                    state: ghostty_input_mouse_state_e,
                                    button: ghostty_input_mouse_button_e) {
        guard let surface else { return }
        let mods = ghosttyMods(from: event.modifierFlags)
        forwardMousePos(event: event)
        _ = surface.sendMouseButton(state: state, button: button, mods: mods)
    }

    private func forwardMousePos(event: NSEvent) {
        guard let surface else { return }
        let local = convert(event.locationInWindow, from: nil)
        let mods = ghosttyMods(from: event.modifierFlags)
        // ghostty wants top-left origin, in points (it scales internally).
        let scale = window?.backingScaleFactor ?? 2.0
        surface.sendMousePos(x: local.x * scale, y: local.y * scale, mods: mods)
    }

    // MARK: - Clipboard
    // (paste/pasteAsPlainText aren't on NSResponder, so no override; @objc
    // makes them visible to the menu's first-responder lookup.)

    @objc func paste(_ sender: Any?) {
        guard let str = NSPasteboard.general.string(forType: .string) else { return }
        surface?.sendText(str)
    }

    @objc func pasteAsPlainText(_ sender: Any?) {
        paste(sender)
    }

    /// Public hook for programmatically injecting text into the running PTY
    /// (used by the @memory picker shortcut). No-op if the surface isn't up.
    func injectText(_ text: String) {
        surface?.sendText(text)
    }

    /// PID currently in the foreground of this pane's PTY. Used by per-pane
    /// AI detection — when foregroundPID is `claude`/`codex`/etc., the pane
    /// is treated as an AI session.
    var foregroundPID: Int32? { surface?.foregroundPID }

    /// TTY device path for matching hook callbacks back to this pane.
    var ttyName: String? { surface?.ttyName }

    func remoteForegroundPID() -> Int32? {
        foregroundPID
    }

    func remoteVisibleTextSnapshot() -> String {
        surface?.readVisibleText() ?? ""
    }

    func injectRemoteInput(_ input: RemoteInput) {
        switch input {
        case .text(let text):
            injectText(text)
        case .action(.enter):
            surface?.sendRemoteEnter()
        case .action(.escape):
            surface?.sendRemoteEscape()
        }
    }

    // MARK: - Right-click menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        if let sel = surface?.readSelection(), !sel.isEmpty {
            let copy = NSMenuItem(title: "Copy", action: #selector(copySelection(_:)), keyEquivalent: "")
            copy.target = self
            menu.addItem(copy)
            let save = NSMenuItem(title: "Save as memory…",
                                  action: #selector(saveSelectionAsMemoryAction(_:)),
                                  keyEquivalent: "")
            save.target = self
            menu.addItem(save)
        }
        let paste = NSMenuItem(title: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        paste.target = self
        menu.addItem(paste)
        return menu
    }

    @objc private func copySelection(_ sender: Any?) {
        guard let sel = surface?.readSelection(), !sel.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(sel, forType: .string)
    }

    @objc private func saveSelectionAsMemoryAction(_ sender: Any?) {
        guard let sel = surface?.readSelection(), !sel.isEmpty else { return }
        NotificationCenter.default.post(
            name: .nustoSaveSelectionAsMemory,
            object: nil,
            userInfo: ["text": sel]
        )
    }

    // MARK: - Modifier mapping

    private func ghosttyMods(from flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var raw: UInt32 = 0
        if flags.contains(.shift)    { raw |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control)  { raw |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option)   { raw |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command)  { raw |= GHOSTTY_MODS_SUPER.rawValue }
        if flags.contains(.capsLock) { raw |= GHOSTTY_MODS_CAPS.rawValue }
        return ghostty_input_mods_e(rawValue: raw)
    }
}
