import Foundation
import XCTest
import AppKit
import SwiftUI
@testable import Nusto

@MainActor
final class SettingsRootTests: XCTestCase {
    private func keyEvent(_ chars: String, mods: NSEvent.ModifierFlags = .command) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: mods,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: chars,
            charactersIgnoringModifiers: chars,
            isARepeat: false,
            keyCode: 0
        )!
    }

    private func makeFocusedSettingsTextView() -> (NustoSettingsTextView, NSWindow) {
        let textView = NustoSettingsTextView(frame: NSRect(x: 0, y: 0, width: 220, height: 120))
        textView.allowsUndo = true
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView?.addSubview(textView)
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(window.makeFirstResponder(textView))
        return (textView, window)
    }

    private func withRestoredPasteboard(_ body: () -> Void) {
        let pasteboard = NSPasteboard.general
        let savedItems = (pasteboard.pasteboardItems ?? []).map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        }
        defer {
            pasteboard.clearContents()
            if !savedItems.isEmpty {
                pasteboard.writeObjects(savedItems)
            }
        }
        body()
    }

    func testSettingsTextViewEditCommandMappings() {
        XCTAssertEqual(NustoSettingsTextView.editCommand(for: keyEvent("v")), .paste)
        XCTAssertEqual(NustoSettingsTextView.editCommand(for: keyEvent("V")), .paste)
        XCTAssertEqual(NustoSettingsTextView.editCommand(for: keyEvent("x")), .cut)
        XCTAssertEqual(NustoSettingsTextView.editCommand(for: keyEvent("c")), .copy)
        XCTAssertEqual(NustoSettingsTextView.editCommand(for: keyEvent("a")), .selectAll)
        XCTAssertEqual(NustoSettingsTextView.editCommand(for: keyEvent("z")), .undo)
        XCTAssertEqual(NustoSettingsTextView.editCommand(for: keyEvent("Z", mods: [.command, .shift])), .redo)
    }

    func testSettingsTextViewEditCommandDoesNotCaptureExtraModifiers() {
        XCTAssertNil(NustoSettingsTextView.editCommand(for: keyEvent("v", mods: [])))
        XCTAssertNil(NustoSettingsTextView.editCommand(for: keyEvent("v", mods: [.command, .control])))
        XCTAssertNil(NustoSettingsTextView.editCommand(for: keyEvent("x", mods: [.command, .option])))
        XCTAssertNil(NustoSettingsTextView.editCommand(for: keyEvent("a", mods: [.command, .shift])))
        XCTAssertNil(NustoSettingsTextView.editCommand(for: keyEvent("z", mods: [.command, .option])))
    }

    func testSettingsTextViewEditCommandIgnoresCapsLock() {
        XCTAssertEqual(NustoSettingsTextView.editCommand(for: keyEvent("v", mods: [.command, .capsLock])), .paste)
        XCTAssertEqual(NustoSettingsTextView.editCommand(for: keyEvent("a", mods: [.command, .capsLock])), .selectAll)
        XCTAssertEqual(NustoSettingsTextView.editCommand(for: keyEvent("z", mods: [.command, .capsLock])), .undo)
    }

    func testSettingsTextViewWindowKeyEquivalentPastes() {
        let (textView, window) = makeFocusedSettingsTextView()
        defer { window.orderOut(nil) }
        textView.string = "old"
        textView.setSelectedRange(NSRange(location: 0, length: textView.string.utf16.count))

        withRestoredPasteboard {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("pasted", forType: .string)

            XCTAssertTrue(window.performKeyEquivalent(with: keyEvent("v")))
            XCTAssertEqual(textView.string, "pasted")
        }
    }

    func testSettingsTextViewWindowKeyEquivalentSelectsAll() {
        let (textView, window) = makeFocusedSettingsTextView()
        defer { window.orderOut(nil) }
        textView.string = "select me"
        textView.setSelectedRange(NSRange(location: 2, length: 0))

        XCTAssertTrue(window.performKeyEquivalent(with: keyEvent("a")))
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: textView.string.utf16.count))
    }

    func testSettingsTextEditorExternalReplacementUndoKeepsBindingInSync() {
        let (textView, window) = makeFocusedSettingsTextView()
        defer { window.orderOut(nil) }
        var boundText = "abc"
        let binding = Binding<String>(get: { boundText }, set: { boundText = $0 })
        let coordinator = SettingsTextEditor.Coordinator(text: binding)
        textView.delegate = coordinator
        textView.string = boundText
        textView.undoManager?.removeAllActions()

        boundText = ""
        SettingsTextEditor.update(textView: textView, text: boundText)
        XCTAssertEqual(textView.string, "")

        XCTAssertTrue(window.performKeyEquivalent(with: keyEvent("z")))
        XCTAssertEqual(textView.string, "abc")
        XCTAssertEqual(boundText, "abc")

        XCTAssertTrue(window.performKeyEquivalent(with: keyEvent("Z", mods: [.command, .shift])))
        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(boundText, "")
    }

    func testSettingsTextViewPerformKeyEquivalentPastesWhenFirstResponder() {
        let textView = NustoSettingsTextView(frame: NSRect(x: 0, y: 0, width: 220, height: 120))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView?.addSubview(textView)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        textView.string = "old"
        textView.setSelectedRange(NSRange(location: 0, length: textView.string.utf16.count))
        XCTAssertTrue(window.makeFirstResponder(textView))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("pasted", forType: .string)

        XCTAssertTrue(textView.performKeyEquivalent(with: keyEvent("v")))
        XCTAssertEqual(textView.string, "pasted")
    }

    func testSettingsTextEditorCoordinatorUpdatesBindingFromTextView() {
        var text = "old"
        let binding = Binding<String>(get: { text }, set: { text = $0 })
        let coordinator = SettingsTextEditor.Coordinator(text: binding)
        let textView = NustoSettingsTextView()
        textView.string = "new"

        coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: textView))

        XCTAssertEqual(text, "new")
    }

    func testSettingsTextEditorSelectionIsClampedWhenExternalTextShrinks() {
        let textView = NustoSettingsTextView()
        textView.string = "long value"
        textView.setSelectedRange(NSRange(location: 7, length: 3))

        SettingsTextEditor.update(textView: textView, text: "short")

        XCTAssertEqual(textView.string, "short")
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 5, length: 0))
    }

    func testSettingsTextEditorUpdatesNSTextViewEditability() {
        let textView = NustoSettingsTextView()

        SettingsTextEditor.setEditingEnabled(textView, isEnabled: false)
        XCTAssertFalse(textView.isEditable)
        XCTAssertTrue(textView.isSelectable)

        SettingsTextEditor.setEditingEnabled(textView, isEnabled: true)
        XCTAssertTrue(textView.isEditable)
    }

    func testSettingsPaneIncludesRemote() {
        XCTAssertTrue(SettingsPane.allCases.contains(.remote))
        XCTAssertEqual(SettingsPane.remote.id, "remote")
        XCTAssertFalse(SettingsPane.remote.title.isEmpty)
        XCTAssertEqual(SettingsPane.remote.icon, "antenna.radiowaves.left.and.right")
    }

    func testSettingsCatalogIndexesRemotePairing() throws {
        let row = try XCTUnwrap(SettingsCatalog.rows.first { $0.id == "remote.pairing" })

        XCTAssertFalse(row.label.isEmpty)
        XCTAssertEqual(row.pane, .remote)
        XCTAssertTrue(row.keywords.contains("qr"))
        XCTAssertTrue(row.keywords.contains("register"))
    }

    func testAtlasSettingsPaneIsHiddenWithoutRemovingItsRegistryCase() {
        XCTAssertFalse(FeatureFlags.atlasSettingsPane)
        XCTAssertFalse(SettingsPane.allCases.contains(.atlas))
        XCTAssertEqual(SettingsPane.atlas.id, "atlas")
        XCTAssertFalse(SettingsPane.atlas.title.isEmpty)
        XCTAssertEqual(SettingsPane.atlas.icon, "circle.hexagongrid")
    }

    func testSettingsCatalogExcludesHiddenAtlasRows() {
        XCTAssertFalse(SettingsCatalog.rows.contains { $0.pane == .atlas })
    }

    func testHiddenBrowserSettingsKeepsGrokCopyCommandReady() {
        XCTAssertFalse(FeatureFlags.browserPane)
        XCTAssertFalse(SettingsPane.allCases.contains(.browser))
        XCTAssertTrue(BrowserSettingsPane.grokCommand.hasPrefix(
            "grok mcp add --scope user --transport stdio nusto -- \""
        ))
        XCTAssertTrue(BrowserSettingsPane.grokCommand.hasSuffix("\""))
        XCTAssertTrue(BrowserSettingsPane.grokCommand.contains("nusto-mcp"))
    }

    func testGrokBrowserCommandEscapesDoubleQuotedShellExpansion() {
        let command = BrowserSettingsPane.grokCommand(
            binaryPath: "/Applications/Nusto $preview `build`/nu\"sto-mcp"
        )

        XCTAssertEqual(
            command,
            #"grok mcp add --scope user --transport stdio nusto -- "/Applications/Nusto \$preview \`build\`/nu\"sto-mcp""#
        )
    }

    func testGrokPermissionPromptSubmitsIndependentChoices() {
        var submitted: (Bool, Bool)?

        GrokPermissionPrompt.submit(
            selection: GrokPermissionSelection(
                trackStatus: true,
                readAccountUsage: false
            )
        ) { trackStatus, readAccountUsage in
            submitted = (trackStatus, readAccountUsage)
        }

        XCTAssertEqual(submitted?.0, true)
        XCTAssertEqual(submitted?.1, false)
    }

    func testGhosttyConfigResolverUsesNonEmptyXDGLegacyWhenPreferredAppSupportFileIsEmpty() throws {
        let root = try makeTemporaryDirectory()
        let applicationSupport = root.appendingPathComponent("Application Support")
        let home = root.appendingPathComponent("home")
        let preferredAppSupport = applicationSupport
            .appendingPathComponent("com.mitchellh.ghostty/config.ghostty")
        let xdgLegacy = home.appendingPathComponent(".config/ghostty/config")

        try write("", to: preferredAppSupport)
        try write("theme = dark", to: xdgLegacy)

        XCTAssertEqual(
            GhosttyConfigStore.resolveFileURL(
                applicationSupportDirectory: applicationSupport,
                homeDirectory: home,
                xdgConfigHome: nil
            ),
            xdgLegacy
        )
    }

    func testGhosttyConfigResolverUsesPreferredAppSupportPathWhenNoCandidatesExist() throws {
        let root = try makeTemporaryDirectory()
        let applicationSupport = root.appendingPathComponent("Application Support")
        let home = root.appendingPathComponent("home")

        XCTAssertEqual(
            GhosttyConfigStore.resolveFileURL(
                applicationSupportDirectory: applicationSupport,
                homeDirectory: home,
                xdgConfigHome: nil
            ),
            applicationSupport.appendingPathComponent("com.mitchellh.ghostty/config.ghostty")
        )
    }

    func testGhosttyConfigResolverUsesFirstExistingLegacyFileWhenAllCandidatesAreEmpty() throws {
        let root = try makeTemporaryDirectory()
        let applicationSupport = root.appendingPathComponent("Application Support")
        let home = root.appendingPathComponent("home")
        let appSupportLegacy = applicationSupport
            .appendingPathComponent("com.mitchellh.ghostty/config")
        let xdgPreferred = home.appendingPathComponent(".config/ghostty/config.ghostty")
        let xdgLegacy = home.appendingPathComponent(".config/ghostty/config")

        try write("", to: appSupportLegacy)
        try write("", to: xdgPreferred)
        try write("", to: xdgLegacy)

        XCTAssertEqual(
            GhosttyConfigStore.resolveFileURL(
                applicationSupportDirectory: applicationSupport,
                homeDirectory: home,
                xdgConfigHome: nil
            ),
            appSupportLegacy
        )
    }

    func testGhosttyConfigResolverPrefersNonEmptyAppSupportLegacyOverXDGPreferred() throws {
        let root = try makeTemporaryDirectory()
        let applicationSupport = root.appendingPathComponent("Application Support")
        let home = root.appendingPathComponent("home")
        let appSupportLegacy = applicationSupport
            .appendingPathComponent("com.mitchellh.ghostty/config")
        let xdgPreferred = home.appendingPathComponent(".config/ghostty/config.ghostty")

        try write("font-size = 13", to: appSupportLegacy)
        try write("theme = light", to: xdgPreferred)

        XCTAssertEqual(
            GhosttyConfigStore.resolveFileURL(
                applicationSupportDirectory: applicationSupport,
                homeDirectory: home,
                xdgConfigHome: nil
            ),
            appSupportLegacy
        )
    }

    func testGhosttyConfigResolverHonorsCustomXDGHomeAndSkipsDirectoryCandidates() throws {
        let root = try makeTemporaryDirectory()
        let applicationSupport = root.appendingPathComponent("Application Support")
        let home = root.appendingPathComponent("home")
        let customXDG = root.appendingPathComponent("custom-xdg")
        let appSupportPreferred = applicationSupport
            .appendingPathComponent("com.mitchellh.ghostty/config.ghostty")
        let xdgPreferred = customXDG.appendingPathComponent("ghostty/config.ghostty")

        try FileManager.default.createDirectory(at: appSupportPreferred, withIntermediateDirectories: true)
        try write("theme = dark", to: xdgPreferred)

        XCTAssertEqual(
            GhosttyConfigStore.resolveFileURL(
                applicationSupportDirectory: applicationSupport,
                homeDirectory: home,
                xdgConfigHome: customXDG.path
            ),
            xdgPreferred
        )
    }

    func testGhosttyConfigStoreLoadsDefaultsThenSavesAndLoadsUTF8Text() throws {
        let root = try makeTemporaryDirectory()
        let fileURL = root.appendingPathComponent("ghostty/config.ghostty")
        let store = GhosttyConfigStore(fileURL: fileURL)
        let text = "font-family = \"等宽\"\n"

        XCTAssertEqual(try store.load(), GhosttyConfigStore.defaultsTemplate)

        try store.save(text)

        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), text)
        XCTAssertEqual(try store.load(), text)
    }

    func testGhosttyConfigStoreThrowsForInvalidUTF8() throws {
        let root = try makeTemporaryDirectory()
        let fileURL = root.appendingPathComponent("ghostty/config.ghostty")
        let store = GhosttyConfigStore(fileURL: fileURL)

        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0xFF]).write(to: fileURL)

        XCTAssertThrowsError(try store.load())
    }

    func testGhosttyConfigEditingSessionSavesToItsOriginalResolvedPathWhenResolverChanges() throws {
        let root = try makeTemporaryDirectory()
        let applicationSupport = root.appendingPathComponent("Application Support")
        let home = root.appendingPathComponent("home")
        let xdgLegacy = home.appendingPathComponent(".config/ghostty/config")
        let appSupportPreferred = applicationSupport
            .appendingPathComponent("com.mitchellh.ghostty/config.ghostty")

        try write("theme = dark", to: xdgLegacy)
        let initialStore = GhosttyConfigStore(fileURL: GhosttyConfigStore.resolveFileURL(
            applicationSupportDirectory: applicationSupport,
            homeDirectory: home,
            xdgConfigHome: nil
        ))
        let session = GhosttyConfigEditingSession(configStore: initialStore)

        try write("theme = light", to: appSupportPreferred)
        XCTAssertEqual(
            GhosttyConfigStore.resolveFileURL(
                applicationSupportDirectory: applicationSupport,
                homeDirectory: home,
                xdgConfigHome: nil
            ),
            appSupportPreferred
        )

        session.text = "font-size = 15"
        session.save()

        XCTAssertEqual(try String(contentsOf: xdgLegacy, encoding: .utf8), "font-size = 15")
        XCTAssertEqual(try String(contentsOf: appSupportPreferred, encoding: .utf8), "theme = light")
    }

    func testGhosttyConfigEditingSessionPreservesLoadErrorAndPreventsSave() throws {
        let root = try makeTemporaryDirectory()
        let fileURL = root.appendingPathComponent("ghostty/config.ghostty")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let invalidData = Data([0xFF])
        try invalidData.write(to: fileURL)

        let session = GhosttyConfigEditingSession(configStore: GhosttyConfigStore(fileURL: fileURL))

        XCTAssertEqual(session.text, "")
        XCTAssertNotEqual(session.text, GhosttyConfigStore.defaultsTemplate)
        XCTAssertNotNil(session.saveError)
        XCTAssertFalse(session.canEdit)
        XCTAssertFalse(session.canSave)
        XCTAssertTrue(session.canReload)

        session.clear()
        session.resetDefaults()
        XCTAssertEqual(session.text, "")

        session.text = "theme = dark"
        session.save()

        XCTAssertEqual(try Data(contentsOf: fileURL), invalidData)
    }

    func testTerminalConfigDraftTracksTextAgainstPersistedBaseline() {
        var draft = TerminalConfigDraft(text: "theme = dark")

        XCTAssertFalse(draft.isDirty)
        XCTAssertTrue(draft.canReload)

        draft.text = "theme = light"
        XCTAssertTrue(draft.isDirty)
        XCTAssertFalse(draft.canReload)

        draft.clear()
        XCTAssertEqual(draft.text, "")
        XCTAssertTrue(draft.isDirty)

        draft.reset()
        XCTAssertEqual(draft.text, GhosttyConfigStore.defaultsTemplate)
        XCTAssertTrue(draft.isDirty)

        draft.markSaved()
        XCTAssertFalse(draft.isDirty)

        draft.replaceFromDisk("font-size = 15")
        XCTAssertEqual(draft.text, "font-size = 15")
        XCTAssertFalse(draft.isDirty)
    }

    func testGhosttyConfigEditingSessionDoesNotReloadOverDirtyDraft() {
        var loadCount = 0
        let session = GhosttyConfigEditingSession(
            configStore: GhosttyConfigStore(fileURL: URL(fileURLWithPath: "/tmp/ghostty")),
            load: {
                loadCount += 1
                return "theme = dark"
            }
        )
        session.text = "theme = light"

        XCTAssertFalse(session.canReload)
        session.reload()

        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(session.text, "theme = light")
    }

    func testGhosttyConfigEditingSessionReloadsCleanDraftFromDisk() {
        var diskText = "theme = dark"
        let session = GhosttyConfigEditingSession(
            configStore: GhosttyConfigStore(fileURL: URL(fileURLWithPath: "/tmp/ghostty")),
            load: { diskText }
        )
        diskText = "theme = light"

        session.reload()

        XCTAssertEqual(session.text, "theme = light")
        XCTAssertFalse(session.isDirty)
    }

    func testGhosttyConfigEditingSessionReloadRecoversFromInitialLoadError() {
        var shouldFail = true
        let session = GhosttyConfigEditingSession(
            configStore: GhosttyConfigStore(fileURL: URL(fileURLWithPath: "/tmp/ghostty")),
            load: {
                if shouldFail {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return "theme = dark"
            }
        )

        XCTAssertFalse(session.canEdit)
        XCTAssertFalse(session.canSave)
        XCTAssertTrue(session.canReload)
        XCTAssertNotNil(session.saveError)

        shouldFail = false
        session.reload()

        XCTAssertTrue(session.canEdit)
        XCTAssertTrue(session.canSave)
        XCTAssertEqual(session.text, "theme = dark")
        XCTAssertFalse(session.isDirty)
        XCTAssertNil(session.saveError)
    }

    func testGhosttyConfigEditingSessionProtectsDraftAfterReloadFailureUntilRetrySucceeds() {
        var shouldFail = false
        var saveCount = 0
        let session = GhosttyConfigEditingSession(
            configStore: GhosttyConfigStore(fileURL: URL(fileURLWithPath: "/tmp/ghostty")),
            load: {
                if shouldFail {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return "theme = dark"
            },
            save: { _ in saveCount += 1 }
        )

        shouldFail = true
        session.reload()

        XCTAssertEqual(session.text, "theme = dark")
        XCTAssertNotNil(session.saveError)
        XCTAssertFalse(session.canEdit)
        XCTAssertFalse(session.canSave)
        XCTAssertTrue(session.canReload)

        session.clear()
        session.resetDefaults()
        session.save()
        XCTAssertEqual(session.text, "theme = dark")
        XCTAssertEqual(saveCount, 0)

        shouldFail = false
        session.reload()

        XCTAssertTrue(session.canEdit)
        XCTAssertTrue(session.canSave)
        XCTAssertEqual(session.text, "theme = dark")
        XCTAssertNil(session.saveError)
    }

    func testGhosttyConfigEditingSessionClearOnlyChangesDraftUntilSave() throws {
        let root = try makeTemporaryDirectory()
        let fileURL = root.appendingPathComponent("ghostty/config.ghostty")
        try write("theme = dark", to: fileURL)
        let session = GhosttyConfigEditingSession(configStore: GhosttyConfigStore(fileURL: fileURL))

        session.clear()

        XCTAssertTrue(session.isDirty)
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "theme = dark")

        session.save()

        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "")
    }

    func testGhosttyConfigEditingSessionResetOnlyChangesDraftUntilSave() throws {
        let root = try makeTemporaryDirectory()
        let fileURL = root.appendingPathComponent("ghostty/config.ghostty")
        try write("theme = dark", to: fileURL)
        let session = GhosttyConfigEditingSession(configStore: GhosttyConfigStore(fileURL: fileURL))

        session.resetDefaults()

        XCTAssertTrue(session.isDirty)
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "theme = dark")

        session.save()

        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), GhosttyConfigStore.defaultsTemplate)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsRootTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }

    private func write(_ text: String, to fileURL: URL) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: fileURL, atomically: true, encoding: .utf8)
    }
}
