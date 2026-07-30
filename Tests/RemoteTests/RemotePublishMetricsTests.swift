import Foundation
import XCTest
@testable import Nusto

final class RemotePublishMetricsTests: XCTestCase {
    func testStageNamesMatchProfileContract() {
        XCTAssertEqual(
            RemotePublishStage.allCases.map(\.rawValue),
            [
                "process_snapshot",
                "process_index",
                "ghostty_text_copy",
                "normalize",
                "encode",
                "socket_send"
            ]
        )
    }

    func testHarnessOutputKeepsOnlyNewestBoundedSamples() throws {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("nusto-remote-stages.json")
        defer { try? FileManager.default.removeItem(at: outputURL.deletingLastPathComponent()) }

        let clock = MetricsTestClock()
        let metrics = RemotePublishMetrics(
            outputURL: outputURL,
            stageSampleLimit: 2,
            freshnessSampleLimit: 2,
            nowNanoseconds: clock.now
        )

        for stage in [
            RemotePublishStage.processSnapshot,
            .processIndex,
            .ghosttyTextCopy
        ] {
            let token = metrics.begin(stage)
            clock.advance(milliseconds: 1)
            metrics.end(token)
        }

        for sessionId in ["pane_1", "pane_2", "pane_3"] {
            let token = metrics.beginCapture(sessionId: sessionId)
            clock.advance(milliseconds: 2)
            metrics.endCaptureToSend(token)
        }
        try metrics.flushHarnessSamples()

        let data = try Data(contentsOf: outputURL)
        let capture = try JSONDecoder().decode(RemotePublishMetricsCapture.self, from: data)
        XCTAssertEqual(capture.stageSamples.map(\.stage), [.processIndex, .ghosttyTextCopy])
        XCTAssertEqual(capture.stageSamples.map(\.durationMS), [1, 1])
        XCTAssertEqual(capture.captureToSendSamples.map(\.sessionId), ["pane_2", "pane_3"])
        XCTAssertEqual(capture.captureToSendSamples.map(\.durationMS), [2, 2])
    }

    func testProductionStyleMetricsDoNotWriteHarnessOutput() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let outputURL = directory.appendingPathComponent("nusto-remote-stages.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let metrics = RemotePublishMetrics(outputURL: nil)

        let token = metrics.begin(.encode)
        metrics.end(token)
        try metrics.flushHarnessSamples()

        XCTAssertFalse(FileManager.default.fileExists(atPath: outputURL.path))
    }
}

private final class MetricsTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    func now() -> UInt64 {
        lock.withLock { value }
    }

    func advance(milliseconds: UInt64) {
        lock.withLock { value += milliseconds * 1_000_000 }
    }
}
