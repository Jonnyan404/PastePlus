import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct CollectionMarkdownExportResult: Equatable, Sendable {
    public var directoryURL: URL
    public var markdownFileURL: URL
    public var imagesDirectoryURL: URL?
    public var recordCount: Int
    public var exportedImageCount: Int
    public var missingImageCount: Int
    public var usedFallbackDirectory: Bool

    public init(
        directoryURL: URL,
        markdownFileURL: URL,
        imagesDirectoryURL: URL?,
        recordCount: Int,
        exportedImageCount: Int,
        missingImageCount: Int,
        usedFallbackDirectory: Bool
    ) {
        self.directoryURL = directoryURL
        self.markdownFileURL = markdownFileURL
        self.imagesDirectoryURL = imagesDirectoryURL
        self.recordCount = recordCount
        self.exportedImageCount = exportedImageCount
        self.missingImageCount = missingImageCount
        self.usedFallbackDirectory = usedFallbackDirectory
    }
}

public enum CollectionMarkdownExportError: Error, Equatable, Sendable, LocalizedError {
    case emptyCollection

    public var errorDescription: String? {
        switch self {
        case .emptyCollection:
            L("收藏夹是空的，没有可导出的内容。", "Collection is empty; nothing to export.")
        }
    }
}

/// 将收藏夹中的记录导出为包含 Markdown 文件与本地图片资源的独立文件夹。
public enum ClipboardCollectionMarkdownExport {
    private static let forbiddenFilenameCharacters: Set<Unicode.Scalar> = [
        "/", "\\", ":", "*", "?", "\"", "<", ">", "|"
    ]

