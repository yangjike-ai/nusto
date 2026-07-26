// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Darwin
import Foundation

/// Grok's session identity is deliberately distinct from Nusto pane/session
/// UUIDs. It is kept in this local lifecycle service only and is never encoded
/// into Remote or telemetry payloads.
struct GrokExternalSessionID: Hashable, Sendable {
    let rawValue: String

    init?(_ rawValue: String) {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 512 else { return nil }
        self.rawValue = value
    }
}

struct GrokPromptID: Hashable, Sendable {
    let rawValue: String

    init?(_ rawValue: String?) {
        guard let rawValue else { return nil }
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 512 else { return nil }
        self.rawValue = value
    }
}

struct GrokEventID: Hashable, Sendable {
    let rawValue: String

    init?(_ rawValue: String?) {
        guard let rawValue else { return nil }
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 512 else { return nil }
        self.rawValue = value
    }
}

enum GrokHookEventName: String, Sendable {
    case sessionStart = "SessionStart"
    case userPromptSubmit = "UserPromptSubmit"
    case stop = "Stop"
    case stopFailure = "StopFailure"
    case notification = "Notification"
    case sessionEnd = "SessionEnd"
}

struct GrokHookEvent: Equatable, Sendable {
    let name: GrokHookEventName
    let tty: String?
    let sessionID: GrokExternalSessionID
    let promptID: GrokPromptID?
    let stopReason: String?
    let notificationType: String?
    let eventID: GrokEventID?
    let timestamp: Date
    /// Present only when the official RFC3339 hook timestamp survived strict
    /// parsing. Unlike the local epoch fallback, this is safe as a replay
    /// boundary for an updates.jsonl tailer started after the hook fired.
    let replayBoundary: Date?
    let homeGeneration: UUID
}

enum GrokHookEventParser {
    static func parse(_ data: Data, homeGeneration: UUID) -> GrokHookEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["source"] as? String == "grok",
              let rawEvent = object["event"] as? String,
              let name = GrokHookEventName(rawValue: rawEvent),
              let rawSessionID = object["session_id"] as? String,
              let sessionID = GrokExternalSessionID(rawSessionID)
        else { return nil }

        let tty = boundedString(object["tty"])
        let stopReason = boundedString(object["stop_reason"])
        let notificationType = boundedString(object["notification_type"])
        let seconds = object["ts"] as? TimeInterval
            ?? (object["ts"] as? NSNumber)?.doubleValue
            ?? 0
        let replayBoundary = GrokLifecycleRFC3339DateParser.parse(
            object["occurred_at"] as? String
        )
        return GrokHookEvent(
            name: name,
            tty: tty?.isEmpty == true ? nil : tty,
            sessionID: sessionID,
            promptID: GrokPromptID(object["prompt_id"] as? String),
            stopReason: stopReason?.isEmpty == true ? nil : stopReason,
            notificationType: notificationType?.isEmpty == true ? nil : notificationType,
            eventID: GrokEventID(object["event_id"] as? String),
            timestamp: replayBoundary ?? Date(timeIntervalSince1970: seconds),
            replayBoundary: replayBoundary,
            homeGeneration: homeGeneration
        )
    }

    private static func boundedString(_ value: Any?) -> String? {
        guard let value = value as? String, value.count <= 512 else { return nil }
        return value
    }
}

struct GrokSessionUpdate: Equatable, Sendable {
    let sessionID: GrokExternalSessionID
    let promptID: GrokPromptID
    let stopReason: String
    let eventID: GrokEventID?
    let occurredAt: Date?
    let occurredAtIsPrecise: Bool
    let homeGeneration: UUID

    init(
        sessionID: GrokExternalSessionID,
        promptID: GrokPromptID,
        stopReason: String,
        eventID: GrokEventID?,
        occurredAt: Date? = nil,
        occurredAtIsPrecise: Bool = true,
        homeGeneration: UUID
    ) {
        self.sessionID = sessionID
        self.promptID = promptID
        self.stopReason = stopReason
        self.eventID = eventID
        self.occurredAt = occurredAt
        self.occurredAtIsPrecise = occurredAtIsPrecise
        self.homeGeneration = homeGeneration
    }
}

