import XCTest
@testable import Nusto

final class InstallationIdentityStoreTests: XCTestCase {
    func testGetOrCreateGeneratesInstPrefixedId() throws {
        let dir = try makeTempDirectory()
        let store = InstallationIdentityStore(directory: dir)

        let id = try store.getOrCreateInstallationID()

        XCTAssertTrue(id.hasPrefix("inst_"))
        XCTAssertGreaterThan(id.count, 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("installation.json").path))
    }

    func testGetOrCreatePersistsExistingId() throws {
        let dir = try makeTempDirectory()
        let first = InstallationIdentityStore(directory: dir)
        let id = try first.getOrCreateInstallationID()
        let second = InstallationIdentityStore(directory: dir)

        XCTAssertEqual(try second.getOrCreateInstallationID(), id)
    }

    func testCorruptJSONIsReplacedWithNewId() throws {
        let dir = try makeTempDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("installation.json")
        try Data("not-json".utf8).write(to: file)

        let id = try InstallationIdentityStore(directory: dir).getOrCreateInstallationID()

        XCTAssertTrue(id.hasPrefix("inst_"))
        let data = try Data(contentsOf: file)
        let decoded = try JSONDecoder().decode(InstallationIdentityRecord.self, from: data)
        XCTAssertEqual(decoded.installationId, id)
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-installation-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
