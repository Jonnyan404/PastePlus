import Foundation

/// Rewrites absolute paths stored under the pre-rebrand Application Support folder.
///
/// Folder migration moves `~/Library/Application Support/ClipboardTodoMac` → `PastePlus`,
/// but `imagePath` values were saved as absolute paths and still point at the old folder
/// until rewritten.
public enum SupportPathMigration {
    public static let legacySupportFolderName = "ClipboardTodoMac"
    public static let modernSupportFolderName = "PastePlus"

    /// Rewrites a single absolute path when it still references the legacy support folder.
    public static func rewriteAbsolutePath(_ path: String) -> String {
        let legacyMarker = "/Application Support/\(legacySupportFolderName)/"
        let modernMarker = "/Application Support/\(modernSupportFolderName)/"
        guard path.contains(legacyMarker) else {
            return path
        }
        return path.replacingOccurrences(of: legacyMarker, with: modernMarker)
    }

    /// Mutates stored absolute image paths in the database. Returns `true` when any path changed.
    @discardableResult
    public static func migrateStoredPaths(in database: inout PersistentDatabase) -> Bool {
        var changed = false

        for index in database.records.indices {
            guard let path = database.records[index].imagePath else { continue }
            let rewritten = rewriteAbsolutePath(path)
            guard rewritten != path else { continue }
            database.records[index].imagePath = rewritten
            changed = true
        }

        for index in database.qrCodes.indices {
            let path = database.qrCodes[index].imagePath
            let rewritten = rewriteAbsolutePath(path)
            guard rewritten != path else { continue }
            database.qrCodes[index].imagePath = rewritten
            changed = true
        }

        if let path = database.settings.collageStyle.backgroundImagePath {
            let rewritten = rewriteAbsolutePath(path)
            if rewritten != path {
                database.settings.collageStyle.backgroundImagePath = rewritten
                changed = true
            }
        }

        return changed
    }
}