enum GrokSessionUpdatesLocationError: LocalizedError, Equatable {
    case invalidSessionID
    case sessionsDirectoryMissing
    case notFound
    case ambiguous(matchCount: Int)

    var errorDescription: String? {
        switch self {
        case .invalidSessionID:
            "The Grok session identifier is not a path-safe UUID."
        case .sessionsDirectoryMissing:
            "The Grok sessions directory does not exist."
        case .notFound:
            "No updates stream was found for this Grok session."
        case .ambiguous:
            "More than one updates stream matched this Grok session."
        }
    }
}

/// Locates the official
/// `$GROK_HOME/sessions/<encoded-cwd>/<sessionId>/updates.jsonl` stream.
///
/// The encoded-cwd algorithm includes a BLAKE3 fallback for long paths, so
/// Nusto follows Grok's own fallback and enumerates exactly one cwd-directory
/// level instead of reimplementing that encoding. It never opens summaries or
/// recursively scans session content.
enum GrokSessionUpdatesLocator {
    static func locate(
        home: GrokHomeSelection,
        sessionID: GrokExternalSessionID,
        fileManager: FileManager = .default
    ) throws -> URL {
        try GrokHomeResolver.revalidate(home, fileManager: fileManager)
        guard isPathSafeUUID(sessionID.rawValue) else {
            throw GrokSessionUpdatesLocationError.invalidSessionID
        }
        let sessions = home.url.appendingPathComponent("sessions", isDirectory: true)
        let sessionsValues = try? sessions.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        )
        guard sessionsValues?.isDirectory == true,
              sessionsValues?.isSymbolicLink != true
        else {
            throw GrokSessionUpdatesLocationError.sessionsDirectoryMissing
        }

        let cwdDirectories = try fileManager.contentsOfDirectory(
            at: sessions,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        var matches: [URL] = []
        for cwdDirectory in cwdDirectories {
            let cwdValues = try? cwdDirectory.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            )
            guard cwdValues?.isDirectory == true, cwdValues?.isSymbolicLink != true else {
                continue
            }
            let sessionDirectory = cwdDirectory
                .appendingPathComponent(sessionID.rawValue, isDirectory: true)
            let sessionValues = try? sessionDirectory.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            )
            guard sessionValues?.isDirectory == true,
                  sessionValues?.isSymbolicLink != true
            else { continue }
            let candidate = sessionDirectory.appendingPathComponent("updates.jsonl")
            let updateValues = try? candidate.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
            )
            if updateValues?.isRegularFile == true, updateValues?.isSymbolicLink != true {
                matches.append(candidate)
            }
        }

        switch matches.count {
        case 0:
            throw GrokSessionUpdatesLocationError.notFound
        case 1:
            return matches[0]
        default:
            throw GrokSessionUpdatesLocationError.ambiguous(matchCount: matches.count)
        }
    }

    private static func isPathSafeUUID(_ value: String) -> Bool {
        guard let uuid = UUID(uuidString: value) else { return false }
        return uuid.uuidString.caseInsensitiveCompare(value) == .orderedSame
    }
}

/// Privacy-minimal decoder for Grok's persisted session-update envelope.
///
/// Only the official turn-completion shape is modeled. Codable therefore
/// discards `agent_result`, `usage`, conversation chunks, tool data and every
/// unrelated update without exposing them to callers.
enum GrokSessionUpdateParser {
    static func parse(_ data: Data, homeGeneration: UUID) -> GrokSessionUpdate? {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.method == "_x.ai/session/update",
              envelope.params.update.sessionUpdate == "turn_completed",
              let sessionID = GrokExternalSessionID(envelope.params.sessionID),
              let promptID = GrokPromptID(envelope.params.update.promptID),
              !envelope.params.update.stopReason.isEmpty,
              envelope.params.update.stopReason.count <= 512
        else { return nil }

        let occurrence = occurrence(
            timestamp: envelope.timestamp,
            agentTimestampMilliseconds: envelope.params.meta?.agentTimestampMilliseconds
        )
        return GrokSessionUpdate(
            sessionID: sessionID,
            promptID: promptID,
            stopReason: envelope.params.update.stopReason,
            eventID: GrokEventID(envelope.params.meta?.eventID),
            occurredAt: occurrence.date,
            occurredAtIsPrecise: occurrence.isPrecise,
            homeGeneration: homeGeneration
        )
    }

