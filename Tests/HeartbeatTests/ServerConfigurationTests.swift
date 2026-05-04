import XCTest
@testable import Nusto

final class ServerConfigurationTests: XCTestCase {
    func testDebugUsesLocalhostWhenInjectedValueIsEmpty() throws {
        let url = try ServerConfiguration.defaultRemoteServerBaseURL(
            infoDictionaryValue: "",
            configurationName: "Debug"
        )

        XCTAssertEqual(url, "http://localhost:3000")
    }

    func testDebugUsesInjectedValueWhenPresent() throws {
        let url = try ServerConfiguration.defaultRemoteServerBaseURL(
            infoDictionaryValue: "https://dev.example.test",
            configurationName: "Debug"
        )

        XCTAssertEqual(url, "https://dev.example.test")
    }

    func testReleaseThrowsWhenInjectedValueIsMissing() {
        XCTAssertThrowsError(try ServerConfiguration.defaultRemoteServerBaseURL(
            infoDictionaryValue: "",
            configurationName: "Release"
        )) { error in
            XCTAssertEqual(error as? ServerConfigurationError, .missingReleaseServerBaseURL)
        }
    }

    func testReleaseUsesInjectedValueWhenPresent() throws {
        let url = try ServerConfiguration.defaultRemoteServerBaseURL(
            infoDictionaryValue: "https://api.example.test",
            configurationName: "Release"
        )

        XCTAssertEqual(url, "https://api.example.test")
    }

    func testRuntimeDefaultRoutesMissingReleaseValueToFailureHandler() {
        let url = ServerConfiguration.defaultRemoteServerBaseURL(
            infoDictionaryValue: "",
            configurationName: "Release",
            handleMissingReleaseServerBaseURL: { error in
                XCTAssertEqual(error, .missingReleaseServerBaseURL)
                return "release-missing"
            }
        )

        XCTAssertEqual(url, "release-missing")
    }
}
