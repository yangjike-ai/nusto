import Foundation

struct InstallationIdentityRecord: Codable, Equatable {
    let installationId: String
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case installationId = "installation_id"
        case createdAt = "created_at"
    }

    init(installationId: String, createdAt: Date) {
        self.installationId = installationId
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.installationId = try container.decode(String.self, forKey: .installationId)

        if let date = try? container.decode(Date.self, forKey: .createdAt) {
            self.createdAt = date
        } else {
            let rawDate = try container.decode(String.self, forKey: .createdAt)
            guard let date = ISO8601DateFormatter().date(from: rawDate) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .createdAt,
                    in: container,
                    debugDescription: "Expected ISO8601 date string."
                )
            }
            self.createdAt = date
        }
    }
}

struct InstallationIdentityStore {
    private static let lock = NSLock()

    private let fileURL: URL
    private let dateProvider: () -> Date
    private let idProvider: () -> String

    init(
        directory: URL = InstallationIdentityStore.defaultDirectory(),
        dateProvider: @escaping () -> Date = Date.init,
        idProvider: @escaping () -> String = { "inst_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())" }
    ) {
        self.fileURL = directory.appendingPathComponent("installation.json")
        self.dateProvider = dateProvider
        self.idProvider = idProvider
    }

    func getOrCreateInstallationID() throws -> String {
        Self.lock.lock()
        defer { Self.lock.unlock() }

        if let data = try? Data(contentsOf: fileURL),
           let record = try? JSONDecoder.installationIdentity.decode(InstallationIdentityRecord.self, from: data),
           !record.installationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return record.installationId
        }

        let record = InstallationIdentityRecord(installationId: idProvider(), createdAt: dateProvider())
        try save(record)
        return record.installationId
    }

    private func save(_ record: InstallationIdentityRecord) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder.installationIdentity
        let data = try encoder.encode(record)
        try data.write(to: fileURL, options: .atomic)
    }

    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Nusto", isDirectory: true)
    }
}

private extension JSONEncoder {
    static var installationIdentity: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var installationIdentity: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
