import XCTest
@testable import Nusto

final class ClaudeStatusLineInstallerTests: XCTestCase {
    var tempHome: URL!
    var settingsURL: URL!
    var scriptDir: URL!

    override func setUp() {
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-install-\(UUID())")
        try? FileManager.default.createDirectory(at: tempHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        settingsURL = tempHome.appendingPathComponent(".claude/settings.json")
        scriptDir = tempHome.appendingPathComponent(".claude/scripts")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempHome)
    }

    func testInstall_writesScript() throws {
        let installer = ClaudeStatusLineInstaller(claudeDir: tempHome.appendingPathComponent(".claude"))
        try installer.install()
        let scriptPath = scriptDir.appendingPathComponent(StatusLineScript.scriptName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: scriptPath.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: scriptPath.path)
        let perms = attrs[.posixPermissions] as? NSNumber
        XCTAssertEqual(perms?.intValue, 0o755)
    }

    func testInstall_addsCommandToSettings() throws {
        let installer = ClaudeStatusLineInstaller(claudeDir: tempHome.appendingPathComponent(".claude"))
        try Data("{}".utf8).write(to: settingsURL)
        try installer.install()
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        let statusLine = json?["statusLine"] as? [String: Any]
        XCTAssertNotNil(statusLine?["command"])
    }

    func testInstall_wrapsExistingCommand() throws {
        let installer = ClaudeStatusLineInstaller(claudeDir: tempHome.appendingPathComponent(".claude"))
        let existing = ["statusLine": ["command": "/path/to/user/script"]]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)

        try installer.install()
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        XCTAssertEqual(json?["_nustoOriginalStatusLine"] as? String, "/path/to/user/script")
    }
}
