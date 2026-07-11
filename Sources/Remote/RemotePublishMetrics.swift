import Foundation
import OSLog

enum RemotePublishStage: String, CaseIterable, Codable, Sendable {
    case processSnapshot = "process_snapshot"
    case processIndex = "process_index"
    case ghosttyTextCopy = "ghostty_text_copy"
    case normalize
    case encode
    case socketSend = "socket_send"
}

struct RemotePublishStageSample: Codable, Equatable, Sendable {
    let stage: RemotePublishStage
    let durationMS: Double
}

struct RemotePublishCaptureToSendSample: Codable, Equatable, Sendable {
    let sessionId: String
    let durationMS: Double
}

struct RemotePublishMetricsCapture: Codable, Equatable, Sendable {
    let stageSamples: [RemotePublishStageSample]
    let captureToSendSamples: [RemotePublishCaptureToSendSample]
}

final class RemotePublishMetrics: @unchecked Sendable {
    struct StageToken: @unchecked Sendable {
        fileprivate let stage: RemotePublishStage
        fileprivate let signpostID: OSSignpostID
        fileprivate let startedAt: UInt64?
    }

    struct CaptureToken: Sendable {
        fileprivate let sessionId: String
        fileprivate let startedAt: UInt64
    }

    static let shared = RemotePublishMetrics(outputURL: defaultOutputURL())

    private static let log = OSLog(subsystem: "ai.nusto.app", category: "RemotePublish")

    private let lock = NSLock()
    private let outputURL: URL?
    private let stageSampleLimit: Int
    private let freshnessSampleLimit: Int
    private let nowNanoseconds: @Sendable () -> UInt64
    private var stageSamples: [RemotePublishStageSample] = []
    private var captureToSendSamples: [RemotePublishCaptureToSendSample] = []

    init(
        outputURL: URL?,
        stageSampleLimit: Int = 2_048,
        freshnessSampleLimit: Int = 512,
        nowNanoseconds: @escaping @Sendable () -> UInt64 = {
            DispatchTime.now().uptimeNanoseconds
        }
    ) {
        self.outputURL = outputURL
        self.stageSampleLimit = max(0, stageSampleLimit)
        self.freshnessSampleLimit = max(0, freshnessSampleLimit)
        self.nowNanoseconds = nowNanoseconds
    }

    func begin(_ stage: RemotePublishStage) -> StageToken {
        let signpostID = OSSignpostID(log: Self.log)
        emitBegin(stage, signpostID: signpostID)
        return StageToken(
            stage: stage,
            signpostID: signpostID,
            startedAt: outputURL == nil ? nil : nowNanoseconds()
        )
    }

    func end(_ token: StageToken) {
        emitEnd(token.stage, signpostID: token.signpostID)
        guard outputURL != nil, let startedAt = token.startedAt else { return }
        let duration = milliseconds(since: startedAt)
        lock.withLock {
            stageSamples.append(RemotePublishStageSample(
                stage: token.stage,
                durationMS: duration
            ))
            trim(&stageSamples, limit: stageSampleLimit)
        }
    }

    func beginCapture(sessionId: String) -> CaptureToken? {
        guard outputURL != nil else { return nil }
        return CaptureToken(sessionId: sessionId, startedAt: nowNanoseconds())
    }

    func endCaptureToSend(_ token: CaptureToken?) {
        guard outputURL != nil, let token else { return }
        let duration = milliseconds(since: token.startedAt)
        lock.withLock {
            captureToSendSamples.append(RemotePublishCaptureToSendSample(
                sessionId: token.sessionId,
                durationMS: duration
            ))
            trim(&captureToSendSamples, limit: freshnessSampleLimit)
        }
    }

    func flushHarnessSamples() throws {
        guard let outputURL else { return }
        let capture = lock.withLock {
            RemotePublishMetricsCapture(
                stageSamples: stageSamples,
                captureToSendSamples: captureToSendSamples
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(capture)
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: outputURL, options: .atomic)
    }

    private func milliseconds(since startedAt: UInt64) -> Double {
        let finishedAt = nowNanoseconds()
        guard finishedAt >= startedAt else { return 0 }
        return Double(finishedAt - startedAt) / 1_000_000
    }

    private func trim<T>(_ values: inout [T], limit: Int) {
        guard values.count > limit else { return }
        values.removeFirst(values.count - limit)
    }

    private static func defaultOutputURL() -> URL? {
        #if PERFORMANCE_HARNESS
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent(".build/perf/nusto-remote-stages.json")
        #else
        nil
        #endif
    }

    private func emitBegin(_ stage: RemotePublishStage, signpostID: OSSignpostID) {
        switch stage {
        case .processSnapshot:
            os_signpost(.begin, log: Self.log, name: "process_snapshot", signpostID: signpostID)
        case .processIndex:
            os_signpost(.begin, log: Self.log, name: "process_index", signpostID: signpostID)
        case .ghosttyTextCopy:
            os_signpost(.begin, log: Self.log, name: "ghostty_text_copy", signpostID: signpostID)
        case .normalize:
            os_signpost(.begin, log: Self.log, name: "normalize", signpostID: signpostID)
        case .encode:
            os_signpost(.begin, log: Self.log, name: "encode", signpostID: signpostID)
        case .socketSend:
            os_signpost(.begin, log: Self.log, name: "socket_send", signpostID: signpostID)
        }
    }

    private func emitEnd(_ stage: RemotePublishStage, signpostID: OSSignpostID) {
        switch stage {
        case .processSnapshot:
            os_signpost(.end, log: Self.log, name: "process_snapshot", signpostID: signpostID)
        case .processIndex:
            os_signpost(.end, log: Self.log, name: "process_index", signpostID: signpostID)
        case .ghosttyTextCopy:
            os_signpost(.end, log: Self.log, name: "ghostty_text_copy", signpostID: signpostID)
        case .normalize:
            os_signpost(.end, log: Self.log, name: "normalize", signpostID: signpostID)
        case .encode:
            os_signpost(.end, log: Self.log, name: "encode", signpostID: signpostID)
        case .socketSend:
            os_signpost(.end, log: Self.log, name: "socket_send", signpostID: signpostID)
        }
    }
}
