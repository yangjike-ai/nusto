// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import SwiftUI
import AppKit
@testable import Nusto

@MainActor
final class TabRenameFieldPasteTests: XCTestCase {

    // MARK: - Key-equivalent mapping (pure, no window needed)

    private func keyEvent(_ chars: String, mods: NSEvent.ModifierFlags = .command) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: mods,
            timestamp: 0, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: 0
        )!
    }

    func testEditCommand_cmdV_isPaste() {
        XCTAssertEqual(NustoRenameTextField.editCommand(for: keyEvent("v")), .paste)
    }

    func testEditCommand_cmdX_isCut() {
        XCTAssertEqual(NustoRenameTextField.editCommand(for: keyEvent("x")), .cut)
    }

    func testEditCommand_cmdC_isCopy() {
        XCTAssertEqual(NustoRenameTextField.editCommand(for: keyEvent("c")), .copy)
    }

    func testEditCommand_cmdA_isSelectAll() {
        XCTAssertEqual(NustoRenameTextField.editCommand(for: keyEvent("a")), .selectAll)
    }

    func testEditCommand_plainV_isNil() {
        XCTAssertNil(NustoRenameTextField.editCommand(for: keyEvent("v", mods: [])))
    }

    func testEditCommand_cmdShiftV_isNil() {
        XCTAssertNil(NustoRenameTextField.editCommand(for: keyEvent("v", mods: [.command, .shift])))
    }

    /// ⌘Z is deliberately left to the responder chain — the field editor
    /// owns its undo manager (I2.3).
    func testEditCommand_cmdZ_isNil() {
        XCTAssertNil(NustoRenameTextField.editCommand(for: keyEvent("z")))
    }

    // MARK: - Window-integrated paste / cut through performKeyEquivalent

    private func makeFocusedField() -> (NustoRenameTextField, NSWindow) {
        let field = NustoRenameTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 22))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 120),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.contentView?.addSubview(field)
        window.makeKeyAndOrderFront(nil)
        return (field, window)
    }

    func testPerformKeyEquivalent_cmdV_pastesClipboardIntoField() {
        let (field, window) = makeFocusedField()
        defer { window.orderOut(nil) }
        field.stringValue = "old"
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertNotNil(field.currentEditor(), "field editor should be attached after makeFirstResponder")

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("pasted", forType: .string)

        XCTAssertTrue(field.performKeyEquivalent(with: keyEvent("v")))
        // makeFirstResponder selects the whole contents, so paste replaces "old".
        XCTAssertEqual(field.stringValue, "pasted")
    }

    func testPerformKeyEquivalent_cmdX_cutsSelectionToClipboard() {
        let (field, window) = makeFocusedField()
        defer { window.orderOut(nil) }
        field.stringValue = "old"
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertNotNil(field.currentEditor())

        NSPasteboard.general.clearContents()

        XCTAssertTrue(field.performKeyEquivalent(with: keyEvent("x")))
        XCTAssertEqual(field.stringValue, "")
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "old")
    }

    /// When the field is NOT first responder it must not swallow ⌘V —
    /// other panes / text fields keep their own paste (same guard as
    /// GhosttyTerminalView).
    func testPerformKeyEquivalent_notFirstResponder_passesThrough() {
        let (field, window) = makeFocusedField()
        defer { window.orderOut(nil) }
        field.stringValue = "old"
        window.makeFirstResponder(nil)

        XCTAssertFalse(field.performKeyEquivalent(with: keyEvent("v")))
        XCTAssertEqual(field.stringValue, "old")
    }

    // MARK: - Coordinator bridging

    private func makeField() -> NustoRenameTextField {
        NustoRenameTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 22))
    }

    func testCoordinator_textDidChange_updatesBinding() {
        var text = "old"
        let binding = Binding<String>(get: { text }, set: { text = $0 })
        let coordinator = NustoRenameFieldRepresentable.Coordinator(text: binding, onCommit: {}, onCancel: {})
        let field = makeField()
        field.stringValue = "new"

        coordinator.controlTextDidBeginEditing(Notification(name: NSControl.textDidBeginEditingNotification, object: field))
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))

        XCTAssertEqual(text, "new")
    }

    func testCoordinator_endEditing_commitsOnce() {
        var text = "old"
        var commitCount = 0
        let binding = Binding<String>(get: { text }, set: { text = $0 })
        let coordinator = NustoRenameFieldRepresentable.Coordinator(
            text: binding, onCommit: { commitCount += 1 }, onCancel: {})
        let field = makeField()
        field.stringValue = "new"

        coordinator.controlTextDidBeginEditing(Notification(name: NSControl.textDidBeginEditingNotification, object: field))
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        coordinator.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))

        XCTAssertEqual(commitCount, 1)
        XCTAssertEqual(text, "new")
    }

    /// SwiftUI removes the field right after commit/cancel swaps the view
    /// out; AppKit then fires a second end-editing during teardown. It must
    /// not commit twice.
    func testCoordinator_teardownEndEditing_doesNotRecommit() {
        var commitCount = 0
        let coordinator = NustoRenameFieldRepresentable.Coordinator(
            text: .constant("x"), onCommit: { commitCount += 1 }, onCancel: {})
        let field = makeField()

        coordinator.controlTextDidBeginEditing(Notification(name: NSControl.textDidBeginEditingNotification, object: field))
        coordinator.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        coordinator.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))

        XCTAssertEqual(commitCount, 1)
    }

    /// Esc routes through cancelOperation; the end-editing notification
    /// that follows (from the view teardown) must not commit the draft.
    func testCoordinator_escape_cancelsAndSuppressesCommit() {
        var committed = false
        var cancelled = false
        let coordinator = NustoRenameFieldRepresentable.Coordinator(
            text: .constant("x"), onCommit: { committed = true }, onCancel: { cancelled = true })
        let field = makeField()

        coordinator.controlTextDidBeginEditing(Notification(name: NSControl.textDidBeginEditingNotification, object: field))
        let handled = coordinator.control(
            field, textView: NSTextView(),
            doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        coordinator.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))

        XCTAssertTrue(handled)
        XCTAssertTrue(cancelled)
        XCTAssertFalse(committed)
    }
}