    private static func occurrence(
        timestamp: PersistedTimestamp?,
        agentTimestampMilliseconds: Int64?
    ) -> (date: Date?, isPrecise: Bool) {
        if let milliseconds = agentTimestampMilliseconds,
           milliseconds > 0,
           milliseconds <= 253_402_300_799_000 {
            return (
                Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1_000),
                true
            )
        }
        switch timestamp {
        case .unixSeconds(let seconds)
            where seconds > 0 && seconds <= 253_402_300_799:
            return (Date(timeIntervalSince1970: TimeInterval(seconds)), false)
        case .rfc3339(let value):
            return (GrokLifecycleRFC3339DateParser.parse(value), true)
        case nil, .unixSeconds:
            return (nil, false)
        }
    }

    private struct Envelope: Decodable {
        let timestamp: PersistedTimestamp?
        let method: String
        let params: Params
    }

    private enum PersistedTimestamp: Decodable {
        case unixSeconds(UInt64)
        case rfc3339(String)

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(UInt64.self) {
                self = .unixSeconds(value)
            } else {
                self = .rfc3339(try container.decode(String.self))
            }
        }
    }

    private struct Params: Decodable {
        let sessionID: String
        let update: Update
        let meta: Meta?

        enum CodingKeys: String, CodingKey {
            case sessionID = "sessionId"
            case update
            case meta = "_meta"
        }
    }

    private struct Update: Decodable {
        let sessionUpdate: String
        let promptID: String
        let stopReason: String

        enum CodingKeys: String, CodingKey {
            case sessionUpdate
            case promptID = "prompt_id"
            case stopReason = "stop_reason"
        }
    }

    private struct Meta: Decodable {
        let eventID: String?
        let agentTimestampMilliseconds: Int64?

        enum CodingKeys: String, CodingKey {
            case eventID = "eventId"
            case agentTimestampMilliseconds = "agentTimestampMs"
        }
    }
}

private enum GrokLifecycleRFC3339DateParser {
    static func parse(_ value: String?) -> Date? {
        guard let value,
              value.range(
                  of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})$"#,
                  options: .regularExpression
              ) != nil
        else { return nil }

        let text = value as NSString
        guard let year = integer(in: text, at: 0, length: 4),
              let month = integer(in: text, at: 5, length: 2),
              let day = integer(in: text, at: 8, length: 2),
              let hour = integer(in: text, at: 11, length: 2),
              let minute = integer(in: text, at: 14, length: 2),
              let second = integer(in: text, at: 17, length: 2),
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
            let sign = text.substring(
                with: NSRange(location: timezoneStart, length: 1)
            )
            guard let offsetHour = integer(
                in: text,
                at: timezoneStart + 1,
                length: 2
            ),
            let offsetMinute = integer(
                in: text,
                at: timezoneStart + 4,
                length: 2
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

    private static func integer(
        in text: NSString,
        at location: Int,
        length: Int
    ) -> Int? {
        Int(text.substring(with: NSRange(location: location, length: length)))
    }
}

/// Stateful, bounded incremental line reader. It reads only complete JSONL
/// records and survives partial writes, truncation and inode replacement.
struct GrokIncrementalLineReader {
    private struct FileIdentity: Equatable {
        let device: UInt64
        let inode: UInt64
    }

    let fileURL: URL
    let skipExistingOnFirstPoll: Bool
    let maximumLineBytes: Int
    let maximumReadBytesPerPoll: Int
    let initialTailBytes: Int?

    private var identity: FileIdentity?
    private var offset: UInt64 = 0
    private var partial = Data()
    private var droppingOversizedLine = false
    private var hasPolled = false

