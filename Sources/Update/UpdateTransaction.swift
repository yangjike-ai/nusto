import Foundation

enum UpdateTransactionPhase: String, Codable, CaseIterable, Sendable {
    case downloading
    case verifying
    case staging
    case ready
    case installing
    case failed
}

struct UpdateTransactionManifest: Codable, Equatable, Sendable {
    let transactionID: UUID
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
}
