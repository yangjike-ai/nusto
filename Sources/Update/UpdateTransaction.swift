import Foundation

struct UpdateFilesystemIdentity: Codable, Equatable, Sendable {
    let device: UInt64
    let inode: UInt64
}

enum UpdateArtifactQuarantineRecordError: Error {
    case invalidRelativeComponent(String)
}

enum UpdateRetiredLockRecordError: Error {
    case invalidRelativeComponent(String)
}

struct UpdateRetiredLockRecord: Codable, Equatable, Sendable {
    let relativeName: String
    let device: UInt64
    let inode: UInt64

    init(relativeName: String, device: UInt64, inode: UInt64) throws {
        let prefix = ".transaction-candidate-"
        let uuidComponent = String(relativeName.dropFirst(prefix.count))
        guard relativeName.hasPrefix(prefix),
              UUID(uuidString: uuidComponent)?.uuidString == uuidComponent else {
            throw UpdateRetiredLockRecordError.invalidRelativeComponent(relativeName)
        }
        self.relativeName = relativeName
        self.device = device
        self.inode = inode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let relativeName = try container.decode(String.self, forKey: .relativeName)
        do {
            try self.init(
                relativeName: relativeName,
                device: try container.decode(UInt64.self, forKey: .device),
                inode: try container.decode(UInt64.self, forKey: .inode)
            )
        } catch {
            throw DecodingError.dataCorruptedError(
                forKey: .relativeName,
                in: container,
                debugDescription: "Retired lock names must be canonical candidate components."
            )
        }
    }
}

struct UpdateGateIdentity: Codable, Equatable, Sendable {
    let device: UInt64
    let inode: UInt64
}

enum UpdatePendingCandidateRecordError: Error {
    case invalidRelativeComponent(String)
    case invalidState
}

struct UpdatePendingCandidateRecord: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case intent
        case owned
    }

    let candidateRelativeName: String
    let state: State
    let device: UInt64?
    let inode: UInt64?

    init(intent candidateRelativeName: String) throws {
        try self.init(
            candidateRelativeName: candidateRelativeName,
            state: .intent,
            device: nil,
            inode: nil
        )
    }

    init(owned candidateRelativeName: String, device: UInt64, inode: UInt64) throws {
        try self.init(
            candidateRelativeName: candidateRelativeName,
            state: .owned,
            device: device,
            inode: inode
        )
    }

    private init(
        candidateRelativeName: String,
        state: State,
        device: UInt64?,
        inode: UInt64?
    ) throws {
        let prefix = ".transaction-candidate-"
        let uuidComponent = String(candidateRelativeName.dropFirst(prefix.count))
        guard candidateRelativeName.hasPrefix(prefix),
              UUID(uuidString: uuidComponent)?.uuidString == uuidComponent else {
            throw UpdatePendingCandidateRecordError.invalidRelativeComponent(
                candidateRelativeName
            )
        }
        guard (state == .intent && device == nil && inode == nil)
                || (state == .owned && device != nil && inode != nil) else {
            throw UpdatePendingCandidateRecordError.invalidState
        }
        self.candidateRelativeName = candidateRelativeName
        self.state = state
        self.device = device
        self.inode = inode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        do {
            try self.init(
                candidateRelativeName: try container.decode(
                    String.self,
                    forKey: .candidateRelativeName
                ),
                state: try container.decode(State.self, forKey: .state),
                device: try container.decodeIfPresent(UInt64.self, forKey: .device),
                inode: try container.decodeIfPresent(UInt64.self, forKey: .inode)
            )
        } catch {
            throw DecodingError.dataCorruptedError(
                forKey: .candidateRelativeName,
                in: container,
                debugDescription: "Candidate journal records must use a strict name and complete state."
            )
        }
    }
}

enum UpdateLockRetirementRecordError: Error {
    case invalidRelativeComponent(String)
    case invalidIdentity
}

struct UpdateLockRetirementRecord: Codable, Equatable, Sendable {
    let sourceRelativeName: String
    let destinationRelativeName: String
    let device: UInt64
    let inode: UInt64
    let transactionID: UUID
    let token: UUID

    init(
        destinationRelativeName: String,
        device: UInt64,
        inode: UInt64,
        transactionID: UUID,
        token: UUID
    ) throws {
        let prefix = ".transaction-retired-"
        let uuidComponent = String(destinationRelativeName.dropFirst(prefix.count))
        guard destinationRelativeName.hasPrefix(prefix),
              UUID(uuidString: uuidComponent)?.uuidString == uuidComponent else {
            throw UpdateLockRetirementRecordError.invalidRelativeComponent(
                destinationRelativeName
            )
        }
        guard device != 0, inode != 0 else {
            throw UpdateLockRetirementRecordError.invalidIdentity
        }
        sourceRelativeName = ".transaction-lock"
        self.destinationRelativeName = destinationRelativeName
        self.device = device
        self.inode = inode
        self.transactionID = transactionID
        self.token = token
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let source = try container.decode(String.self, forKey: .sourceRelativeName)
        guard source == ".transaction-lock" else {
            throw DecodingError.dataCorruptedError(
                forKey: .sourceRelativeName,
                in: container,
                debugDescription: "Lock retirement source must be canonical."
            )
        }
        do {
            try self.init(
                destinationRelativeName: try container.decode(
                    String.self,
                    forKey: .destinationRelativeName
                ),
                device: try container.decode(UInt64.self, forKey: .device),
                inode: try container.decode(UInt64.self, forKey: .inode),
                transactionID: try container.decode(UUID.self, forKey: .transactionID),
                token: try container.decode(UUID.self, forKey: .token)
            )
        } catch {
            throw DecodingError.dataCorruptedError(
                forKey: .destinationRelativeName,
                in: container,
                debugDescription: "Lock retirement record is invalid."
            )
        }
    }
}

