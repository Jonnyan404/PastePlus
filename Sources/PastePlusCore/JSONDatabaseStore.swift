import Foundation

private enum JSONDatabaseStoreError: LocalizedError {
    case cannotPreserveCorruptDatabase

    var errorDescription: String? {
        switch self {
        case .cannotPreserveCorruptDatabase:
            return L("无法隔离损坏的数据库文件，已取消保存以避免覆盖原始数据。", "Could not quarantine the corrupted database file. Save was cancelled to avoid overwriting original data.")
        }
    }
}

public enum PersistenceLoadState: Equatable {
    case missing
    case loaded
    case recoveredFromBackup
    case corrupt(String)
}

public struct PersistenceLoadResult {
    public let database: PersistentDatabase?
    public let state: PersistenceLoadState
}

public final class JSONDatabaseStore {
    private struct FileIdentity: Equatable {
        let size: UInt64
        let modificationDate: Date?
        let fileNumber: UInt64?
    }

    public let databaseURL: URL
    public var backupURL: URL { databaseURL.appendingPathExtension("bak") }
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var knownValidMainIdentity: FileIdentity?

    public init(databaseURL: URL) {
        self.databaseURL = databaseURL
        encoder = JSONEncoder()
        // Compact JSON materially reduces peak encode buffers for large text histories.
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    public func load() throws -> PersistentDatabase {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            knownValidMainIdentity = nil
            return PersistentDatabase()
        }
        let data = try Data(contentsOf: databaseURL, options: [.mappedIfSafe])
        let database = try decoder.decode(PersistentDatabase.self, from: data)
        knownValidMainIdentity = fileIdentity(at: databaseURL)
        return database
    }

    public func loadRecoveringFromBackup() -> PersistenceLoadResult {
        knownValidMainIdentity = nil
        let fileManager = FileManager.default
        let folder = databaseURL.deletingLastPathComponent()
        if fileManager.fileExists(atPath: folder.path) {
            try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        let mainExists = fileManager.fileExists(atPath: databaseURL.path)
        let backupExists = fileManager.fileExists(atPath: backupURL.path)
        guard mainExists || backupExists else {
            return PersistenceLoadResult(database: PersistentDatabase(), state: .missing)
        }

        if mainExists {
            do {
                let data = try Data(contentsOf: databaseURL, options: [.mappedIfSafe])
                let database = try decoder.decode(PersistentDatabase.self, from: data)
                knownValidMainIdentity = fileIdentity(at: databaseURL)
                try? setOwnerOnlyPermissions(at: databaseURL, preservingOwnerReadOnly: true)
                if backupExists {
                    try? setOwnerOnlyPermissions(at: backupURL, preservingOwnerReadOnly: true)
                }
                return PersistenceLoadResult(database: database, state: .loaded)
            } catch {
                let mainError = error
                knownValidMainIdentity = nil
                if let backup = try? decodeDatabase(at: backupURL) {
                    try? setOwnerOnlyPermissions(at: backupURL, preservingOwnerReadOnly: true)
                    if quarantineCorruptMainFile() {
                        return PersistenceLoadResult(database: backup, state: .recoveredFromBackup)
                    }
                    return PersistenceLoadResult(
                        database: backup,
                        state: .corrupt(L("主数据库损坏且无法隔离原文件：\(mainError.localizedDescription)", "Primary database is corrupted and could not be quarantined: \(mainError.localizedDescription)"))
                    )
                }
                return PersistenceLoadResult(
                    database: nil,
                    state: .corrupt(mainError.localizedDescription)
                )
            }
        }

        do {
            let database = try decodeDatabase(at: backupURL)
            try? setOwnerOnlyPermissions(at: backupURL, preservingOwnerReadOnly: true)
            return PersistenceLoadResult(
                database: database,
                state: .recoveredFromBackup
            )
        } catch {
            return PersistenceLoadResult(database: nil, state: .corrupt(error.localizedDescription))
        }
    }

    public func save(_ database: PersistentDatabase) throws {
        let folder = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: folder.path
        )
        let data = try encoder.encode(database)

        var hasUsableBackup = false
        if FileManager.default.fileExists(atPath: databaseURL.path) {
            // Validate the current main file before touching it.  A database can be edited or
            // truncated while the app is running; silently replacing it would destroy the only
            // recoverable copy.  Decode failures are quarantined, while I/O and future-schema
            // failures abort the save and leave the original path untouched.
            let currentData = try Data(contentsOf: databaseURL, options: [.mappedIfSafe])
            let currentIdentity = fileIdentity(at: databaseURL)
            let mainIsKnownValid = currentIdentity != nil
                && currentIdentity == knownValidMainIdentity
            if !mainIsKnownValid {
                do {
                    _ = try decoder.decode(PersistentDatabase.self, from: currentData)
                } catch let error as PersistentDatabaseError {
                    throw error
                } catch {
                    guard quarantineCorruptMainFile() else {
                        throw JSONDatabaseStoreError.cannotPreserveCorruptDatabase
                    }
                }
            }

            if FileManager.default.fileExists(atPath: databaseURL.path) {
                try currentData.write(to: backupURL, options: [.atomic])
                try setOwnerOnlyPermissions(at: backupURL)
                hasUsableBackup = true
            }
        }

        if !hasUsableBackup, FileManager.default.fileExists(atPath: backupURL.path) {
            do {
                _ = try decodeDatabase(at: backupURL)
                hasUsableBackup = true
                try setOwnerOnlyPermissions(at: backupURL)
            } catch {
                // Never replace a damaged or newer backup: it may still be manually recoverable.
                throw error
            }
        }
        if !hasUsableBackup {
            try data.write(to: backupURL, options: [.atomic])
            try setOwnerOnlyPermissions(at: backupURL)
        }
        try data.write(to: databaseURL, options: [.atomic])
        try setOwnerOnlyPermissions(at: databaseURL)
        knownValidMainIdentity = fileIdentity(at: databaseURL)
    }

    private func decodeDatabase(at url: URL) throws -> PersistentDatabase {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        return try decoder.decode(PersistentDatabase.self, from: data)
    }

    @discardableResult
    private func quarantineCorruptMainFile() -> Bool {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return true }
        let stamp = Int(Date().timeIntervalSince1970 * 1_000)
        let quarantineURL = databaseURL.deletingPathExtension()
            .appendingPathExtension("\(stamp)-\(UUID().uuidString).corrupt.json")
        do {
            try FileManager.default.moveItem(at: databaseURL, to: quarantineURL)
            knownValidMainIdentity = nil
            try? setOwnerOnlyPermissions(at: quarantineURL)
            return true
        } catch {
            return false
        }
    }

    private func setOwnerOnlyPermissions(
        at url: URL,
        preservingOwnerReadOnly: Bool = false
    ) throws {
        let permissions: Int
        if preservingOwnerReadOnly,
           let current = try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber,
           current.intValue & 0o200 == 0 {
            permissions = 0o400
        } else {
            permissions = 0o600
        }
        try FileManager.default.setAttributes(
            [.posixPermissions: permissions],
            ofItemAtPath: url.path
        )
    }

    private func fileIdentity(at url: URL) -> FileIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return nil }
        return FileIdentity(
            size: size.uint64Value,
            modificationDate: attributes[.modificationDate] as? Date,
            fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        )
    }
}
