import Foundation

/// 导出原始历史内容，不覆盖用户已有文件。
public enum ClipboardRecordExport {
    /// 默认导出目录：系统「下载」文件夹。
    public static func defaultDirectory(fileManager: FileManager = .default) -> URL {
        fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    /// 解析用户配置的导出目录；缺失时自动创建，路径无效、被文件占用或不可写时回退到默认目录。
    public static func resolvedDirectory(
        configuredPath: String,
        fallbackDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> URL {
        let fallback = fallbackDirectory ?? defaultDirectory(fileManager: fileManager)
        let trimmed = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let expanded = (trimmed as NSString).expandingTildeInPath
            let candidate = URL(fileURLWithPath: expanded, isDirectory: true)
            if ensureWritableDirectory(candidate, fileManager: fileManager) {
                return candidate
            }
        }
        _ = ensureWritableDirectory(fallback, fileManager: fileManager)
        return fallback
    }

    /// 先准备临时文件，再以不覆盖方式移动到最终路径。
    public static func save(
        _ record: ClipboardRecord,
        to directory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".PastePlus-\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: temporary) }

        let pathExtension: String
        switch record.kind {
        case .image:
            guard let path = record.imagePath else { throw CocoaError(.fileNoSuchFile) }
            let source = URL(fileURLWithPath: path)
            pathExtension = source.pathExtension
            try fileManager.copyItem(at: source, to: temporary)
        case .text, .link, .file:
            guard let text = record.text ?? record.urlString else { throw CocoaError(.fileReadCorruptFile) }
            pathExtension = "txt"
            try Data(text.utf8).write(to: temporary, options: .atomic)
        }

        return try moveNonOverwriting(
            temporary: temporary,
            directory: directory,
            baseName: "PastePlus-\(record.id.uuidString)",
            pathExtension: pathExtension,
            fileManager: fileManager
        )
    }

    /// 按配置目录导出历史记录；若自定义目录写入失败则回退到系统「下载」目录。
    public static func save(
        _ record: ClipboardRecord,
        configuredPath: String,
        fallbackDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        let fallback = fallbackDirectory ?? defaultDirectory(fileManager: fileManager)
        let target = resolvedDirectory(
            configuredPath: configuredPath,
            fallbackDirectory: fallback,
            fileManager: fileManager
        )
        do {
            return try save(record, to: target, fileManager: fileManager)
        } catch {
            guard target.standardizedFileURL != fallback.standardizedFileURL else {
                throw error
            }
            return try save(record, to: fallback, fileManager: fileManager)
        }
    }

    /// 将原始图片字节写入指定目录，不覆盖同名文件（用于未关联历史的钉图直接下载）。
    public static func saveImageData(
        _ data: Data,
        pathExtension: String = "png",
        baseName: String? = nil,
        to directory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".PastePlus-\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: temporary) }
        try data.write(to: temporary, options: .atomic)

        let trimmedBase = baseName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBase = (trimmedBase?.isEmpty == false)
            ? trimmedBase!
            : "PastePlus-\(UUID().uuidString)"
        return try moveNonOverwriting(
            temporary: temporary,
            directory: directory,
            baseName: resolvedBase,
            pathExtension: pathExtension,
            fileManager: fileManager
        )
    }

    /// 按配置目录保存图片字节；自定义目录不可用时自动回退到系统「下载」目录。
    public static func saveImageData(
        _ data: Data,
        pathExtension: String = "png",
        baseName: String? = nil,
        configuredPath: String,
        fallbackDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        let fallback = fallbackDirectory ?? defaultDirectory(fileManager: fileManager)
        let target = resolvedDirectory(
            configuredPath: configuredPath,
            fallbackDirectory: fallback,
            fileManager: fileManager
        )
        do {
            return try saveImageData(
                data,
                pathExtension: pathExtension,
                baseName: baseName,
                to: target,
                fileManager: fileManager
            )
        } catch {
            guard target.standardizedFileURL != fallback.standardizedFileURL else {
                throw error
            }
            return try saveImageData(
                data,
                pathExtension: pathExtension,
                baseName: baseName,
                to: fallback,
                fileManager: fileManager
            )
        }
    }

    private static func ensureWritableDirectory(_ directory: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { return false }
        } else {
            do {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                return false
            }
        }
        return fileManager.isWritableFile(atPath: directory.path)
    }

    private static func moveNonOverwriting(
        temporary: URL,
        directory: URL,
        baseName: String,
        pathExtension: String,
        fileManager: FileManager
    ) throws -> URL {
        var suffix = 0
        while true {
            let name = suffix == 0 ? baseName : "\(baseName)-\(suffix)"
            var destination = directory.appendingPathComponent(name)
            if !pathExtension.isEmpty { destination.appendPathExtension(pathExtension) }
            do {
                try fileManager.moveItem(at: temporary, to: destination)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                suffix += 1
            }
        }
    }
}
