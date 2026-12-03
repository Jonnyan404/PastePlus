import Foundation

public protocol ClipboardRecordStore {
    var records: [ClipboardRecord] { get set }
}

public struct InMemoryClipboardStore: ClipboardRecordStore {
    public var records: [ClipboardRecord]

    public init(records: [ClipboardRecord] = []) {
        self.records = records
    }

    @discardableResult
    public mutating func insertIfNew(_ record: ClipboardRecord) -> Bool {
        guard records.contains(where: { $0.contentHash == record.contentHash }) == false else {
            return false
        }
        records.insert(record, at: 0)
        return true
    }
}

public enum RetentionCleaner {
    @discardableResult
    public static func cleanup<T: ClipboardRecordStore>(
        store: inout T,
        retentionDays: Int,
        now: Date = Date()
    ) -> [String] {
        let days = min(max(retentionDays, 1), 365)
        let cutoff = now.addingTimeInterval(TimeInterval(-days * 24 * 60 * 60))
        let expired = store.records.filter { !$0.isFavorite && $0.createdAt < cutoff }
        store.records.removeAll { !$0.isFavorite && $0.createdAt < cutoff }
        // 收藏与普通记录可能共用图片，仅返回已无引用的路径。
        let retainedPaths = Set(store.records.compactMap(\.imagePath))
        return expired.compactMap(\.imagePath).filter { !retainedPaths.contains($0) }
    }
}

public enum TodoFactory {
    public static func todo(
        from record: ClipboardRecord,
        title: String? = nil,
        categoryPath: String,
        externalLink: URL?,
        dueDate: Date?,
        priority: TodoPriority,
        now: Date = Date()
    ) -> TodoItem {
        TodoItem(
            title: normalizedTitle(title) ?? record.preview,
            detail: record.text ?? "",
            categoryPath: normalizedCategoryPath(categoryPath),
            externalLinkString: externalLink?.absoluteString ?? record.urlString,
            priority: priority,
            dueDate: dueDate,
            sourceRecordID: record.id,
            createdAt: now
        )
    }

    public static func standaloneTodo(
        title: String,
        detail: String = "",
        categoryPath: String,
        externalLinkString: String? = nil,
        dueDate: Date?,
        priority: TodoPriority,
        now: Date = Date()
    ) -> TodoItem? {
        guard let title = normalizedTitle(title) else {
            return nil
        }
        let normalizedLink = externalLinkString?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return TodoItem(
            title: title,
            detail: detail.trimmingCharacters(in: .whitespacesAndNewlines),
            categoryPath: normalizedCategoryPath(categoryPath),
            externalLinkString: normalizedLink?.isEmpty == false ? normalizedLink : nil,
            priority: priority,
            dueDate: dueDate,
            createdAt: now
        )
    }

    private static func normalizedTitle(_ title: String?) -> String? {
        guard let title else {
            return nil
        }
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedTitle.isEmpty ? nil : normalizedTitle
    }

    public static let defaultCategoryPath = "最近待办"

    public static func normalizedCategoryPath(_ path: String) -> String {
        let components = path
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !components.isEmpty else {
            return defaultCategoryPath
        }
        let joined = components.joined(separator: " / ")
        if joined.caseInsensitiveCompare("Recent Todos") == .orderedSame {
            return defaultCategoryPath
        }
        return joined
    }

    public static func displayCategoryPath(_ path: String) -> String {
        path == defaultCategoryPath ? L("最近待办", "Recent Todos") : path
    }
}
