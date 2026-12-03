import Foundation
import PastePlusCore

private enum ManagedStorageError: LocalizedError {
    case unsafeDirectory

    var errorDescription: String? {
        L("受管资源目录不是安全的本地文件夹。", "Managed storage directory is not a safe local folder.")
    }
}

/// Applies owner-only permissions and removes only verified, stale, unreferenced managed files.
enum ManagedStorageMaintenance {
    private static let orphanGracePeriod: TimeInterval = 24 * 60 * 60

    static func run(
        imagesDirectory: URL,
        qrCodesDirectory: URL,
        referencedImagePaths: Set<String>,
        referencedQRCodePaths: Set<String>,
        removeOrphans: Bool,
        now: Date = Date()
    ) {
        let imagesAreSafe = secureDirectory(imagesDirectory)
        let qrCodesAreSafe = secureDirectory(qrCodesDirectory)
        if imagesAreSafe {
            secureFiles(referencedImagePaths, under: imagesDirectory)
        }
        if qrCodesAreSafe {
            secureFiles(referencedQRCodePaths, under: qrCodesDirectory)
        }
        guard removeOrphans else { return }
        if imagesAreSafe {
            removeStaleOrphans(
                in: imagesDirectory,
                referencedPaths: referencedImagePaths,
                now: now,
                isGeneratedName: isGeneratedImageName
            )
        }
        if qrCodesAreSafe {
            removeStaleOrphans(
                in: qrCodesDirectory,
                referencedPaths: referencedQRCodePaths,
                now: now,
                isGeneratedName: isGeneratedQRCodeName
            )
        }
    }

    static func writeImageData(_ data: Data, fileName: String, directory: URL) throws -> String {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: directory.path) {
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw ManagedStorageError.unsafeDirectory
            }
        }
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
        let safeName = URL(fileURLWithPath: fileName).lastPathComponent
        let url = directory.appendingPathComponent(safeName)
        let existed = fileManager.fileExists(atPath: url.path)
        do {
            try data.write(to: url, options: [.atomic])
            try fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )
            return url.path
        } catch {
            if !existed {
                try? fileManager.removeItem(at: url)
            }
            throw error
        }
    }

    private static func secureDirectory(_ directory: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: directory.path) else { return true }
        guard let values = try? directory.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        ), values.isDirectory == true, values.isSymbolicLink != true else { return false }
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
        return true
    }

    private static func secureFiles(_ paths: Set<String>, under root: URL) {
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let prefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
        for path in paths {
            let resolvedFile = URL(fileURLWithPath: path)
                .standardizedFileURL
                .resolvingSymlinksInPath()
            guard resolvedFile.path.hasPrefix(prefix),
                  FileManager.default.fileExists(atPath: resolvedFile.path) else { continue }
            for url in [resolvedFile, ClipboardImageStorage.pasteboardURL(for: resolvedFile)] {
                guard url.resolvingSymlinksInPath().path.hasPrefix(prefix) else { continue }
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: url.path
                )
            }
        }
    }

    private static func removeStaleOrphans(
        in directory: URL,
        referencedPaths: Set<String>,
        now: Date,
        isGeneratedName: (String) -> Bool
    ) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else { return }

        for file in files {
            let path = file.standardizedFileURL.path
            let imagePath = file.pathExtension == "pasteboard" ? file.deletingPathExtension().path : path
            guard !referencedPaths.contains(imagePath), isGeneratedName(file.lastPathComponent),
                  let values = try? file.resourceValues(
                    forKeys: [.isRegularFileKey, .contentModificationDateKey]
                  ),
                  values.isRegularFile == true,
                  let modifiedAt = values.contentModificationDate,
                  now.timeIntervalSince(modifiedAt) >= orphanGracePeriod else {
                continue
            }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func isGeneratedImageName(_ name: String) -> Bool {
        let imageName = (name as NSString).pathExtension == "pasteboard"
            ? (name as NSString).deletingPathExtension : name
        let imageStem = (imageName as NSString).deletingPathExtension
        let stem = (imageStem as NSString).pathExtension == "source"
            ? (imageStem as NSString).deletingPathExtension : imageStem
        guard stem.count == 64 else { return false }
        return stem.unicodeScalars.allSatisfy {
            (48...57).contains($0.value) || (97...102).contains($0.value)
        }
    }

    private static func isGeneratedQRCodeName(_ name: String) -> Bool {
        guard (name as NSString).pathExtension.lowercased() == "png" else { return false }
        return UUID(uuidString: (name as NSString).deletingPathExtension) != nil
    }
}
