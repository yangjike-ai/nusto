import Foundation
import XCTest
@testable import Nusto

final class SettingsRootTests: XCTestCase {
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
        XCTAssertFalse(session.canSave)

        session.text = "theme = dark"
        session.save()

        XCTAssertEqual(try Data(contentsOf: fileURL), invalidData)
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
