// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Darwin
import Foundation

/// Experimental, read-only ACP probe. It launches the official CLI only when
/// the opt-in `GrokBillingController` calls it, performs `initialize`, verifies
/// the official top-level `_meta.grokShell` marker, then calls `x.ai/billing`.
struct GrokStdioBillingProbe: GrokBillingProbing {
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    func fetch(
        home: GrokHomeSelection,
        timeout: TimeInterval
    ) async throws -> GrokBillingProbeResult {
        let observedAt = now()
        let worker = Task.detached(priority: .utility) {
            try Self.runBlocking(
                home: home,
                timeout: timeout,
                observedAt: observedAt
            )
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func runBlocking(
        home: GrokHomeSelection,
        timeout: TimeInterval,
        observedAt: Date
    ) throws -> GrokBillingProbeResult {
        try Task.checkCancellation()
        guard timeout > 0,
              let executableURL = executableURL(in: home)
        else { return .unavailable }

        let process = Process()
        let standardInput = Pipe()
        let standardOutput = Pipe()
        process.executableURL = executableURL
        process.arguments = ["agent", "stdio"]
        var environment = ProcessInfo.processInfo.environment
        environment["GROK_HOME"] = home.url.path
        process.environment = environment
        process.standardInput = standardInput
        process.standardOutput = standardOutput
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return .unavailable
        }
        let processGroupID = process.processIdentifier
        guard processGroupID > 1,
              processGroupID != Darwin.getpgrp(),
              Darwin.getpgid(processGroupID) == processGroupID
        else {
            stopLeader(process)
            return .unavailable
        }
        defer {
            try? standardInput.fileHandleForWriting.close()
            stop(process, processGroupID: processGroupID)
        }

        let deadline = Date().addingTimeInterval(timeout)
        let reader = BlockingJSONLineReader(
            fileDescriptor: standardOutput.fileHandleForReading.fileDescriptor
        )
        do {
            try write(Self.initializeRequest, to: standardInput.fileHandleForWriting)
            let initializeResponse = try reader.readResponse(id: 1, deadline: deadline)
            switch GrokBillingWireDecoder.decodeInitializeResponse(initializeResponse) {
            case .officialGrokShell:
                break
            case .unauthenticated:
                return .unauthenticated
            case .unsupported:
                return .unsupported
            case .unavailable:
                return .unavailable
            }

            try Task.checkCancellation()
            try write(Self.billingRequest, to: standardInput.fileHandleForWriting)
            let billingResponse = try reader.readResponse(id: 2, deadline: deadline)
            return GrokBillingWireDecoder.decodeBillingResponse(
                billingResponse,
                observedAt: observedAt
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .unavailable
        }
    }

    private static let initializeRequest = Data(
        """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1","clientCapabilities":{}}}

        """.utf8
    )

    private static let billingRequest = Data(
        """
        {"jsonrpc":"2.0","id":2,"method":"x.ai/billing","params":{}}

        """.utf8
    )

    static func write(_ data: Data, to handle: FileHandle) throws {
        try Task.checkCancellation()
        guard Darwin.fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try handle.write(contentsOf: data)
    }

    private static func executableURL(in home: GrokHomeSelection) -> URL? {
        let fileManager = FileManager.default
        guard (try? GrokHomeResolver.revalidate(home, fileManager: fileManager)) != nil else {
            return nil
        }
        var candidates = [
            home.url.appendingPathComponent("bin/grok"),
            home.url.appendingPathComponent("downloads/xai-grok-pager"),
        ]
        let downloads = home.url.appendingPathComponent("downloads", isDirectory: true)
        if let artifacts = try? fileManager.contentsOfDirectory(
            at: downloads,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            candidates += artifacts.filter {
                AIKind.detect(executable: $0.lastPathComponent) == .grok
            }
        }

        let homePrefix = home.url.standardizedFileURL.path + "/"
        for candidate in candidates {
            guard fileManager.isExecutableFile(atPath: candidate.path) else { continue }
            let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
            // The official `bin/grok` is a symlink into `$GROK_HOME/downloads`.
            // Refuse a replacement that escapes the already validated home.
            guard resolved.path.hasPrefix(homePrefix) else { continue }
            return candidate
        }
        return nil
    }

    static func stop(_ process: Process, processGroupID: pid_t) {
        guard processGroupID > 1,
              processGroupID != Darwin.getpgrp()
        else {
            stopLeader(process)
            return
        }

        // Foundation launches Process in a private process group on macOS.
        // Signal the saved group even when its leader has already exited so a
        // TERM-resistant helper cannot survive a timeout or cancellation.
        _ = Darwin.kill(-processGroupID, SIGTERM)
        let graceDeadline = Date().addingTimeInterval(0.25)
        while process.isRunning, Date() < graceDeadline {
            usleep(10_000)
        }
        _ = Darwin.kill(-processGroupID, SIGKILL)
        process.waitUntilExit()
    }

    private static func stopLeader(_ process: Process) {
        guard process.isRunning else {
            process.waitUntilExit()
            return
        }
        process.terminate()
        let graceDeadline = Date().addingTimeInterval(0.25)
        while process.isRunning, Date() < graceDeadline {
            usleep(10_000)
        }
        if process.isRunning {
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
    }
}

enum GrokBillingWireDecoder {
    enum InitializeOutcome: Equatable {
        case officialGrokShell
        case unauthenticated
        case unsupported
        case unavailable
    }

    static func isOfficialGrokShell(_ data: Data) -> Bool {
        decodeInitializeResponse(data) == .officialGrokShell
    }

    static func decodeInitializeResponse(_ data: Data) -> InitializeOutcome {
        guard let response = try? JSONDecoder().decode(InitializeResponse.self, from: data)
        else { return .unavailable }
        if let error = response.error {
            switch error.code {
            case -32_000:
                return .unauthenticated
            case -32_601:
                return .unsupported
            default:
                return .unavailable
            }
        }
        return response.result?.meta?.grokShell == true
            ? .officialGrokShell
            : .unsupported
    }

    static func decodeBillingResponse(
        _ data: Data,
        observedAt: Date
    ) -> GrokBillingProbeResult {
        guard let response = try? JSONDecoder().decode(BillingResponse.self, from: data) else {
            return .unavailable
        }
        if let error = response.error {
            switch error.code {
            case -32_000:
                return .unauthenticated
            case -32_601:
                return .unsupported
            default:
                return .unavailable
            }
        }
        guard let config = response.result?.config,
              let percentage = config.creditUsagePercent,
              percentage.isFinite,
              (0 ... 100).contains(percentage),
              let currentPeriod = config.currentPeriod,
              let kind = normalizedPeriodKind(currentPeriod.type)
        else { return .unavailable }

        var startsAt = strictRFC3339Date(currentPeriod.start)
        var resetsAt = strictRFC3339Date(currentPeriod.end)
        if let start = startsAt, let end = resetsAt, end <= start {
            startsAt = nil
            resetsAt = nil
        }
        let period = GrokBillingPeriod(
            kind: kind,
            usedPercentage: percentage,
            startsAt: startsAt,
            resetsAt: resetsAt
        )
        return .value(
            GrokBillingSnapshot(
                periods: [period],
                observedAt: observedAt,
                isStale: false
            )
        )
    }

    private static func normalizedPeriodKind(_ rawValue: String?) -> String? {
        guard var value = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              value.count <= 96
        else { return nil }
        let prefix = "USAGE_PERIOD_TYPE_"
        if value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
        }
        guard value.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
        else { return nil }
        let normalized = value
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        return normalized.isEmpty ? nil : normalized
    }

    private static func strictRFC3339Date(_ value: String?) -> Date? {
        guard let value,
              value.range(
                of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})$"#,
                options: .regularExpression
              ) != nil
        else { return nil }

        let text = value as NSString
        guard let year = Int(text.substring(with: NSRange(location: 0, length: 4))),
              let month = Int(text.substring(with: NSRange(location: 5, length: 2))),
              let day = Int(text.substring(with: NSRange(location: 8, length: 2))),
              let hour = Int(text.substring(with: NSRange(location: 11, length: 2))),
              let minute = Int(text.substring(with: NSRange(location: 14, length: 2))),
              let second = Int(text.substring(with: NSRange(location: 17, length: 2))),
              year > 0,
              (1 ... 12).contains(month),
              (0 ... 23).contains(hour),
              (0 ... 59).contains(minute),
              (0 ... 59).contains(second)
        else { return nil }

        let timezoneOffset: Int
        let timezoneStart: Int
        if value.hasSuffix("Z") {
            timezoneOffset = 0
            timezoneStart = text.length - 1
        } else {
            timezoneStart = text.length - 6
            let sign = text.substring(with: NSRange(location: timezoneStart, length: 1))
            guard let offsetHour = Int(
                text.substring(with: NSRange(location: timezoneStart + 1, length: 2))
            ),
            let offsetMinute = Int(
                text.substring(with: NSRange(location: timezoneStart + 4, length: 2))
            ),
            (0 ... 23).contains(offsetHour),
            (0 ... 59).contains(offsetMinute)
            else { return nil }
            let seconds = (offsetHour * 60 + offsetMinute) * 60
            timezoneOffset = sign == "-" ? -seconds : seconds
        }
        guard let timeZone = TimeZone(secondsFromGMT: timezoneOffset) else {
            return nil
        }

        var nanosecond = 0
        if timezoneStart > 19 {
            let fraction = text.substring(
                with: NSRange(location: 20, length: timezoneStart - 20)
            )
            guard let parsed = Int(
                fraction.padding(
                    toLength: 9,
                    withPad: "0",
                    startingAt: 0
                )
            ) else { return nil }
            nanosecond = parsed
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(
            calendar: calendar,
            timeZone: timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second,
            nanosecond: nanosecond
        )
        guard components.isValidDate else { return nil }
        return calendar.date(from: components)
    }

    private struct InitializeResponse: Decodable {
        let result: InitializeResult?
        let error: RPCError?
    }

    private struct InitializeResult: Decodable {
        let meta: InitializeMeta?

        enum CodingKeys: String, CodingKey {
            case meta = "_meta"
        }
    }

    private struct InitializeMeta: Decodable {
        let grokShell: Bool?
    }

    private struct BillingResponse: Decodable {
        let result: BillingResult?
        let error: RPCError?
    }

    private struct BillingResult: Decodable {
        let config: BillingConfig?
    }

    private struct BillingConfig: Decodable {
        let creditUsagePercent: Double?
        let currentPeriod: CurrentPeriod?
    }

    private struct CurrentPeriod: Decodable {
        let type: String?
        let start: String?
        let end: String?
    }

    private struct RPCError: Decodable {
        let code: Int
        // Deliberately do not decode message/data; they may contain account
        // details or other provider text and are not needed for classification.
    }
}

private final class BlockingJSONLineReader {
    private let fileDescriptor: Int32
    private var partial = Data()
    private var queued: [Data] = []
    private var droppingOversizedLine = false
    private let maximumLineBytes = 1_048_576

