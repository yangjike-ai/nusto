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

    func testReleaseRejectsPlainHTTPInjectedValue() {
        XCTAssertThrowsError(try ServerConfiguration.defaultRemoteServerBaseURL(
            infoDictionaryValue: "http://api.example.test",
            configurationName: "Release"
        )) { error in
            XCTAssertEqual(error as? ServerConfigurationError, .insecureReleaseServerBaseURL)
        }
    }

    func testReleaseRejectsMalformedHTTPSInjectedValue() {
        XCTAssertThrowsError(try ServerConfiguration.defaultRemoteServerBaseURL(
            infoDictionaryValue: "https://",
            configurationName: "Release"
        )) { error in
            XCTAssertEqual(error as? ServerConfigurationError, .insecureReleaseServerBaseURL)
        }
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