    private static let windowsReservedBasenames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    ]

    private static let directCopyImageExtensions: Set<String> = ["png", "jpg", "jpeg"]

    public static func sanitizeName(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        var replaced = String()
        replaced.unicodeScalars.reserveCapacity(trimmed.unicodeScalars.count)

        for scalar in trimmed.unicodeScalars {
            if forbiddenFilenameCharacters.contains(scalar)
                || CharacterSet.newlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
            {
                replaced.unicodeScalars.append("-")
            } else {
                replaced.unicodeScalars.append(scalar)
            }
        }

        // Collapse repeated whitespace to a single space and repeated '-' to a single '-'.
        var collapsed = String()
        collapsed.reserveCapacity(replaced.count)
        var lastWasSpace = false
        var lastWasDash = false
        for ch in replaced {
            if ch.isWhitespace {
                if !lastWasSpace {
                    collapsed.append(" ")
                    lastWasSpace = true
                }
                lastWasDash = false
            } else if ch == "-" {
                if !lastWasDash {
                    collapsed.append("-")
                    lastWasDash = true
                }
                lastWasSpace = false
            } else {
                collapsed.append(ch)
                lastWasSpace = false
                lastWasDash = false
            }
        }

        let edgeTrimSet = CharacterSet(charactersIn: " .-")
        var cleaned = collapsed.trimmingCharacters(in: edgeTrimSet)

        // Clamp to 64 Swift Characters so CJK/emoji are never split.
        if cleaned.count > 64 {
            cleaned = String(cleaned.prefix(64)).trimmingCharacters(in: edgeTrimSet)
        }

        if cleaned.isEmpty {
            return L("收藏夹", "Collection")
        }

        let upperBasename = cleaned
            .split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map { String($0).uppercased() } ?? cleaned.uppercased()
        if windowsReservedBasenames.contains(upperBasename) {
            cleaned = "_" + cleaned
            if cleaned.count > 64 {
                cleaned = String(cleaned.prefix(64)).trimmingCharacters(in: edgeTrimSet)
            }
        }

        return cleaned.isEmpty ? L("收藏夹", "Collection") : cleaned
    }

    public static func export(
        collectionName: String,
        records: [ClipboardRecord],
        to parentDirectory: URL,
        now: Date = Date(),
        isCancelled: () -> Bool = { Task.isCancelled },
        fileManager: FileManager = .default
    ) throws -> CollectionMarkdownExportResult {
        guard !records.isEmpty else {
            throw CollectionMarkdownExportError.emptyCollection
        }
        if isCancelled() {
            throw CancellationError()
        }

        let safeName = sanitizeName(collectionName)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)
        let folderBase = "\(safeName)-\(stamp)"

        try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        let staging = parentDirectory.appendingPathComponent(
            ".PastePlus-md-\(UUID().uuidString).tmp",
            isDirectory: true
        )
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }

        let imagesDir = staging.appendingPathComponent("images", isDirectory: true)
        var createdImagesDir = false
        var exportedImagesBySourcePath: [String: String] = [:]
        var nextImageIndex = 1
        var exportedImageCount = 0
        var missingImageCount = 0
        var blocks: [String] = []

        for record in records {
            if isCancelled() {
                throw CancellationError()
            }

            switch record.kind {
            case .text:
                let content = (record.text ?? record.preview).trimmingCharacters(in: .newlines)
                if !content.isEmpty {
                    blocks.append(content)
                }

            case .link:
                let raw = (record.text ?? record.urlString ?? record.preview)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty {
                    if let url = record.urlString,
                       raw == url,
                       !url.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" })
                    {
                        blocks.append("<\(url)>")
                    } else {
                        blocks.append(raw)
                    }
                }

            case .file:
                let paths = (record.text ?? "")
                    .split(separator: "\n")
                    .map(String.init)
                    .filter { !$0.isEmpty }
                if !paths.isEmpty {
                    let list = paths
                        .map { "- \(formatInlineCode($0))" }
                        .joined(separator: "\n")
                    blocks.append(list)
                }

            case .image:
                guard let path = record.imagePath, !path.isEmpty, fileManager.fileExists(atPath: path) else {
                    missingImageCount += 1
                    blocks.append("> [\(L("图片文件已缺失", "Missing image file"))]")
                    continue
                }

                let sourceURL = URL(fileURLWithPath: path).standardizedFileURL
                if let cachedRelativePath = exportedImagesBySourcePath[sourceURL.path] {
                    blocks.append("![](\(cachedRelativePath))")
                    continue
                }

                if !createdImagesDir {
                    try fileManager.createDirectory(at: imagesDir, withIntermediateDirectories: true)
                    createdImagesDir = true
                }

                let stem = String(format: "%03d", nextImageIndex)
                let ext = sourceURL.pathExtension.lowercased()
                let writtenFileName: String = try autoreleasepool {
                    if directCopyImageExtensions.contains(ext) {
                        let fileName = "\(stem).\(ext)"
                        let destination = imagesDir.appendingPathComponent(fileName)
                        try fileManager.copyItem(at: sourceURL, to: destination)
                        return fileName
                    }

                    let pngName = "\(stem).png"
                    let pngDestination = imagesDir.appendingPathComponent(pngName)
                    if convertImageToPNG(from: sourceURL, to: pngDestination, fileManager: fileManager) {
                        return pngName
                    }

                    let fallbackExt = ext.isEmpty ? "png" : ext
                    let fallbackName = "\(stem).\(fallbackExt)"
                    let fallbackDestination = imagesDir.appendingPathComponent(fallbackName)
                    try fileManager.copyItem(at: sourceURL, to: fallbackDestination)
                    return fallbackName
                }

                nextImageIndex += 1
                exportedImageCount += 1
                let relativePath = "images/\(writtenFileName)"
                exportedImagesBySourcePath[sourceURL.path] = relativePath
                blocks.append("![](\(relativePath))")
            }
        }

        guard !blocks.isEmpty else {
            throw CollectionMarkdownExportError.emptyCollection
        }

        let markdownFileName = "\(safeName).md"
        let markdownData = Data((blocks.joined(separator: "\n\n") + "\n").utf8)
        try markdownData.write(to: staging.appendingPathComponent(markdownFileName), options: .atomic)

        if isCancelled() {
            throw CancellationError()
        }

        let finalDirectory = try moveDirectoryNonOverwriting(
            staging: staging,
            parentDirectory: parentDirectory,
            folderBase: folderBase,
            fileManager: fileManager
        )

        return CollectionMarkdownExportResult(
            directoryURL: finalDirectory,
            markdownFileURL: finalDirectory.appendingPathComponent(markdownFileName),
            imagesDirectoryURL: exportedImageCount > 0
                ? finalDirectory.appendingPathComponent("images", isDirectory: true)
                : nil,
            recordCount: blocks.count,
            exportedImageCount: exportedImageCount,
            missingImageCount: missingImageCount,
            usedFallbackDirectory: false
        )
    }

    public static func export(
        collectionName: String,
        records: [ClipboardRecord],
        configuredPath: String,
        fallbackDirectory: URL? = nil,
        now: Date = Date(),
        isCancelled: () -> Bool = { Task.isCancelled },
        fileManager: FileManager = .default
    ) throws -> CollectionMarkdownExportResult {
        let fallback = fallbackDirectory ?? ClipboardRecordExport.defaultDirectory(fileManager: fileManager)
        let trimmed = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedURL: URL? = trimmed.isEmpty
            ? nil
            : URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        let target = ClipboardRecordExport.resolvedDirectory(
            configuredPath: configuredPath,
            fallbackDirectory: fallback,
            fileManager: fileManager
        )
        let fellBackDuringResolve = requestedURL != nil && target.standardizedFileURL != requestedURL

        do {
            var result = try export(
                collectionName: collectionName,
                records: records,
                to: target,
                now: now,
                isCancelled: isCancelled,
                fileManager: fileManager
            )
            result.usedFallbackDirectory = fellBackDuringResolve
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch CollectionMarkdownExportError.emptyCollection {
            throw CollectionMarkdownExportError.emptyCollection
        } catch {
            guard target.standardizedFileURL != fallback.standardizedFileURL else {
                throw error
            }
            var result = try export(
                collectionName: collectionName,
                records: records,
                to: fallback,
                now: now,
                isCancelled: isCancelled,
                fileManager: fileManager
            )
            result.usedFallbackDirectory = true
            return result
        }
    }

    private static func formatInlineCode(_ text: String) -> String {
        guard text.contains("`") else {
            return "`\(text)`"
        }
        var maxRun = 0
        var currentRun = 0
        for ch in text {
            if ch == "`" {
                currentRun += 1
                if currentRun > maxRun {
                    maxRun = currentRun
                }
            } else {
                currentRun = 0
            }
        }
        let fence = String(repeating: "`", count: max(2, maxRun + 1))
        if text.hasPrefix("`") || text.hasSuffix("`") {
            return "\(fence) \(text) \(fence)"
        }
        return "\(fence)\(text)\(fence)"
    }

    private static func convertImageToPNG(
        from sourceURL: URL,
        to destinationURL: URL,
        fileManager: FileManager
    ) -> Bool {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            return false
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return false
        }
        CGImageDestinationAddImage(destination, cgImage, properties)
        if CGImageDestinationFinalize(destination) {
            return true
        }
        try? fileManager.removeItem(at: destinationURL)
        return false
    }

    private static func moveDirectoryNonOverwriting(
        staging: URL,
        parentDirectory: URL,
        folderBase: String,
        fileManager: FileManager
    ) throws -> URL {
        var suffix = 0
        while true {
            let name = suffix == 0 ? folderBase : "\(folderBase)-\(suffix)"
            let candidate = parentDirectory.appendingPathComponent(name, isDirectory: true)
            if fileManager.fileExists(atPath: candidate.path) {
                suffix += 1
                continue
            }
            do {
                try fileManager.moveItem(at: staging, to: candidate)
                return candidate
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                suffix += 1
            }
        }
    }
}
