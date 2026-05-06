import XCTest
@testable import Nusto

final class UpdateSemanticVersionTests: XCTestCase {
    func testComparesDottedVersionsNumerically() {
        XCTAssertTrue(UpdateSemanticVersion("0.2.0") > UpdateSemanticVersion("0.1.9"))
        XCTAssertTrue(UpdateSemanticVersion("1.0.0") > UpdateSemanticVersion("0.9.9"))
        XCTAssertFalse(UpdateSemanticVersion("0.1.0") > UpdateSemanticVersion("0.1.0"))
        XCTAssertFalse(UpdateSemanticVersion("0.1.0") > UpdateSemanticVersion("0.2.0"))
    }

    func testMissingComponentsDefaultToZero() {
        XCTAssertEqual(UpdateSemanticVersion("0.2"), UpdateSemanticVersion("0.2.0"))
    }

    func testInvalidVersionsSortBelowValidVersions() {
        XCTAssertTrue(UpdateSemanticVersion("0.2.0") > UpdateSemanticVersion("dev"))
        XCTAssertFalse(UpdateSemanticVersion("dev") > UpdateSemanticVersion("0.2.0"))
    }

    func testValidatesNumericDotVersions() {
        XCTAssertTrue(UpdateSemanticVersion.isValidNumericDotVersion("0.2.0"))
        XCTAssertTrue(UpdateSemanticVersion.isValidNumericDotVersion("1.2"))

        XCTAssertFalse(UpdateSemanticVersion.isValidNumericDotVersion("dev"))
        XCTAssertFalse(UpdateSemanticVersion.isValidNumericDotVersion("1.2/../../escape"))
        XCTAssertFalse(UpdateSemanticVersion.isValidNumericDotVersion("1..2"))
        XCTAssertFalse(UpdateSemanticVersion.isValidNumericDotVersion(".1.2"))
        XCTAssertFalse(UpdateSemanticVersion.isValidNumericDotVersion("1.2."))
    }
}
