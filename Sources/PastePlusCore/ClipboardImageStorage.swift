import Foundation

/// 预览图片与原生剪贴板附件共用引用、容量统计和清理周期。
public enum ClipboardImageStorage {
    /// 附件名由预览路径确定，无需更改数据库结构。
    public static func pasteboardURL(for imageURL: URL) -> URL {
        imageURL.appendingPathExtension("pasteboard")
    }

    /// 容量预算包含预览和完整源数据。
    public static func size(at imageURL: URL) -> Int64 {
        [imageURL, pasteboardURL(for: imageURL)].reduce(0) { total, url in
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            return total + ((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    /// 图片已不存在时，也回收其原生数据附件。
    public static func remove(at imageURL: URL) throws {
        for url in [imageURL, pasteboardURL(for: imageURL)] {
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
                continue
            }
        }
    }
}
