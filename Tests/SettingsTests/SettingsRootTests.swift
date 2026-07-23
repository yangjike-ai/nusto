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
}
