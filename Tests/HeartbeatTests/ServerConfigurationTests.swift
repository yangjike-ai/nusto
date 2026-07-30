import XCTest
@testable import Nusto

final class ServerConfigurationTests: XCTestCase {
    // MARK: - Debug config

    func testDebug_useDebugServerFalse_returnsProductionURL() {
        let url = ServerConfiguration.remoteServerBaseURL(
            infoDictionary: [
                "NustoServerBaseURL": "https://nusto-remote.alibaba-inc.com",
                "NustoDebugServerBaseURL": "http://localhost:3000",
                "NustoBuildConfiguration": "Debug"
            ],
            useDebugServer: false
        )
        XCTAssertEqual(url, "https://nusto-remote.alibaba-inc.com")
    }

    func testDebug_useDebugServerTrue_returnsDebugURL() {
        let url = ServerConfiguration.remoteServerBaseURL(
            infoDictionary: [
                "NustoServerBaseURL": "https://nusto-remote.alibaba-inc.com",
                "NustoDebugServerBaseURL": "http://localhost:3000",
                "NustoBuildConfiguration": "Debug"
            ],
            useDebugServer: true
        )
        XCTAssertEqual(url, "http://localhost:3000")
    }

    func testDebug_useDebugServerTrue_emptyDebugURL_fallsBackToLocalhost() {
        let url = ServerConfiguration.remoteServerBaseURL(
            infoDictionary: [
                "NustoServerBaseURL": "https://nusto-remote.alibaba-inc.com",
                "NustoDebugServerBaseURL": "",
                "NustoBuildConfiguration": "Debug"
            ],
            useDebugServer: true
        )
        XCTAssertEqual(url, "http://localhost:3000")
    }

    func testDebug_useDebugServerFalse_emptyProductionURL_fallsBackToLocalhost() {
        let url = ServerConfiguration.remoteServerBaseURL(
            infoDictionary: [
                "NustoServerBaseURL": "",
                "NustoDebugServerBaseURL": "http://localhost:3000",
                "NustoBuildConfiguration": "Debug"
            ],
            useDebugServer: false
        )
        XCTAssertEqual(url, "http://localhost:3000")
    }

    func testDebug_missingConfigurationKey_treatedAsDebug() {
        // If NustoBuildConfiguration is absent, defaults to "Debug" behaviour.
        let url = ServerConfiguration.remoteServerBaseURL(
            infoDictionary: [
                "NustoServerBaseURL": "https://nusto-remote.alibaba-inc.com",
                "NustoDebugServerBaseURL": "http://localhost:3000"
            ],
            useDebugServer: true
        )
        XCTAssertEqual(url, "http://localhost:3000")
    }

    // MARK: - Release config

    func testRelease_validHTTPS_returnsURL() {
        let url = ServerConfiguration.remoteServerBaseURL(
            infoDictionary: [
                "NustoServerBaseURL": "https://nusto-remote.alibaba-inc.com",
                "NustoDebugServerBaseURL": "",
                "NustoBuildConfiguration": "Release"
            ],
            useDebugServer: false  // ignored in Release
        )
        XCTAssertEqual(url, "https://nusto-remote.alibaba-inc.com")
    }

    func testRelease_useDebugServerIgnored() {
        // Even with useDebugServer=true, Release always uses production URL.
        let url = ServerConfiguration.remoteServerBaseURL(
            infoDictionary: [
                "NustoServerBaseURL": "https://nusto-remote.alibaba-inc.com",
                "NustoDebugServerBaseURL": "http://localhost:3000",
                "NustoBuildConfiguration": "Release"
            ],
            useDebugServer: true
        )
        XCTAssertEqual(url, "https://nusto-remote.alibaba-inc.com")
    }

    // MARK: - Profile config

    func testProfile_missingProductionURL_isRejected() {
        XCTAssertThrowsError(try ServerConfiguration.resolveServerBaseURL(
            infoDictionary: [
                "NustoServerBaseURL": "",
                "NustoDebugServerBaseURL": "http://localhost:3000",
                "NustoBuildConfiguration": "Profile"
            ],
            useDebugServer: true
        )) { error in
            XCTAssertEqual(error as? ServerConfigurationError, .missingReleaseServerBaseURL)
        }
    }

    func testProfile_validHTTPS_usesProductionURL() throws {
        let url = try ServerConfiguration.resolveServerBaseURL(
            infoDictionary: [
                "NustoServerBaseURL": "https://nusto-remote.alibaba-inc.com",
                "NustoDebugServerBaseURL": "http://localhost:3000",
                "NustoBuildConfiguration": "Profile"
            ],
            useDebugServer: true
        )

        XCTAssertEqual(url, "https://nusto-remote.alibaba-inc.com")
    }

    // Note: Release + missing URL → preconditionFailure; not unit-testable without
    // a custom XCTAssertCrashes helper. Covered by the pre-build script in project.yml
    // and the Release build validation gate.

    // Note: Release + http URL → preconditionFailure; same caveat as above.
}
