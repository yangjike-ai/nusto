import XCTest
@testable import nusto

final class SettingsRootTests: XCTestCase {
    func testSettingsPaneIncludesRemote() {
        XCTAssertTrue(SettingsPane.allCases.contains(.remote))
        XCTAssertEqual(SettingsPane.remote.title, "Remote")
        XCTAssertEqual(SettingsPane.remote.icon, "antenna.radiowaves.left.and.right")
    }

    func testSettingsCatalogIndexesRemotePairing() throws {
        let row = try XCTUnwrap(SettingsCatalog.rows.first { $0.id == "remote.pairing" })

        XCTAssertEqual(row.label, "Remote pairing")
        XCTAssertEqual(row.pane, .remote)
        XCTAssertTrue(row.keywords.contains("qr"))
        XCTAssertTrue(row.keywords.contains("invite"))
    }
}