    init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
    }

    func readResponse(id: Int, deadline: Date) throws -> Data {
        while true {
            try Task.checkCancellation()
            while !queued.isEmpty {
                let line = queued.removeFirst()
                if (try? JSONDecoder().decode(ResponseMarker.self, from: line).id) == id {
                    return line
                }
            }

            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw POSIXError(.ETIMEDOUT) }
            var descriptor = pollfd(
                fd: fileDescriptor,
                events: Int16(POLLIN | POLLHUP | POLLERR),
                revents: 0
            )
            let waitMilliseconds = Int32(
                min(100, max(1, Int(remaining * 1_000)))
            )
            let pollResult = Darwin.poll(&descriptor, 1, waitMilliseconds)
            if pollResult < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if pollResult == 0 { continue }
            if descriptor.revents & Int16(POLLIN) != 0 {
                var bytes = [UInt8](repeating: 0, count: 64 * 1_024)
                let count = Darwin.read(fileDescriptor, &bytes, bytes.count)
                if count > 0 {
                    consume(Data(bytes[0..<count]))
                    continue
                }
                if count < 0, errno == EINTR { continue }
            }
            if descriptor.revents & Int16(POLLHUP | POLLERR) != 0 {
                throw POSIXError(.EPIPE)
            }
        }
    }

    private func consume(_ data: Data) {
        for byte in data {
            if byte == 0x0A {
                if droppingOversizedLine {
                    droppingOversizedLine = false
                    partial.removeAll(keepingCapacity: true)
                } else if !partial.isEmpty {
                    queued.append(partial)
                    partial.removeAll(keepingCapacity: true)
                }
                continue
            }
            guard !droppingOversizedLine else { continue }
            partial.append(byte)
            if partial.count > maximumLineBytes {
                partial.removeAll(keepingCapacity: true)
                droppingOversizedLine = true
            }
        }
    }

    private struct ResponseMarker: Decodable {
        let id: Int?
    }
}