    init(
        fileURL: URL,
        skipExistingOnFirstPoll: Bool = true,
        maximumLineBytes: Int = 1_048_576,
        maximumReadBytesPerPoll: Int = 1_048_576,
        initialTailBytes: Int? = nil
    ) {
        self.fileURL = fileURL
        self.skipExistingOnFirstPoll = skipExistingOnFirstPoll
        self.maximumLineBytes = max(1_024, maximumLineBytes)
        self.maximumReadBytesPerPoll = max(1, maximumReadBytesPerPoll)
        self.initialTailBytes = initialTailBytes.map { max(1, $0) }
    }

    mutating func readAvailableLines() throws -> [Data] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            identity = nil
            offset = 0
            partial.removeAll(keepingCapacity: true)
            droppingOversizedLine = false
            hasPolled = true
            return []
        }

        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var status = stat()
        guard Darwin.fstat(handle.fileDescriptor, &status) == 0 else {
            throw POSIXError(.EIO)
        }
        let currentIdentity = FileIdentity(
            device: UInt64(status.st_dev),
            inode: UInt64(status.st_ino)
        )
        let currentSize = UInt64(max(0, status.st_size))

        if !hasPolled {
            identity = currentIdentity
            hasPolled = true
            if skipExistingOnFirstPoll {
                offset = currentSize
                return []
            }
            if let initialTailBytes,
               currentSize > UInt64(initialTailBytes) {
                offset = currentSize - UInt64(initialTailBytes)
                // The tail offset can land in the middle of a JSON record.
                // Drop that prefix through its newline before emitting data,
                // but preserve a record when the offset is exactly aligned
                // to the byte after a newline.
                try handle.seek(toOffset: offset - 1)
                let precedingByte = try handle.read(upToCount: 1)?.first
                droppingOversizedLine = precedingByte != 0x0A
            }
        } else if identity != currentIdentity || currentSize < offset {
            identity = currentIdentity
            offset = 0
            partial.removeAll(keepingCapacity: true)
            droppingOversizedLine = false
        } else if identity == nil {
            identity = currentIdentity
        }

        try handle.seek(toOffset: offset)
        var lines: [Data] = []
        var remainingReadBytes = maximumReadBytesPerPoll
        while remainingReadBytes > 0,
              let chunk = try handle.read(
                  upToCount: min(64 * 1_024, remainingReadBytes)
              ),
              !chunk.isEmpty {
            offset += UInt64(chunk.count)
            remainingReadBytes -= chunk.count
            consume(chunk, into: &lines)
        }
        return lines
    }

    private mutating func consume(_ data: Data, into lines: inout [Data]) {
        for byte in data {
            if byte == 0x0A {
                if droppingOversizedLine {
                    droppingOversizedLine = false
                    partial.removeAll(keepingCapacity: true)
                    continue
                }
                if partial.last == 0x0D {
                    partial.removeLast()
                }
                if !partial.isEmpty {
                    lines.append(partial)
                }
                partial.removeAll(keepingCapacity: true)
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
}

actor GrokHookEventListener {
    private var reader: GrokIncrementalLineReader
    private let homeGeneration: UUID
    private var listeningTask: Task<Void, Never>?

    init(eventURL: URL, homeGeneration: UUID, skipExisting: Bool = true) {
        self.reader = GrokIncrementalLineReader(
            fileURL: eventURL,
            skipExistingOnFirstPoll: skipExisting
        )
        self.homeGeneration = homeGeneration
    }

    func readAvailableEvents() throws -> [GrokHookEvent] {
        try reader.readAvailableLines().compactMap {
            GrokHookEventParser.parse($0, homeGeneration: homeGeneration)
        }
    }

    func start(
        pollInterval: Duration = .milliseconds(150),
        onEvent: @escaping @MainActor @Sendable (GrokHookEvent) -> Void
    ) {
        guard listeningTask == nil else { return }
        listeningTask = Task { [weak self] in
            while !Task.isCancelled {
                if let events = try? await self?.readAvailableEvents() {
                    for event in events {
                        await onEvent(event)
                    }
                }
                try? await Task.sleep(for: pollInterval)
            }
        }
    }

    func stop() {
        listeningTask?.cancel()
        listeningTask = nil
    }

    deinit {
        listeningTask?.cancel()
    }
}

actor GrokSessionUpdatesTailer {
    private static let maximumCompletionLineBytes = 8 * 1_024 * 1_024
    private static let minimumReplayTailBytes = maximumCompletionLineBytes + 1

    private var reader: GrokIncrementalLineReader
    private let home: GrokHomeSelection?
    private let homeGeneration: UUID
    private let replaySince: Date?

    init(
        updatesURL: URL,
        homeGeneration: UUID,
        home: GrokHomeSelection? = nil,
        skipExisting: Bool = true,
        replaySince: Date? = nil,
        replayTailBytes: Int = 1_048_576
    ) {
        self.reader = GrokIncrementalLineReader(
            fileURL: updatesURL,
            skipExistingOnFirstPoll: replaySince == nil && skipExisting,
            // TurnCompleted normally stays tiny, but its protocol-level
            // `agent_result` is not formally bounded. Allow a bounded larger
            // record without retaining an unbounded conversation payload.
            maximumLineBytes: Self.maximumCompletionLineBytes,
            // Starting inside an otherwise accepted completion record would
            // discard that entire terminal. Keep enough history for one
            // maximum-sized line plus its preceding newline boundary.
            initialTailBytes: replaySince == nil
                ? nil
                : max(replayTailBytes, Self.minimumReplayTailBytes)
        )
        self.home = home
        self.homeGeneration = homeGeneration
        self.replaySince = replaySince
    }

    func readAvailableCompletions() throws -> [GrokSessionUpdate] {
        if let home {
            try GrokHomeResolver.revalidate(home)
        }
        return try reader.readAvailableLines().compactMap {
            GrokSessionUpdateParser.parse($0, homeGeneration: homeGeneration)
        }.filter { update in
            guard let replaySince else { return true }
            guard let occurredAt = update.occurredAt else { return false }
            if update.occurredAtIsPrecise {
                return occurredAt >= replaySince
            }
            // Legacy envelopes may have only Grok's whole-second disk time.
            // Prompt-ID correlation rejects an older terminal from that second.
            return occurredAt.timeIntervalSince1970 >= floor(
                replaySince.timeIntervalSince1970
            )
        }
    }
}

enum GrokTurnPhase: Equatable, Sendable {
    case idle
    case busy
    case finishing
    case failed
}

enum GrokAttentionKind: Equatable, Sendable {
    case permissionPrompt
    case agentError
}

struct GrokLifecycleSnapshot: Equatable, Sendable {
    let sessionID: GrokExternalSessionID
    var activePromptID: GrokPromptID?
    var lastCompletedPromptID: GrokPromptID?
    var turnGeneration: UInt64
    var phase: GrokTurnPhase
    var attention: GrokAttentionKind?
}

struct GrokLifecycleTurnCompletion: Equatable, Sendable {
    let snapshot: GrokLifecycleSnapshot
    let promptID: GrokPromptID
    let turnGeneration: UInt64
}

enum GrokLifecycleEffect: Equatable, Sendable {
    case unchanged
    case changed(GrokLifecycleSnapshot)
    case turnCompleted(GrokLifecycleTurnCompletion)
    case cleared(GrokExternalSessionID)
}

/// Pure state reducer used by the pane registry integration. Hook `Stop` is
/// only a finishing signal; persisted `TurnCompleted` with the exact active
/// prompt ID is the sole path back to idle.
struct GrokLifecycleStore {
    private enum EventSource: Hashable {
        case hook
        case sessionUpdate
    }

    private struct SeenEventKey: Hashable {
        let source: EventSource
        let eventID: GrokEventID
    }

    private struct PendingTurn: Equatable {
        let generation: UInt64
        var promptID: GrokPromptID?
        let replayBoundary: Date?
    }

    private(set) var snapshots: [GrokExternalSessionID: GrokLifecycleSnapshot] = [:]
    private var pendingTurns: [GrokExternalSessionID: [PendingTurn]] = [:]
    private var seenEventIDs: [SeenEventKey] = []
    private var seenEventIDSet: Set<SeenEventKey> = []

    mutating func apply(_ event: GrokHookEvent) -> GrokLifecycleEffect {
        if let eventID = event.eventID, !remember(eventID, source: .hook) {
            return .unchanged
        }

        switch event.name {
        case .sessionStart:
            if let existing = snapshots[event.sessionID] {
                return .changed(existing)
            }
            return set(
                GrokLifecycleSnapshot(
                    sessionID: event.sessionID,
                    activePromptID: nil,
                    lastCompletedPromptID: nil,
                    turnGeneration: 0,
                    phase: .idle,
                    attention: nil
                )
            )

        case .userPromptSubmit:
            var snapshot = snapshots[event.sessionID] ?? initial(event.sessionID)
            snapshot.activePromptID = event.promptID
            snapshot.turnGeneration &+= 1
            snapshot.phase = .busy
            snapshot.attention = nil
            // Interrupted/refused/max-turns turns do not emit Stop. Their
            // hook payload commonly lacks a prompt ID, so retaining an older
            // unresolved nil entry would make every later completion bind one
            // generation behind. Explicit IDs remain safe exact matches.
            if var turns = pendingTurns[event.sessionID] {
                turns.removeAll { $0.promptID == nil }
                pendingTurns[event.sessionID] = turns.isEmpty ? nil : turns
            }
            pendingTurns[event.sessionID, default: []].append(
                PendingTurn(
                    generation: snapshot.turnGeneration,
                    promptID: event.promptID,
                    replayBoundary: event.replayBoundary
                )
            )
            return set(snapshot)

        case .stop:
            guard event.stopReason == "end_turn",
                  var snapshot = snapshots[event.sessionID],
                  bindPromptIfCompatible(
                      event.promptID,
                      toCurrentTurnIn: event.sessionID,
                      snapshot: &snapshot
                  )
            else { return .unchanged }
            snapshot.phase = .finishing
            // Permission/error attention belongs to the blocking phase. A
            // successful Stop authorizes completion OSC to become wording for
            // this turn instead of falling through as a second notification.
            snapshot.attention = nil
            return set(snapshot)

        case .stopFailure:
            guard var snapshot = snapshots[event.sessionID],
                  bindPromptIfCompatible(
                      event.promptID,
                      toCurrentTurnIn: event.sessionID,
                      snapshot: &snapshot
                  )
            else { return .unchanged }
            removePendingTurn(
                generation: snapshot.turnGeneration,
                from: event.sessionID
            )
            snapshot.activePromptID = nil
            snapshot.phase = .failed
            snapshot.attention = .agentError
            return set(snapshot)

        case .notification:
            guard var snapshot = snapshots[event.sessionID] else { return .unchanged }
            switch event.notificationType {
            case "permission_prompt":
                snapshot.attention = .permissionPrompt
            case "agent_error":
                snapshot.attention = .agentError
            default:
                return .unchanged
            }
            return set(snapshot)

        case .sessionEnd:
            guard snapshots.removeValue(forKey: event.sessionID) != nil else {
                return .unchanged
            }
            pendingTurns.removeValue(forKey: event.sessionID)
            return .cleared(event.sessionID)
        }
    }

    mutating func apply(_ update: GrokSessionUpdate) -> GrokLifecycleEffect {
        if let eventID = update.eventID, !remember(eventID, source: .sessionUpdate) {
            return .unchanged
        }
        guard var turns = pendingTurns[update.sessionID],
              let completedIndex = turns.firstIndex(where: {
                  $0.promptID == update.promptID
              }) ?? turns.firstIndex(where: { turn in
                  guard turn.promptID == nil else { return false }
                  guard let boundary = turn.replayBoundary else { return true }
                  guard let occurredAt = update.occurredAt else { return false }
                  if update.occurredAtIsPrecise {
                      return occurredAt >= boundary
                  }
                  return occurredAt.timeIntervalSince1970 >= floor(
                      boundary.timeIntervalSince1970
                  )
              })
        else { return .unchanged }

        var completedTurn = turns.remove(at: completedIndex)
        completedTurn.promptID = update.promptID
        if turns.isEmpty {
            pendingTurns.removeValue(forKey: update.sessionID)
        } else {
            pendingTurns[update.sessionID] = turns
        }

        guard var snapshot = snapshots[update.sessionID],
              completedTurn.generation == snapshot.turnGeneration
        else {
            // A delayed completion is consumed from the FIFO but cannot idle
            // the newer generation currently shown in the pane.
            return .unchanged
        }
        snapshot.lastCompletedPromptID = update.promptID
        snapshot.activePromptID = nil
        snapshot.phase = .idle
        if update.stopReason == "end_turn" {
            // Defensive counterpart to Stop: a durable terminal can be
            // observed first after replay or scheduling delay.
            snapshot.attention = nil
        }
        snapshots[snapshot.sessionID] = snapshot
        return .turnCompleted(
            GrokLifecycleTurnCompletion(
                snapshot: snapshot,
                promptID: update.promptID,
                turnGeneration: completedTurn.generation
            )
        )
    }

    mutating func clearAttention(for sessionID: GrokExternalSessionID) -> GrokLifecycleEffect {
        guard var snapshot = snapshots[sessionID], snapshot.attention != nil else {
            return .unchanged
        }
        snapshot.attention = nil
        return set(snapshot)
    }

    mutating func removeSession(_ sessionID: GrokExternalSessionID) {
        snapshots.removeValue(forKey: sessionID)
        pendingTurns.removeValue(forKey: sessionID)
    }

    private func initial(_ sessionID: GrokExternalSessionID) -> GrokLifecycleSnapshot {
        GrokLifecycleSnapshot(
            sessionID: sessionID,
            activePromptID: nil,
            lastCompletedPromptID: nil,
            turnGeneration: 0,
            phase: .idle,
            attention: nil
        )
    }

    private mutating func set(_ snapshot: GrokLifecycleSnapshot) -> GrokLifecycleEffect {
        snapshots[snapshot.sessionID] = snapshot
        return .changed(snapshot)
    }

    private mutating func bindPromptIfCompatible(
        _ promptID: GrokPromptID?,
        toCurrentTurnIn sessionID: GrokExternalSessionID,
        snapshot: inout GrokLifecycleSnapshot
    ) -> Bool {
        guard var turns = pendingTurns[sessionID],
              let currentIndex = turns.firstIndex(where: {
                  $0.generation == snapshot.turnGeneration
              })
        else { return false }

        if let promptID {
            if let existing = turns[currentIndex].promptID, existing != promptID {
                return false
            }
            turns[currentIndex].promptID = promptID
            snapshot.activePromptID = promptID
            pendingTurns[sessionID] = turns
        }
        return true
    }

    private mutating func removePendingTurn(
        generation: UInt64,
        from sessionID: GrokExternalSessionID
    ) {
        guard var turns = pendingTurns[sessionID],
              let index = turns.firstIndex(where: { $0.generation == generation })
        else { return }
        turns.remove(at: index)
        if turns.isEmpty {
            pendingTurns.removeValue(forKey: sessionID)
        } else {
            pendingTurns[sessionID] = turns
        }
    }

    private mutating func remember(
        _ eventID: GrokEventID,
        source: EventSource
    ) -> Bool {
        let key = SeenEventKey(source: source, eventID: eventID)
        guard seenEventIDSet.insert(key).inserted else { return false }
        seenEventIDs.append(key)
        if seenEventIDs.count > 256 {
            let evicted = seenEventIDs.removeFirst()
            seenEventIDSet.remove(evicted)
        }
        return true
    }
}

struct GrokCompletionCorrelationKey: Hashable, Sendable {
    let paneID: UUID
    let sessionID: GrokExternalSessionID
    let promptID: GrokPromptID
    let turnGeneration: UInt64
}

struct GrokOSCCompletionCandidate: Equatable, Sendable {
    let title: String
    let body: String
}

enum GrokCompletionCoordinationEffect: Equatable, Sendable {
    case none
    case scheduleFallback(key: GrokCompletionCorrelationKey, deadline: Date)
    case cancelFallback(key: GrokCompletionCorrelationKey)
    case cancelFallbackAndEmitNative(
        key: GrokCompletionCorrelationKey,
        candidate: GrokOSCCompletionCandidate
    )
    case emitFallback(key: GrokCompletionCorrelationKey)
}

/// Coordinates the two completion observations without treating the grace as
/// an idle threshold or a five-second debounce.
///
/// OSC is only a wording candidate while the turn is busy/finishing. The
/// durable `TurnCompleted` record authorizes the semantic completion. If OSC
/// has not arrived yet, callers schedule one 350 ms fallback; OSC within that
/// narrow grace cancels it and supplies the native wording.
struct GrokCompletionCoordinator {
    private enum Phase {
        case active(candidate: GrokOSCCompletionCandidate?)
        case waitingForOSC(deadline: Date)
        case emitted
    }

    private struct Entry {
        let key: GrokCompletionCorrelationKey
        var phase: Phase
    }

    let nativeWordingGrace: TimeInterval
    private var entriesByPaneID: [UUID: Entry] = [:]

    init(nativeWordingGrace: TimeInterval = 0.35) {
        self.nativeWordingGrace = nativeWordingGrace
    }

    mutating func beginTurn(
        _ key: GrokCompletionCorrelationKey
    ) -> GrokCompletionCoordinationEffect {
        let previous = entriesByPaneID.updateValue(
            Entry(key: key, phase: .active(candidate: nil)),
            forKey: key.paneID
        )
        guard let previous else { return .none }
        if case .waitingForOSC = previous.phase {
            return .cancelFallback(key: previous.key)
        }
        return .none
    }

    mutating func observeOSCCompletion(
        _ candidate: GrokOSCCompletionCandidate,
        for key: GrokCompletionCorrelationKey,
        phase turnPhase: GrokTurnPhase,
        observedAt: Date
    ) -> GrokCompletionCoordinationEffect {
        guard turnPhase == .busy || turnPhase == .finishing,
              var entry = entriesByPaneID[key.paneID],
              entry.key == key
        else { return .none }

        switch entry.phase {
        case .active:
            entry.phase = .active(candidate: candidate)
            entriesByPaneID[key.paneID] = entry
            return .none
        case .waitingForOSC(let deadline):
            guard observedAt <= deadline else { return .none }
            entry.phase = .emitted
            entriesByPaneID[key.paneID] = entry
            return .cancelFallbackAndEmitNative(key: key, candidate: candidate)
        case .emitted:
            return .none
        }
    }

    mutating func observeDurableTurnCompleted(
        for key: GrokCompletionCorrelationKey,
        observedAt: Date
    ) -> GrokCompletionCoordinationEffect {
        guard var entry = entriesByPaneID[key.paneID], entry.key == key else {
            return .none
        }
        switch entry.phase {
        case .active(let candidate):
            if let candidate {
                entry.phase = .emitted
                entriesByPaneID[key.paneID] = entry
                return .cancelFallbackAndEmitNative(key: key, candidate: candidate)
            }
            let deadline = observedAt.addingTimeInterval(nativeWordingGrace)
            entry.phase = .waitingForOSC(deadline: deadline)
            entriesByPaneID[key.paneID] = entry
            return .scheduleFallback(key: key, deadline: deadline)
        case .waitingForOSC, .emitted:
            return .none
        }
    }

    mutating func fallbackDeadlineReached(
        for key: GrokCompletionCorrelationKey,
        at now: Date
    ) -> GrokCompletionCoordinationEffect {
        guard var entry = entriesByPaneID[key.paneID],
              entry.key == key,
              case .waitingForOSC(let deadline) = entry.phase,
              now >= deadline
        else { return .none }
        entry.phase = .emitted
        entriesByPaneID[key.paneID] = entry
        return .emitFallback(key: key)
    }

    mutating func cancelPane(_ paneID: UUID) -> GrokCompletionCoordinationEffect {
        guard let entry = entriesByPaneID.removeValue(forKey: paneID) else {
            return .none
        }
        if case .waitingForOSC = entry.phase {
            return .cancelFallback(key: entry.key)
        }
        return .none
    }

    mutating func cancelSession(
        _ sessionID: GrokExternalSessionID
    ) -> [GrokCompletionCoordinationEffect] {
        let paneIDs = entriesByPaneID.values
            .filter { $0.key.sessionID == sessionID }
            .map(\.key.paneID)
        return paneIDs.map { cancelPane($0) }.filter { $0 != .none }
    }
}
