import Foundation

/// 导出原始历史内容，不覆盖用户已有文件。
public enum ClipboardRecordExport {
    /// 先准备临时文件，再以不覆盖方式移动到最终路径。
    public static func save(_ record: ClipboardRecord, to directory: URL) throws -> URL {
        let fileManager = FileManager.default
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

        let baseName = "PastePlus-\(record.id.uuidString)"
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