struct UpdateCandidateJournal: Codable, Equatable, Sendable {
    let records: [UpdatePendingCandidateRecord]
    let lockRetirementRecords: [UpdateLockRetirementRecord]

    init(
        records: [UpdatePendingCandidateRecord],
        lockRetirementRecords: [UpdateLockRetirementRecord] = []
    ) {
        self.records = records
        self.lockRetirementRecords = lockRetirementRecords
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        records = try container.decode([UpdatePendingCandidateRecord].self, forKey: .records)
        lockRetirementRecords = try container.decodeIfPresent(
            [UpdateLockRetirementRecord].self,
            forKey: .lockRetirementRecords
        ) ?? []
    }
}

struct UpdateArtifactQuarantineRecord: Codable, Equatable, Sendable {
    let originalRelativeName: String
    let quarantineRelativeName: String
    let device: UInt64
    let inode: UInt64

    init(
        originalRelativeName: String,
        quarantineRelativeName: String,
        device: UInt64,
        inode: UInt64
    ) throws {
        guard Self.isCanonicalUUIDComponent(originalRelativeName) else {
            throw UpdateArtifactQuarantineRecordError.invalidRelativeComponent(
                originalRelativeName
            )
        }
        guard Self.isCanonicalUUIDComponent(quarantineRelativeName) else {
            throw UpdateArtifactQuarantineRecordError.invalidRelativeComponent(
                quarantineRelativeName
            )
        }
        self.originalRelativeName = originalRelativeName
        self.quarantineRelativeName = quarantineRelativeName
        self.device = device
        self.inode = inode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let original = try container.decode(String.self, forKey: .originalRelativeName)
        let quarantine = try container.decode(String.self, forKey: .quarantineRelativeName)
        let device = try container.decode(UInt64.self, forKey: .device)
        let inode = try container.decode(UInt64.self, forKey: .inode)
        do {
            try self.init(
                originalRelativeName: original,
                quarantineRelativeName: quarantine,
                device: device,
                inode: inode
            )
        } catch {
            throw DecodingError.dataCorruptedError(
                forKey: .quarantineRelativeName,
                in: container,
                debugDescription: "Quarantine paths must be canonical UUID components."
            )
        }
    }

    private static func isCanonicalUUIDComponent(_ value: String) -> Bool {
        UUID(uuidString: value)?.uuidString == value
    }
}

enum UpdateTransactionPhase: String, Codable, CaseIterable, Sendable {
    case downloading
    case verifying
    case staging
    case ready
    case installing
    case failed
    case finished
}

struct UpdateTransactionManifest: Codable, Equatable, Sendable {
    let transactionID: UUID
    var leaseGeneration: UUID
    var gateIdentity: UpdateGateIdentity?
    var owner: UpdateProcessIdentity
    let targetVersion: String
    let expectedSHA256: String
    var phase: UpdateTransactionPhase
    let downloadRoot: URL
    let archiveURL: URL
    let stagingRoot: URL
    let installerScriptURL: URL
    let startedAt: Date
    var updatedAt: Date
    var installHandoffToken: UUID?
    var transactionRootIdentity: UpdateFilesystemIdentity?
    var stagingRootIdentity: UpdateFilesystemIdentity?
    var stagedAppIdentity: UpdateFilesystemIdentity?
    var installOriginalAppIdentity: UpdateFilesystemIdentity?
    var installHealthConfirmed: Bool
    var installerScriptIdentity: UpdateFilesystemIdentity?
    var installUpdatesRootIdentity: UpdateFilesystemIdentity?
    var installCanonicalLockIdentity: UpdateFilesystemIdentity?
    var installLockRetirementDestination: String?
    var hasCarriedQuarantineRecords: Bool
    var quarantineRecords: [UpdateArtifactQuarantineRecord]
    var retiredLockRecords: [UpdateRetiredLockRecord]

