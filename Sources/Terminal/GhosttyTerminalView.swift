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
/// excludes: search overlay, image transfer, SSH detection, link
/// hit-testing, scrollbar custom rendering, keyboard copy mode, quicklook,
/// accessibility extras. These are all post-MVP.
@MainActor
final class GhosttyTerminalView: NSView, @preconcurrency NSTextInputClient,
    TerminalVisibilityControlling {
    // Configuration captured at start() time, read by viewDidMoveToWindow.
    private(set) var executable: String?
    private(set) var args: [String] = []
    private(set) var cwd: URL?
    private(set) var env: [String: String] = [:]

    private var surface: TerminalSurface?
    private var refreshScheduled = false

    /// Notification tokens for window-level backing/screen changes. Tracked
    /// so we can re-pull `backingScaleFactor` + force a ghostty redraw when
    /// the window crosses to a display with a different scale — relying on
    /// `viewDidChangeBackingProperties` alone leaves the terminal rendered
    /// at the old DPI until some other resize event happens.
    /// `nonisolated(unsafe)` so deinit can clean up.
    nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []

    /// Mouse-down location (view coords). Set on mouseDown, cleared on mouseUp.
    /// Used to detect drag-out distance.
    private var dragMouseDownPoint: NSPoint?

    /// Active drag-out session source. Non-nil between drag-start and end.
    private var dragSession: PaneTextDragSource?

    /// `true` once start(...) has been called. The actual ghostty surface is
    /// only created when the view is in a window (so it has a backing layer
    /// and a sensible initial size).
    private var didStart = false

    /// Optional click hook so the SwiftUI parent can sync its focused-pane
    /// state with whatever AppKit considers first responder.
    var onMouseDown: (() -> Void)?

    /// Pane id this view is registered for. Set by `PaneTerminalRegistry.
    /// register(_:for:)` and used to dispatch the plain-click URL short-
    /// circuit through `openURLSink` (which expects a paneId so it can
    /// route to a browser pane in the same workspace).
    var assignedPaneId: UUID?

    /// URL currently under the cursor as reported by ghostty's
    /// `MOUSE_OVER_LINK` action, or nil when the cursor isn't on a link.
    /// AppModel pushes updates via `setCurrentLinkURL`. Read in `mouseUp`
    /// to decide whether a plain click should fire `OPEN_URL` ourselves.
    private var currentLinkURL: String?

    /// Public setter for `currentLinkURL`. Called by AppModel's
    /// `mouseOverLinkSink` after looking up the view for a paneId.
    func setCurrentLinkURL(_ url: String?) {
        currentLinkURL = url
    }

    // MARK: - IME state

    /// IME preedit (composing) text. While `length > 0`, an IME is in the
    /// middle of a composition — key events go to it, not to ghostty.
    private var markedText = NSMutableAttributedString()
    private var markedSelectedRange = NSRange(location: NSNotFound, length: 0)

    /// Set to `[]` for the duration of `keyDown` so `insertText` (called
    /// synchronously from `interpretKeyEvents`) accumulates committed text
    /// instead of forwarding it immediately. After `interpretKeyEvents`
    /// returns we replay the accumulated chunks via `surface.sendText`,
    /// or fall back to `sendKey` if nothing was collected.
    private var keyTextAccumulator: [String]?

    // MARK: - Lifecycle

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        // Backing layer must exist before the surface is created — ghostty
        // installs its CAMetalLayer as a sublayer of `self.layer`. Layer is
        // fully transparent: ghostty itself runs with `background-opacity = 0`
        // (see GhosttyApp), and the user-controllable tint comes from
        // BackgroundView at the window level — adding a second black layer
        // here would double-darken panes vs. the sidebar / chrome.
        layer = CALayer()
        layer?.backgroundColor = NSColor.clear.cgColor
        registerForDraggedTypes([.fileURL, .URL, .string])
    }

    /// Kept for ABI with `TerminalPane`; the per-view tint moved to
    /// `BackgroundView` at the window level so opacity reads the same in
    /// terminal panes and chrome. No-op until that contract changes.
    func applyWindowOpacity(_ opacity: Double) {
        _ = opacity
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GhosttyTerminalView does not support NSCoder.")
    }

    deinit {
        // Surface holds a weak reference to us; tear it down explicitly so
        // the child PTY is reaped before our layer goes away. deinit can run
        // off-main; teardown hops to main via the surface's own deinit.
        let nc = NotificationCenter.default
        for token in windowObservers { nc.removeObserver(token) }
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

    func setOccluded(_ occluded: Bool) -> TerminalVisibilityResult {
        surface?.setOccluded(occluded) ?? .unavailable
    }

    func refreshAfterBecomingVisible() -> TerminalVisibilityResult {
        guard let surface, surface.handle != nil else { return .unavailable }
        surface.refresh()
        return .accepted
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
        // ghostty replaces our view's layer with its own CAMetalLayer
        // subclass, which makes the view layer-HOSTING (not layer-backed).
        // AppKit only auto-propagates `contentsScale` to layer-backed
        // views on display change; layer-hosting views keep whatever value
        // was set at init. ghostty's renderer computes its drawable size
        // from `layer.bounds × layer.contentsScale`, so without this
        // explicit update the next frame is rasterized at the OLD DPI and
        // gets composited at the wrong visual size after the window
        // crosses to a display with a different scale factor.
        layer?.contentsScale = scale
        surface.setContentScale(x: scale, y: scale)
        let size = bounds.size
        let pixelW = UInt32(max(1, size.width * scale))
        let pixelH = UInt32(max(1, size.height * scale))
        surface.setSize(width: pixelW, height: pixelH)
    }

    // MARK: - View lifecycle

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// Continuous mouseMoved delivery for ghostty's ⌘+hover URL detection.
    /// Without a tracking area AppKit only sends mouseMoved while a button
    /// is down, so ghostty never sees the cursor wandering over a URL and
    /// cmd+click on a link silently no-ops (no OPEN_URL action fires
    /// because the URL was never marked active by hover). `.inVisibleRect`
    /// auto-resizes the area so we don't need to track view resizes.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()
        if let window {
            installWindowObservers(on: window)
            createSurfaceIfNeeded()
            refreshLayoutAfterRemount()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        // Re-pull scale AND kick a ghostty redraw — without the explicit
        // refresh the surface keeps rasterizing at the previous DPI until
        // something else (a resize, focus change) triggers a paint.
        reapplyForBackingChange()
    }

    /// Wires up window-level observers so dragging the window between
    /// displays with different `backingScaleFactor` values immediately
    /// rebuilds the terminal at the new pixel size. `viewDidChangeBacking-
    /// Properties` covers the in-place case but is unreliable for SwiftUI-
    /// hosted NSViews when the window crosses screens; observing the
    /// window's own notifications is the reliable signal.
    private func installWindowObservers(on window: NSWindow) {
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didChangeBackingPropertiesNotification,
            NSWindow.didChangeScreenNotification,
        ]
        for name in names {
            let token = nc.addObserver(
                forName: name,
                object: window,
                queue: nil
            ) { [weak self] _ in
                // AppKit posts these on main; hop through DispatchQueue.main
                // to satisfy MainActor isolation for the @MainActor view.
                DispatchQueue.main.async { [weak self] in
                    self?.reapplyForBackingChange()
                }
            }
            windowObservers.append(token)
        }
    }

    private func removeWindowObservers() {
        let nc = NotificationCenter.default
        for token in windowObservers { nc.removeObserver(token) }
        windowObservers.removeAll()
    }

    private func reapplyForBackingChange() {
        applyCurrentSizeAndScale()
        surface?.refresh()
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
        if ok {
            surface?.setFocus(true)
            if let paneId = assignedPaneId {
                SecureInputCoordinator.shared.setFocused(true, paneId: paneId)
            }
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            surface?.setFocus(false)
            if let paneId = assignedPaneId {
                SecureInputCoordinator.shared.setFocused(false, paneId: paneId)
            }
        }
        return ok
    }

    // MARK: - Keyboard

    /// AppKit's `NSMenu.performKeyEquivalent` dispatch is unreliable inside
    /// SwiftUI apps that declare a `Settings { ... }` Scene — SwiftUI's
    /// AppKitApplication ends up returning `false` from the Edit-menu key
    /// equivalent walk, so ⌘V / ⌘Z never reach the menu items' actions and
    /// fall through to `keyDown` as a literal "v" / "z" keypress. Ghostty's
    /// own macOS app (`SurfaceView_AppKit.swift`) intercepts cmd+key here
    /// for the same reason. We only consume the event when we're the active
    /// first responder so other panes / text fields keep their own ⌘V.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "v":
            paste(self)
            return true
        case "z":
            NotificationCenter.default.post(name: .nustoUndoClosePane, object: nil)
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let surface else { super.keyDown(with: event); return }

        // Route through the IME first. interpretKeyEvents synchronously
        // dispatches into NSTextInputClient — insertText for a commit,
        // setMarkedText for an in-progress composition, doCommand for
        // navigation keys. We snapshot the marked-text state to tell apart
        // "just exited a composition" from "no IME activity at all".
        let hadMarked = markedText.length > 0
        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }
        interpretKeyEvents([event])

        // Push the resulting preedit state to libghostty so the terminal
        // renders the in-progress pinyin under the cursor (without this,
        // only the floating candidate window appears and the input area
        // looks empty during composition).
        syncPreedit(clearIfNeeded: hadMarked)

        // Flush any committed text BEFORE checking whether composition is
        // still active. A single keystroke can both commit (insertText) and
        // start a new composition (setMarkedText) — e.g. typing pinyin past
        // a full conversion, or pressing space-to-confirm. Returning on the
        // active-composition check first dropped the committed chunk.
        //
        // If `insertText` ran at all, the IME consumed this keystroke
        // (this covers plain ABC English input as well as Chinese commit),
        // so we must NOT also forward the keycode below — otherwise every
        // English letter gets sent twice.
        if let acc = keyTextAccumulator, !acc.isEmpty {
            for text in acc { surface.sendText(text) }
            keyTextAccumulator = []
            return
        }

        // Composition still active — IME owns the keystroke, the floating
        // candidate window handles display.
        if markedText.length > 0 { return }

        // Composition was canceled by this key (e.g. Esc during preedit).
        // The keycode itself wasn't the user's intent.
        if hadMarked { return }

        // No IME activity. Forward as a normal key event so ghostty's keymap
        // (escape sequences for arrows / ctrl combos / etc.) applies.
        //
        // For arrows / function / page-nav keys, AppKit reports `characters`
        // as private-use-area scalars (NSUpArrowFunctionKey = 0xF700 etc).
        // Forwarding those as text makes ghostty send the PUA bytes
        // literally to the PTY — claude / codex see junk instead of cursor
        // moves. Strip them so ghostty falls back to keycode→escape-seq
        // translation based on the surface's terminal mode.
        let mods = ghosttyMods(from: event.modifierFlags)
        _ = surface.sendKey(
            action: GHOSTTY_ACTION_PRESS,
            mods: mods,
            keycode: UInt32(event.keyCode),
            text: Self.passthroughText(for: event),
            unshiftedCodepoint: Self.unshiftedCodepoint(for: event)
        )
    }

    /// The codepoint a key would produce with no modifiers, translated
    /// on demand from the keycode via the active keyboard layout. Unlike
    /// `event.characters`, this works for synthetic events injected by
    /// clipboard managers (Paste, Maccy, …), which carry no character
    /// data — without it, libghostty can't match unicode keybindings
    /// like the default super+v → paste_from_clipboard and the keystroke
    /// silently dies. Mirrors Ghostty's own `NSEvent.ghosttyKeyEvent`.
    private static func unshiftedCodepoint(for event: NSEvent) -> UInt32 {
        guard event.type == .keyDown || event.type == .keyUp,
              let chars = event.characters(byApplyingModifiers: []),
              let scalar = chars.unicodeScalars.first else { return 0 }
        return scalar.value
    }

    /// Returns the text Ghostty should encode for an AppKit key event.
    ///
    /// AppKit resolves Ctrl combinations to C0 characters (`Ctrl+C` becomes
    /// U+0003). Ghostty performs that mapping itself, so handing it both the
    /// resolved control character and the Ctrl modifier produces a CSI-u
    /// sequence instead of the legacy C0 byte expected by a shell. Translate
    /// control characters again without Ctrl, matching Ghostty's macOS host.
    ///
    /// Private-use-area scalars are arrow / function / nav keys; omit their
    /// text so Ghostty falls back to keycode-based escape-sequence encoding.
    static func passthroughText(for event: NSEvent) -> String? {
        guard let chars = event.characters, !chars.isEmpty else { return nil }
        let scalars = Array(chars.unicodeScalars.prefix(2))
        if scalars.count == 1, let scalar = scalars.first {
            if scalar.value < 0x20 {
                return event.characters(
                    byApplyingModifiers: event.modifierFlags.subtracting(.control)
                )
            }
            if scalar.value >= 0xF700, scalar.value <= 0xF8FF {
                return nil
            }
        }
        return chars
    }

    override func keyUp(with event: NSEvent) {
        guard let surface else { super.keyUp(with: event); return }
        let mods = ghosttyMods(from: event.modifierFlags)
        let none: String? = nil
        _ = surface.sendKey(
            action: GHOSTTY_ACTION_RELEASE,
            mods: mods,
            keycode: UInt32(event.keyCode),
            text: none,
            unshiftedCodepoint: Self.unshiftedCodepoint(for: event)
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
        dragMouseDownPoint = convert(event.locationInWindow, from: nil)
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

        // Plain-click on a hovered URL → fire OPEN_URL ourselves.
        // Ghostty's hardcoded `link` config requires ⌘ (or ⌃ via
        // ctrlOrSuper); we use the MOUSE_OVER_LINK signal to track the
        // hovered URL and short-circuit when the click is unmodified.
        // ⌘+click and ⌃+click still flow through ghostty's existing
        // OPEN_URL action so we never double-fire.
        if let urlString = currentLinkURL,
           let paneId = assignedPaneId,
           Self.shouldShortCircuitURL(modifiers: event.modifierFlags) {
            let url = URL(string: urlString)
                ?? URL(string: urlString.addingPercentEncoding(
                    withAllowedCharacters: .urlQueryAllowed) ?? "")
            if let url = url {
                GhosttyActionDispatcher.shared.openURLSink?(url, paneId)
            }
        }

        dragMouseDownPoint = nil
        dragSession = nil
    }

    /// Plain-click gate: true when the click has no ⌘ / ⌥ / ⌃ modifiers
    /// and a URL is currently hovered. ⌃ excluded because Ghostty's
    /// hardcoded link trigger is `ctrlOrSuper` — without this guard
    /// ⌃+click would fire OPEN_URL twice (once via Ghostty, once via
    /// our short-circuit). Lifted out of `mouseUp` so it's testable
    /// without building a real NSEvent.
    static func shouldShortCircuitURL(modifiers: NSEvent.ModifierFlags) -> Bool {
        !modifiers.contains(.command)
            && !modifiers.contains(.option)
            && !modifiers.contains(.control)
    }

    override func rightMouseDown(with event: NSEvent) {
        // Make ourselves first responder so the right-clicked pane is focused
        // before the menu appears. This ensures focusedPaneId is correct when
        // any split menu action fires.
        window?.makeFirstResponder(self)
        onMouseDown?()
        forwardMouseButton(event: event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT)
    }

    override func rightMouseUp(with event: NSEvent) {
        forwardMouseButton(event: event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT)
    }

    override func mouseDragged(with event: NSEvent) {
        // Drag-out detection: if we haven't started a drag, the user has
        // moved >4pt from mousedown, and ghostty has a non-empty selection,
        // begin an NSDragging session carrying the selection as text.
        if dragSession == nil,
           let downPoint = dragMouseDownPoint,
           let surface = self.surface,
           surface.readSelection().map({ !$0.isEmpty }) ?? false {

            let now = convert(event.locationInWindow, from: nil)
            let dx = now.x - downPoint.x
            let dy = now.y - downPoint.y
            if (dx * dx + dy * dy) > 16 {  // 4pt threshold, squared
                if let sel = surface.readSelection(), !sel.isEmpty {
                    let session = PaneTextDragSource(selectionText: sel)
                    dragSession = session
                    let item = session.makeDraggingItem(at: downPoint)
                    beginDraggingSession(with: [item], event: event, source: session)
                    return  // don't fall through to extend ghostty's selection
                }
            }
        }

        // Default: forward as a mouse-move so ghostty extends its selection.
        forwardMousePos(event: event)
    }

    override func mouseMoved(with event: NSEvent) {
        forwardMousePos(event: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }

        var dx = event.scrollingDeltaX
        var dy = event.scrollingDeltaY
        let precision = event.hasPreciseScrollingDeltas

        if precision {
            // Subjective 2x feel multiplier, matching upstream Ghostty.
            dx *= 2
            dy *= 2
        }

        surface.sendMouseScroll(x: dx, y: dy, mods: scrollMods(precision: precision, phase: event.momentumPhase))
    }

    /// Pack precision + momentum into ghostty's scroll mods bitmask.
    /// Bit 0 = precision; bits 1-3 = momentum phase.
    private func scrollMods(precision: Bool, phase: NSEvent.Phase) -> ghostty_input_scroll_mods_t {
        var raw: Int32 = 0
        if precision { raw |= 0b1 }
        let momentum: ghostty_input_mouse_momentum_e
        switch phase {
        case .began:      momentum = GHOSTTY_MOUSE_MOMENTUM_BEGAN
        case .stationary: momentum = GHOSTTY_MOUSE_MOMENTUM_STATIONARY
        case .changed:    momentum = GHOSTTY_MOUSE_MOMENTUM_CHANGED
        case .ended:      momentum = GHOSTTY_MOUSE_MOMENTUM_ENDED
        case .cancelled:  momentum = GHOSTTY_MOUSE_MOMENTUM_CANCELLED
        case .mayBegin:   momentum = GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
        default:          momentum = GHOSTTY_MOUSE_MOMENTUM_NONE
        }
        raw |= Int32(momentum.rawValue) << 1
        return raw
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
        // ghostty expects view-local POINTS (top-left origin — matches our
        // isFlipped == true). It already knows the content scale via
        // ghostty_surface_set_content_scale and converts internally to
        // cell coordinates. Multiplying by backingScaleFactor here was a
        // bug: on Retina the y-coord doubled, so selection landed roughly
        // 1.85× lower than the click.
        surface.sendMousePos(x: local.x, y: local.y, mods: mods)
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

    /// Raw libghostty handle for the surface this view hosts. nil before the
    /// view enters a window (surface is created lazily in viewDidMoveToWindow).
    var surfaceHandle: UnsafeMutableRawPointer? { surface?.handle }

    /// Forward a ghostty named binding action (e.g. "start_search",
    /// "search:NEEDLE", "navigate_search:next", "end_search") to the
    /// underlying surface. No-op if the surface hasn't materialized yet.
    @discardableResult
    func sendBindingAction(_ name: String) -> Bool {
        surface?.sendBindingAction(name) ?? false
    }

    /// Apply the cursor shape ghostty just requested. ghostty itself gates
    /// the pointing-hand to ⌘+hover on URLs, so we don't need extra logic
    /// — we just translate to the matching NSCursor and call `set()`.
    /// Unmapped shapes fall back to the default arrow cursor.
    func applyMouseShape(_ shape: ghostty_action_mouse_shape_e) {
        let cursor: NSCursor
        switch shape {
        case GHOSTTY_MOUSE_SHAPE_TEXT, GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT:
            cursor = .iBeam
        case GHOSTTY_MOUSE_SHAPE_POINTER:
            cursor = .pointingHand
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR, GHOSTTY_MOUSE_SHAPE_CELL:
            cursor = .crosshair
        case GHOSTTY_MOUSE_SHAPE_NS_RESIZE,
             GHOSTTY_MOUSE_SHAPE_N_RESIZE,
             GHOSTTY_MOUSE_SHAPE_S_RESIZE,
             GHOSTTY_MOUSE_SHAPE_ROW_RESIZE:
            cursor = .resizeUpDown
        case GHOSTTY_MOUSE_SHAPE_EW_RESIZE,
             GHOSTTY_MOUSE_SHAPE_E_RESIZE,
             GHOSTTY_MOUSE_SHAPE_W_RESIZE,
             GHOSTTY_MOUSE_SHAPE_COL_RESIZE:
            cursor = .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP:
            cursor = .operationNotAllowed
        default:
            cursor = .arrow
        }
        cursor.set()
    }

    func remoteForegroundPID() -> Int32? {
        foregroundPID
    }

    func remoteVisibleTextSnapshot() -> String {
        surface?.readVisibleText() ?? ""
    }

    func remoteScreenSnapshot(maxLines: Int) -> String {
        surface?.readScreenText(maxLines: maxLines) ?? ""
    }

    func remoteVTScreenSnapshot() -> String {
        surface?.readVTScreenText() ?? ""
    }

    func remoteGridSize() -> (cols: Int, rows: Int)? {
        surface?.gridSize()
    }

    func injectRemoteInput(_ input: RemoteInput) {
        switch input {
        case .text(let text):
            injectText(text)
        case .action(.enter):
            surface?.sendRemoteEnter()
        case .action(.stop):
            surface?.sendRemoteStop()
        case .action(.escape):
            surface?.sendRemoteEscape()
        case .action(.arrowUp):
            surface?.sendRemoteArrowUp()
        case .action(.arrowDown):
            surface?.sendRemoteArrowDown()
        case .action(.arrowLeft):
            surface?.sendRemoteArrowLeft()
        case .action(.arrowRight):
            surface?.sendRemoteArrowRight()
        }
    }

    // MARK: - Right-click menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let mouseCaptured = surface?.mouseReportingActive ?? false
        let modifierOverride = event.modifierFlags.contains(.control)
        if mouseCaptured && !modifierOverride { return nil }
        return buildPaneContextMenu()
    }

    private func buildPaneContextMenu() -> NSMenu {
        let menu = NSMenu()

        let copy = NSMenuItem(title: "Copy", action: #selector(copySelection(_:)),
                              keyEquivalent: "c")
        copy.keyEquivalentModifierMask = [.command]
        copy.target = self
        copy.isEnabled = (surface?.readSelection().map { !$0.isEmpty }) ?? false
        menu.addItem(copy)

        let paste = NSMenuItem(title: "Paste", action: #selector(paste(_:)),
                               keyEquivalent: "v")
        paste.keyEquivalentModifierMask = [.command]
        paste.target = self
        menu.addItem(paste)

        menu.addItem(.separator())

        let splitR = NSMenuItem(title: "Split Right",
                                action: #selector(splitRightAction(_:)),
                                keyEquivalent: "d")
        splitR.keyEquivalentModifierMask = [.command]
        splitR.target = self
        menu.addItem(splitR)

        let splitL = NSMenuItem(title: "Split Left",
                                action: #selector(splitLeftAction(_:)),
                                keyEquivalent: "d")
        splitL.keyEquivalentModifierMask = [.command, .option]
        splitL.target = self
        menu.addItem(splitL)

        let splitD = NSMenuItem(title: "Split Down",
                                action: #selector(splitDownAction(_:)),
                                keyEquivalent: "d")
        splitD.keyEquivalentModifierMask = [.command, .shift]
        splitD.target = self
        menu.addItem(splitD)

        let splitU = NSMenuItem(title: "Split Up",
                                action: #selector(splitUpAction(_:)),
                                keyEquivalent: "d")
        splitU.keyEquivalentModifierMask = [.command, .shift, .option]
        splitU.target = self
        menu.addItem(splitU)

        menu.addItem(.separator())

        let reset = NSMenuItem(title: "Reset Terminal",
                               action: #selector(resetTerminalAction(_:)),
                               keyEquivalent: "")
        reset.target = self
        menu.addItem(reset)

        return menu
    }

    @objc private func splitRightAction(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoSplitRight, object: nil)
    }

    @objc private func splitLeftAction(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoSplitLeft, object: nil)
    }

    @objc private func splitDownAction(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoSplitDown, object: nil)
    }

    @objc private func splitUpAction(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoSplitUp, object: nil)
    }

    @objc private func resetTerminalAction(_ sender: Any?) {
        surface?.sendText("\u{001B}c")
    }

    @objc private func copySelection(_ sender: Any?) {
        copySelectionToPasteboard()
    }

    /// Public hook so SwiftUI chrome menus (Plan 3) can trigger the same
    /// copy path the NSMenu Copy item uses without going through the
    /// responder chain.
    func copySelectionToPasteboard() {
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

    // MARK: - NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text: String
        switch string {
        case let s as NSAttributedString: text = s.string
        case let s as String: text = s
        default: return
        }
        // Inside keyDown, defer to the accumulator so the keyDown handler
        // can decide whether to forward. Outside keyDown (programmatic
        // dictation, etc.), commit directly.
        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(text)
        } else {
            surface?.sendText(text)
        }
        // A commit always ends a composition. Clear preedit too so the
        // terminal stops rendering the underlined pinyin once the kanji
        // has been inserted.
        markedText = NSMutableAttributedString()
        markedSelectedRange = NSRange(location: NSNotFound, length: 0)
        if keyTextAccumulator == nil {
            syncPreedit()
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let s as NSAttributedString:
            markedText = NSMutableAttributedString(attributedString: s)
        case let s as String:
            markedText = NSMutableAttributedString(string: s)
        default:
            markedText = NSMutableAttributedString()
        }
        markedSelectedRange = selectedRange
        // Outside of a keyDown (e.g. layout switch mid-composition) we have
        // no surrounding handler that will sync; do it now. Inside keyDown
        // the keyDown handler runs `syncPreedit` after `interpretKeyEvents`
        // returns, so skipping here avoids a double-flush.
        if keyTextAccumulator == nil {
            syncPreedit()
        }
    }

    func unmarkText() {
        markedText = NSMutableAttributedString()
        markedSelectedRange = NSRange(location: NSNotFound, length: 0)
        if keyTextAccumulator == nil {
            syncPreedit()
        }
    }

    func selectedRange() -> NSRange {
        NSRange(location: NSNotFound, length: 0)
    }

    func markedRange() -> NSRange {
        markedText.length > 0
            ? NSRange(location: 0, length: markedText.length)
            : NSRange(location: NSNotFound, length: 0)
    }

    func hasMarkedText() -> Bool {
        markedText.length > 0
    }

    func attributedSubstring(forProposedRange range: NSRange,
                             actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    /// Push the current `markedText` into libghostty as preedit, or clear
    /// it. `clearIfNeeded == false` is used right after a key cleared the
    /// composition: the marked text is empty but we want to skip the
    /// redundant clear since libghostty already has no preedit.
    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            surface.sendPreedit(markedText.string)
        } else if clearIfNeeded {
            surface.sendPreedit(nil)
        }
    }

    /// Anchor for the IME candidate window — uses libghostty's reported
    /// cursor cell rect so the popup tracks the real caret instead of the
    /// pane's bottom-left corner.
    func firstRect(forCharacterRange range: NSRange,
                   actualRange: NSRangePointer?) -> NSRect {
        guard let window,
              let surface = self.surface,
              let h = surface.handle else { return .zero }

        var x: Double = 0
        var y: Double = 0
        var w: Double = 0
        var hgt: Double = 0
        ghostty_surface_ime_point(h, &x, &y, &w, &hgt)

        // ghostty returns view-coordinate, top-left origin (matches isFlipped).
        // Anchor candidate window at the bottom edge of the cursor cell so the
        // popup floats *under* the in-progress text. AppKit auto-flips the
        // popup above when it would otherwise clip the screen edge.
        let inView = NSRect(
            x: CGFloat(x),
            y: CGFloat(y + hgt),
            width: CGFloat(w),
            height: 0
        )
        let inWindow = convert(inView, to: nil)
        return window.convertToScreen(inWindow)
    }

    func characterIndex(for point: NSPoint) -> Int { 0 }

    /// We deliberately don't translate AppKit selector commands (moveLeft:,
    /// insertNewline:, etc.) into terminal escape sequences here — that
    /// would mean reimplementing ghostty's keymap. Instead, when
    /// interpretKeyEvents finishes without IME activity, keyDown falls
    /// through to surface.sendKey which already drives ghostty's keymap
    /// from the raw NSEvent.
    override func doCommand(by selector: Selector) {}

    // MARK: - Drag-and-drop

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let types = sender.draggingPasteboard.types ?? []
        if Set(types).isDisjoint(with: [.fileURL, .URL, .string]) { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        // Drag-out from this same view that re-entered: drop is a no-op.
        if sender.draggingSource is PaneTextDragSource {
            return false
        }
        let pb = sender.draggingPasteboard
        let payload: String?
        // File URLs first. Finder drops carry both an NSURL list and a
        // generic `.URL` string for the same item, but the `.URL` form is
        // a `file:///Users/.../foo.txt` URI — escaping that gives the user
        // a URL at the prompt instead of the absolute path they expect.
        if let fileURLs = (pb.readObjects(forClasses: [NSURL.self]) as? [URL])?
            .filter(\.isFileURL), !fileURLs.isEmpty {
            payload = fileURLs.map { shellEscape($0.path) }.joined(separator: " ")
        } else if let url = pb.string(forType: .URL) {
            // Non-file URL drag (browser address bar, link from a webpage).
            payload = shellEscape(url)
        } else if let str = pb.string(forType: .string) {
            // Plain text drop: paste verbatim, don't escape — the user may
            // be dragging a command they intend to execute.
            payload = str
        } else {
            payload = nil
        }
        guard let text = payload else { return false }
        // Re-target via hit-test to the view actually under the drop cursor.
        // AppKit's drag dispatch can land on a sibling NSHostingView in
        // SwiftUI-hosted layouts when multiple panes are split side-by-side,
        // routing the drop to the wrong terminal. Resolving the target
        // ourselves from the cursor point makes routing match the visual
        // drop target.
        let target = Self.terminalView(under: sender.draggingLocation, in: window) ?? self
        target.surface?.sendText(text)
        return true
    }

    private static let shellEscapeChars: Set<Character> =
        Set(#"\ ()[]{}<>"'`!#$&;|*?"# + "\t")

    private func shellEscape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            if Self.shellEscapeChars.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    /// Walks the view at `point` (window coordinates) up the superview
    /// chain until it finds a `GhosttyTerminalView`. Returns nil if there
    /// is none on the path (e.g., the drop landed in a non-terminal area).
    private static func terminalView(
        under windowPoint: NSPoint,
        in window: NSWindow?
    ) -> GhosttyTerminalView? {
        guard let root = window?.contentView,
              let hit = root.hitTest(windowPoint) else {
            return nil
        }
        var v: NSView? = hit
        while let cur = v {
            if let term = cur as? GhosttyTerminalView { return term }
            v = cur.superview
        }
        return nil
    }
}
