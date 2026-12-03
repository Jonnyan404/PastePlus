import CoreGraphics
import Foundation
import ImageIO
import PastePlusCore
import UniformTypeIdentifiers

enum ScreenshotSnapshotStoreError: LocalizedError {
    case unsafeDirectory
    case invalidFileName
    case encodeFailed
    case writesDisabled

    var errorDescription: String? {
        switch self {
        case .unsafeDirectory:
            L("截图快照目录不安全。", "Screenshot snapshot directory is unsafe.")
        case .invalidFileName:
            L("截图快照文件名无效。", "Invalid screenshot snapshot file name.")
        case .encodeFailed:
            L("无法编码整屏快照。", "Could not encode full-screen snapshot.")
        case .writesDisabled:
            L("整屏快照保存已关闭。", "Full-screen snapshot saving is disabled.")
        }
    }
}

final class ScreenshotSnapshotStore: @unchecked Sendable {
    let directory: URL
    private let lock = NSLock()
    private var writesEnabled = false

    init(directory: URL) {
        self.directory = directory
    }

    func setWritesEnabled(_ enabled: Bool) {
        lock.lock()
        writesEnabled = enabled
        lock.unlock()
    }

    func write(_ image: CGImage, fileName: String) throws {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ScreenshotSnapshotStoreError.encodeFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ScreenshotSnapshotStoreError.encodeFailed
        }
        try withLock {
            guard writesEnabled else { throw ScreenshotSnapshotStoreError.writesDisabled }
            let url = try fileURL(for: fileName)
            try secureDirectory()
            try (data as Data).write(to: url, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )
        }
    }

    func load(fileName: String) -> CGImage? {
        withLock {
            guard let url = try? fileURL(for: fileName),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
    }

    func remove(fileNames: [String]) {
        withLock {
            for fileName in Set(fileNames) {
                guard let url = try? fileURL(for: fileName) else { continue }
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func disableAndRemoveAll() {
        withLock {
            writesEnabled = false
            removeAllUnlocked()
        }
    }

    /// Delete orphan files and return referenced files that are missing or unreadable.
    func reconcile(referencedFileNames: Set<String>) -> Set<String> {
        withLock {
            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: directory.path) else {
                return referencedFileNames
            }
            guard isSafeDirectory else { return referencedFileNames }
            let files = (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
            )) ?? []
            let existingNames = Set(files.map(\.lastPathComponent))
            for file in files where !referencedFileNames.contains(file.lastPathComponent) {
                try? fileManager.removeItem(at: file)
            }
            return Set(referencedFileNames.filter { fileName in
                guard existingNames.contains(fileName),
                      let url = try? fileURL(for: fileName),
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return true }
                return CGImageSourceGetCount(source) == 0
            })
        }
    }

    private func fileURL(for fileName: String) throws -> URL {
        let safeName = URL(fileURLWithPath: fileName).lastPathComponent
        guard safeName == fileName,
              !safeName.isEmpty,
              URL(fileURLWithPath: safeName).pathExtension.lowercased() == "png" else {
            throw ScreenshotSnapshotStoreError.invalidFileName
        }
        return directory.appendingPathComponent(safeName, isDirectory: false)
    }

    private func secureDirectory() throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: directory.path), !isSafeDirectory {
            throw ScreenshotSnapshotStoreError.unsafeDirectory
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
    }

    private func removeAllUnlocked() {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path), isSafeDirectory else { return }
        try? fileManager.removeItem(at: directory)
    }

    private func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try operation()
    }

    private var isSafeDirectory: Bool {
        guard let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}