    init(
        transactionID: UUID,
        leaseGeneration: UUID? = nil,
        gateIdentity: UpdateGateIdentity? = nil,
        owner: UpdateProcessIdentity,
        targetVersion: String,
        expectedSHA256: String,
        phase: UpdateTransactionPhase,
        downloadRoot: URL,
        archiveURL: URL,
        stagingRoot: URL,
        installerScriptURL: URL,
        startedAt: Date,
        updatedAt: Date,
        installHandoffToken: UUID? = nil,
        transactionRootIdentity: UpdateFilesystemIdentity? = nil,
        stagingRootIdentity: UpdateFilesystemIdentity? = nil,
        stagedAppIdentity: UpdateFilesystemIdentity? = nil,
        installOriginalAppIdentity: UpdateFilesystemIdentity? = nil,
        installHealthConfirmed: Bool = false,
        installerScriptIdentity: UpdateFilesystemIdentity? = nil,
        installUpdatesRootIdentity: UpdateFilesystemIdentity? = nil,
        installCanonicalLockIdentity: UpdateFilesystemIdentity? = nil,
        installLockRetirementDestination: String? = nil,
        hasCarriedQuarantineRecords: Bool = false,
        quarantineRecords: [UpdateArtifactQuarantineRecord] = [],
        retiredLockRecords: [UpdateRetiredLockRecord] = []
    ) {
        self.transactionID = transactionID
        self.leaseGeneration = leaseGeneration ?? transactionID
        self.gateIdentity = gateIdentity
        self.owner = owner
        self.targetVersion = targetVersion
        self.expectedSHA256 = expectedSHA256
        self.phase = phase
        self.downloadRoot = downloadRoot
        self.archiveURL = archiveURL
        self.stagingRoot = stagingRoot
        self.installerScriptURL = installerScriptURL
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.installHandoffToken = installHandoffToken
        self.transactionRootIdentity = transactionRootIdentity
        self.stagingRootIdentity = stagingRootIdentity
        self.stagedAppIdentity = stagedAppIdentity
        self.installOriginalAppIdentity = installOriginalAppIdentity
        self.installHealthConfirmed = installHealthConfirmed
        self.installerScriptIdentity = installerScriptIdentity
        self.installUpdatesRootIdentity = installUpdatesRootIdentity
        self.installCanonicalLockIdentity = installCanonicalLockIdentity
        self.installLockRetirementDestination = installLockRetirementDestination
        self.hasCarriedQuarantineRecords = hasCarriedQuarantineRecords
        self.quarantineRecords = quarantineRecords
        self.retiredLockRecords = retiredLockRecords
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        transactionID = try container.decode(UUID.self, forKey: .transactionID)
        leaseGeneration = try container.decodeIfPresent(
            UUID.self,
            forKey: .leaseGeneration
        ) ?? transactionID
        gateIdentity = try container.decodeIfPresent(
            UpdateGateIdentity.self,
            forKey: .gateIdentity
        )
        owner = try container.decode(UpdateProcessIdentity.self, forKey: .owner)
        targetVersion = try container.decode(String.self, forKey: .targetVersion)
        expectedSHA256 = try container.decode(String.self, forKey: .expectedSHA256)
        phase = try container.decode(UpdateTransactionPhase.self, forKey: .phase)
        downloadRoot = try container.decode(URL.self, forKey: .downloadRoot)
        archiveURL = try container.decode(URL.self, forKey: .archiveURL)
        stagingRoot = try container.decode(URL.self, forKey: .stagingRoot)
        installerScriptURL = try container.decode(URL.self, forKey: .installerScriptURL)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        installHandoffToken = try container.decodeIfPresent(UUID.self, forKey: .installHandoffToken)
        transactionRootIdentity = try container.decodeIfPresent(
            UpdateFilesystemIdentity.self,
            forKey: .transactionRootIdentity
        )
        stagingRootIdentity = try container.decodeIfPresent(
            UpdateFilesystemIdentity.self,
            forKey: .stagingRootIdentity
        )
        stagedAppIdentity = try container.decodeIfPresent(
            UpdateFilesystemIdentity.self,
            forKey: .stagedAppIdentity
        )
        installOriginalAppIdentity = try container.decodeIfPresent(
            UpdateFilesystemIdentity.self,
            forKey: .installOriginalAppIdentity
        )
        installHealthConfirmed = try container.decodeIfPresent(
            Bool.self,
            forKey: .installHealthConfirmed
        ) ?? false
        installerScriptIdentity = try container.decodeIfPresent(
            UpdateFilesystemIdentity.self,
            forKey: .installerScriptIdentity
        )
        installUpdatesRootIdentity = try container.decodeIfPresent(
            UpdateFilesystemIdentity.self,
            forKey: .installUpdatesRootIdentity
        )
        installCanonicalLockIdentity = try container.decodeIfPresent(
            UpdateFilesystemIdentity.self,
            forKey: .installCanonicalLockIdentity
        )
        installLockRetirementDestination = try container.decodeIfPresent(
            String.self,
            forKey: .installLockRetirementDestination
        )
        hasCarriedQuarantineRecords = try container.decodeIfPresent(
            Bool.self,
            forKey: .hasCarriedQuarantineRecords
        ) ?? false
        quarantineRecords = try container.decodeIfPresent(
            [UpdateArtifactQuarantineRecord].self,
            forKey: .quarantineRecords
        ) ?? []
        retiredLockRecords = try container.decodeIfPresent(
            [UpdateRetiredLockRecord].self,
            forKey: .retiredLockRecords
        ) ?? []
    }
}
