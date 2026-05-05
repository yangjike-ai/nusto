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

    func testConcurrentGetOrCreateReturnsSinglePersistedId() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("installation.json")
        let callCount = 16
        let start = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        let queue = DispatchQueue(
            label: "InstallationIdentityStoreTests.concurrent",
            qos: .userInitiated,
            attributes: .concurrent
        )
        let lock = NSLock()
        var nextID = 0
        let store = InstallationIdentityStore(
            directory: dir,
            idProvider: {
                lock.lock()
                defer { lock.unlock() }

                nextID += 1
                let id = "inst_race_\(nextID)"
                Thread.sleep(forTimeInterval: 0.05)
                return id
            }
        )
        var results = Array<Result<String, Error>?>(repeating: nil, count: callCount)
        let resultsLock = NSLock()

        for index in 0..<callCount {
            group.enter()
            queue.async {
                start.wait()
                let result = Result {
                    try store.getOrCreateInstallationID()
                }
                resultsLock.lock()
                results[index] = result
                resultsLock.unlock()
                group.leave()
            }
        }

        for _ in 0..<callCount {
            start.signal()
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)

        let ids = try results.map { try XCTUnwrap($0).get() }
        XCTAssertEqual(Set(ids).count, 1)

        let data = try Data(contentsOf: file)
        let decoded = try JSONDecoder().decode(InstallationIdentityRecord.self, from: data)
        XCTAssertEqual(decoded.installationId, ids[0])
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-installation-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
