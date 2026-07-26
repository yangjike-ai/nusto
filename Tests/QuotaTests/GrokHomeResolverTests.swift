import Foundation
import XCTest
@testable import Nusto

final class GrokHomeResolverTests: XCTestCase {
    private var root: URL!
    private var fakeHome: URL!
    private var defaultGrokHome: URL!

    override func setUpWithError() throws {
        let temporaryPath = FileManager.default.temporaryDirectory.path
        let canonicalTemporaryPath = temporaryPath.hasPrefix("/var/")
            ? "/private\(temporaryPath)"
            : temporaryPath
        root = URL(fileURLWithPath: canonicalTemporaryPath, isDirectory: true)
            .appendingPathComponent("nusto-grok-home-\(UUID())", isDirectory: true)
        fakeHome = root.appendingPathComponent("user", isDirectory: true)
        defaultGrokHome = fakeHome.appendingPathComponent(".grok", isDirectory: true)
        try FileManager.default.createDirectory(
            at: defaultGrokHome,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        if let root {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testPrecedenceOverrideThenEnvironmentThenDefault() throws {
        let overridden = root.appendingPathComponent("override/.grok", isDirectory: true)
        let inherited = root.appendingPathComponent("environment/.grok", isDirectory: true)
        try FileManager.default.createDirectory(at: overridden, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: inherited, withIntermediateDirectories: true)

        let overrideResult = try GrokHomeResolver.resolve(
            override: overridden.path,
            environment: ["GROK_HOME": inherited.path],
            homeDirectory: fakeHome
        )
        XCTAssertEqual(overrideResult.url.path, overridden.path)
        XCTAssertEqual(overrideResult.source, .settingsOverride)

        let environmentResult = try GrokHomeResolver.resolve(
            override: nil,
            environment: ["GROK_HOME": inherited.path],
            homeDirectory: fakeHome
        )
        XCTAssertEqual(environmentResult.url.path, inherited.path)
        XCTAssertEqual(environmentResult.source, .environment)

        let defaultResult = try GrokHomeResolver.resolve(
            override: nil,
            environment: [:],
            homeDirectory: fakeHome
        )
        XCTAssertEqual(defaultResult.url.path, defaultGrokHome.path)
        XCTAssertEqual(defaultResult.source, .defaultHome)
    }

    func testExplicitEmptyAndRelativePathsDoNotFallBack() {
        XCTAssertThrowsError(
            try GrokHomeResolver.resolve(
                override: "  ",
                environment: ["GROK_HOME": defaultGrokHome.path],
                homeDirectory: fakeHome
            )
        ) { error in
            XCTAssertEqual(error as? GrokHomeResolutionError, .empty(source: .settingsOverride))
        }

        XCTAssertThrowsError(
            try GrokHomeResolver.resolve(
                override: nil,
                environment: ["GROK_HOME": ".grok"],
                homeDirectory: fakeHome
            )
        ) { error in
            XCTAssertEqual(error as? GrokHomeResolutionError, .notAbsolute(".grok"))
        }
    }

    func testRejectsMissingFilesAndBroadDirectories() throws {
        let file = root.appendingPathComponent("not-a-directory")
        try Data().write(to: file)

        for (path, expected) in [
            (root.appendingPathComponent("missing").path, GrokHomeResolutionError.missing(root.appendingPathComponent("missing").path)),
            (file.path, GrokHomeResolutionError.notDirectory(file.path)),
            (fakeHome.path, GrokHomeResolutionError.tooBroad(fakeHome.path)),
            ("/", GrokHomeResolutionError.tooBroad("/")),
        ] {
            XCTAssertThrowsError(
                try GrokHomeResolver.resolve(
                    override: path,
                    environment: [:],
                    homeDirectory: fakeHome
                )
            ) { error in
                XCTAssertEqual(error as? GrokHomeResolutionError, expected)
            }
        }
    }

    func testRejectsEveryMachineWideRootDirectory() {
        for path in [
            "/System",
            "/Library",
            "/Applications",
            "/dev",
            "/Network",
            "/bin",
            "/sbin",
        ] {
            XCTAssertThrowsError(
                try GrokHomeResolver.resolve(
                    override: path,
                    environment: [:],
                    homeDirectory: fakeHome
                )
            ) { error in
                XCTAssertEqual(
                    error as? GrokHomeResolutionError,
                    .tooBroad(path)
                )
            }
        }
    }

    func testRejectsCanonicalPrivateMachineWideDirectories() {
        for path in [
            "/private/var",
            "/private/etc",
            "/private/tmp",
            "/private/tftpboot",
        ] {
            XCTAssertThrowsError(
                try GrokHomeResolver.resolve(
                    override: path,
                    environment: [:],
                    homeDirectory: fakeHome
                )
            ) { error in
                XCTAssertEqual(
                    error as? GrokHomeResolutionError,
                    .tooBroad(path)
                )
            }
        }
    }

    func testRejectsSymlinkTargetAndSymlinkPathComponent() throws {
        let real = root.appendingPathComponent("real/.grok", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let directLink = root.appendingPathComponent("linked-home")
        try FileManager.default.createSymbolicLink(at: directLink, withDestinationURL: real)

        XCTAssertThrowsError(
            try GrokHomeResolver.resolve(
                override: directLink.path,
                environment: [:],
                homeDirectory: fakeHome
            )
        ) { error in
            XCTAssertEqual(
                error as? GrokHomeResolutionError,
                .symbolicLink(directLink.path)
            )
        }

        let linkedParent = root.appendingPathComponent("linked-parent")
        try FileManager.default.createSymbolicLink(
            at: linkedParent,
            withDestinationURL: real.deletingLastPathComponent()
        )
        let nested = linkedParent.appendingPathComponent(".grok")
        XCTAssertThrowsError(
            try GrokHomeResolver.resolve(
                override: nested.path,
                environment: [:],
                homeDirectory: fakeHome
            )
        ) { error in
            XCTAssertEqual(
                error as? GrokHomeResolutionError,
                .symbolicLink(nested.path)
            )
        }
    }

    func testResolveNeverCreatesMissingDefault() throws {
        try FileManager.default.removeItem(at: defaultGrokHome)

        XCTAssertThrowsError(
            try GrokHomeResolver.resolve(
                override: nil,
                environment: [:],
                homeDirectory: fakeHome
            )
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: defaultGrokHome.path))
    }
}
