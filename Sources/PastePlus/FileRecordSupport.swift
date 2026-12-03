import AppKit
import PastePlusCore
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

extension ClipboardRecord {
    /// Absolute paths of a `.file` record (stored one per line in `text`).
    var filePaths: [String] {
        guard kind == .file, let text else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    var panelFileSummaryText: String {
        L("\(filePaths.count) 个项目", filePaths.count == 1 ? "1 item" : "\(filePaths.count) items")
    }
}

/// Facts about one stored path, read when its card appears (never at copy time).
struct FileItemInfo: Sendable {
    var exists: Bool
    var isDirectory: Bool
    var byteCount: Int64?
    var typeDescription: String?
}

/// What a file card shows in its header; computed off the main thread when the card appears.
struct FileRecordSummary: Sendable {
    /// Specific kind of the item(s), e.g. "PDF 文档" or "文件夹".
    var typeTitle: String
    /// Size of the file, or the combined size of several files; nil for folders or unknown.
    var sizeText: String?
    var isMissing: Bool
    var firstExists: Bool
}

enum FileRecordSupport {
    /// Reads metadata only; call off the main thread (network volumes can be slow).
    nonisolated static func info(at path: String) -> FileItemInfo {
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [
            .isDirectoryKey, .fileSizeKey, .contentTypeKey
        ]) else {
            return FileItemInfo(exists: false, isDirectory: false)
        }
        return FileItemInfo(
            exists: true,
            isDirectory: values.isDirectory ?? false,
            byteCount: values.fileSize.map(Int64.init),
            typeDescription: values.contentType?.localizedDescription
        )
    }

    /// Header facts for a file record: reads at most the first 50 paths.
    nonisolated static func summary(for paths: [String]) -> FileRecordSummary {
        let infos = paths.prefix(50).map { (path: $0, info: info(at: $0)) }
        let existing = infos.filter { $0.info.exists }
        guard !existing.isEmpty else {
            return FileRecordSummary(typeTitle: L("文件已不存在", "File Missing"), sizeText: nil, isMissing: true, firstExists: false)
        }
        func label(_ entry: (path: String, info: FileItemInfo)) -> String {
            if entry.info.isDirectory { return L("文件夹", "Folder") }
            // Short, language-neutral labels ("GIF", "MP4", "PDF"); extensionless files fall back
            // to the system description.
            let ext = (entry.path as NSString).pathExtension.uppercased()
            if !ext.isEmpty { return ext }
            return entry.info.typeDescription ?? L("文件", "File")
        }
        let labels = Set(existing.map(label))
        let title = labels.count == 1 ? (labels.first ?? L("文件", "File")) : L("多个项目", "Multiple Items")
        let totalBytes = existing.reduce(Int64(0)) { $0 + ($1.info.isDirectory ? 0 : ($1.info.byteCount ?? 0)) }
        return FileRecordSummary(
            typeTitle: title,
            sizeText: totalBytes > 0 ? ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file) : nil,
            isMissing: existing.count < infos.count,
            firstExists: infos.first?.info.exists ?? false
        )
    }

    /// Pasteboard-ready URLs for the paths that still exist.
    static func existingURLs(for record: ClipboardRecord) -> [URL] {
        record.filePaths
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    @MainActor
    private static let thumbnails: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    /// Quick Look thumbnail (images, PDF, GIF first frame, video…) falling back to the file icon.
    @MainActor
    static func thumbnail(for path: String, exists: Bool, side: CGFloat) async -> NSImage {
        let key = "\(path)#\(Int(side))" as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        let image: NSImage
        if exists {
            let request = QLThumbnailGenerator.Request(
                fileAt: URL(fileURLWithPath: path),
                size: CGSize(width: side, height: side),
                scale: 2,
                representationTypes: .all
            )
            if let representation = try? await QLThumbnailGenerator.shared
                .generateBestRepresentation(for: request) {
                image = representation.nsImage
            } else {
                image = NSWorkspace.shared.icon(forFile: path)
            }
        } else {
            let type = UTType(filenameExtension: (path as NSString).pathExtension) ?? .data
            image = NSWorkspace.shared.icon(for: type)
        }
        thumbnails.setObject(image, forKey: key)
        return image
    }
}

/// Card body for file records: the whole body is the thumbnail (or icon). The type and size
/// live in the card header and the item count in the footer.
struct FileRecordPreview: View {
    var record: ClipboardRecord
    var summary: FileRecordSummary?

    @State private var thumbnail: NSImage?

    private static let thumbnailSide: CGFloat = 192

    var body: some View {
        Group {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .opacity(summary?.firstExists == false ? 0.45 : 1)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: record.id) {
            guard let first = record.filePaths.first else { return }
            let exists = await Task.detached(priority: .utility) {
                FileRecordSupport.info(at: first).exists
            }.value
            thumbnail = await FileRecordSupport.thumbnail(
                for: first,
                exists: exists,
                side: Self.thumbnailSide
            )
        }
    }
}
