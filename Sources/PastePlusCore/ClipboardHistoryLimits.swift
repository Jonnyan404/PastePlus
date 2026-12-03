import Foundation

/// User-configurable limits for clipboard history.  Values are stored in bytes/pixels so
/// persistence and cleanup never depend on a UI unit conversion.
public struct ClipboardHistoryLimits: Codable, Equatable, Sendable {
    public static let defaultRecordCount = 10_000
    public static let defaultTextItemBytes = 1 * 1024 * 1024
    public static let defaultTotalTextBytes: Int64 = 64 * 1024 * 1024
    public static let defaultImageBytes: Int64 = 10 * 1024 * 1024
    public static let defaultImagePixels: Int64 = 40_000_000
    public static let defaultImageDiskBytes: Int64 = 1 * 1024 * 1024 * 1024
    public static let defaultRetentionDays = 30

    public static let minimumRecordCount = 1
    public static let maximumRecordCount = 100_000
    public static let minimumTextItemBytes = 1 * 1024 * 1024
    public static let maximumTextItemBytes = 64 * 1024 * 1024
    public static let minimumTotalTextBytes: Int64 = 16 * 1024 * 1024
    public static let maximumTotalTextBytes: Int64 = 16 * 1024 * 1024 * 1024
    public static let minimumImageBytes: Int64 = 1 * 1024 * 1024
    public static let maximumImageBytes: Int64 = 512 * 1024 * 1024
    public static let minimumImagePixels: Int64 = 1_000_000
    public static let maximumImagePixels: Int64 = 250_000_000
    public static let minimumImageDiskBytes: Int64 = 1 * 1024 * 1024 * 1024
    public static let maximumImageDiskBytes: Int64 = 1024 * 1024 * 1024 * 1024
    public static let maximumRetentionDays = 3_650

    /// `0` means no time-based expiry.  Count and storage budgets still apply.
    public var retentionDays: Int
    public var maximumRecordCount: Int
    public var maximumTextItemBytes: Int
    public var maximumTotalTextBytes: Int64
    public var maximumImageBytes: Int64
    public var maximumImagePixels: Int64
    public var maximumImageDiskBytes: Int64

    private enum CodingKeys: String, CodingKey {
        case retentionDays
        case maximumRecordCount
        case maximumTextItemBytes
        case maximumTotalTextBytes
        case maximumImageBytes
        case maximumImagePixels
        case maximumImageDiskBytes
    }

    public static let `default` = ClipboardHistoryLimits(
        retentionDays: defaultRetentionDays,
        maximumRecordCount: defaultRecordCount,
        maximumTextItemBytes: defaultTextItemBytes,
        maximumTotalTextBytes: defaultTotalTextBytes,
        maximumImageBytes: defaultImageBytes,
        maximumImagePixels: defaultImagePixels,
        maximumImageDiskBytes: defaultImageDiskBytes
    )

    public init(
        retentionDays: Int = defaultRetentionDays,
        maximumRecordCount: Int = defaultRecordCount,
        maximumTextItemBytes: Int = defaultTextItemBytes,
        maximumTotalTextBytes: Int64 = defaultTotalTextBytes,
        maximumImageBytes: Int64 = defaultImageBytes,
        maximumImagePixels: Int64 = defaultImagePixels,
        maximumImageDiskBytes: Int64 = defaultImageDiskBytes
    ) {
        self.retentionDays = retentionDays
        self.maximumRecordCount = maximumRecordCount
        self.maximumTextItemBytes = maximumTextItemBytes
        self.maximumTotalTextBytes = maximumTotalTextBytes
        self.maximumImageBytes = maximumImageBytes
        self.maximumImagePixels = maximumImagePixels
        self.maximumImageDiskBytes = maximumImageDiskBytes
    }

    /// Decode field-by-field so a settings payload written during an older schema upgrade can
    /// omit newly introduced budgets and receive the documented defaults.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.default
        self.init(
            retentionDays: try container.decodeIfPresent(Int.self, forKey: .retentionDays) ?? defaults.retentionDays,
            maximumRecordCount: try container.decodeIfPresent(Int.self, forKey: .maximumRecordCount) ?? defaults.maximumRecordCount,
            maximumTextItemBytes: try container.decodeIfPresent(Int.self, forKey: .maximumTextItemBytes) ?? defaults.maximumTextItemBytes,
            maximumTotalTextBytes: try container.decodeIfPresent(Int64.self, forKey: .maximumTotalTextBytes) ?? defaults.maximumTotalTextBytes,
            maximumImageBytes: try container.decodeIfPresent(Int64.self, forKey: .maximumImageBytes) ?? defaults.maximumImageBytes,
            maximumImagePixels: try container.decodeIfPresent(Int64.self, forKey: .maximumImagePixels) ?? defaults.maximumImagePixels,
            maximumImageDiskBytes: try container.decodeIfPresent(Int64.self, forKey: .maximumImageDiskBytes) ?? defaults.maximumImageDiskBytes
        )
    }

    public var isPermanent: Bool { retentionDays == 0 }

    public var exceedsDefaultRiskThreshold: Bool {
        maximumRecordCount > Self.defaultRecordCount * 4
            || maximumTextItemBytes > Self.defaultTextItemBytes * 4
            || maximumTotalTextBytes > Self.defaultTotalTextBytes * 4
            || maximumImageBytes > Self.defaultImageBytes * 4
            || maximumImagePixels > Self.defaultImagePixels * 4
            || maximumImageDiskBytes > Self.defaultImageDiskBytes * 4
            || retentionDays > Self.defaultRetentionDays * 4
    }

    public func validated() throws -> ClipboardHistoryLimits {
        guard (Self.minimumRecordCount...Self.maximumRecordCount).contains(maximumRecordCount) else {
            throw ClipboardHistoryLimitsError.outOfRange(field: .recordCount)
        }
        guard (Self.minimumTextItemBytes...Self.maximumTextItemBytes).contains(maximumTextItemBytes) else {
            throw ClipboardHistoryLimitsError.outOfRange(field: .textItemBytes)
        }
        guard (Self.minimumTotalTextBytes...Self.maximumTotalTextBytes).contains(maximumTotalTextBytes) else {
            throw ClipboardHistoryLimitsError.outOfRange(field: .totalTextBytes)
        }
        guard (Self.minimumImageBytes...Self.maximumImageBytes).contains(maximumImageBytes) else {
            throw ClipboardHistoryLimitsError.outOfRange(field: .imageBytes)
        }
        guard (Self.minimumImagePixels...Self.maximumImagePixels).contains(maximumImagePixels) else {
            throw ClipboardHistoryLimitsError.outOfRange(field: .imagePixels)
        }
        guard (Self.minimumImageDiskBytes...Self.maximumImageDiskBytes).contains(maximumImageDiskBytes) else {
            throw ClipboardHistoryLimitsError.outOfRange(field: .imageDiskBytes)
        }
        guard (0...Self.maximumRetentionDays).contains(retentionDays) else {
            throw ClipboardHistoryLimitsError.outOfRange(field: .retentionDays)
        }
        guard maximumTotalTextBytes >= Int64(maximumTextItemBytes) else {
            throw ClipboardHistoryLimitsError.inconsistent(field: .totalTextBytes)
        }
        guard maximumImageDiskBytes >= maximumImageBytes else {
            throw ClipboardHistoryLimitsError.inconsistent(field: .imageDiskBytes)
        }
        return self
    }

    public static func legacy(retentionDays: Int, maxImageBytes: Int) -> ClipboardHistoryLimits {
        ClipboardHistoryLimits(
            retentionDays: min(max(retentionDays, 0), maximumRetentionDays),
            maximumRecordCount: defaultRecordCount,
            maximumTextItemBytes: 1 * 1024 * 1024,
            maximumTotalTextBytes: defaultTotalTextBytes,
            maximumImageBytes: min(
                max(Int64(maxImageBytes), minimumImageBytes),
                maximumImageBytes
            ),
            maximumImagePixels: defaultImagePixels,
            maximumImageDiskBytes: defaultImageDiskBytes
        )
    }
}

public enum ClipboardHistoryLimitField: String, Codable, Equatable, Sendable {
    case retentionDays
    case recordCount
    case textItemBytes
    case totalTextBytes
    case imageBytes
    case imagePixels
    case imageDiskBytes
}

public enum ClipboardHistoryLimitsError: Error, LocalizedError, Equatable, Sendable {
    case outOfRange(field: ClipboardHistoryLimitField)
    case inconsistent(field: ClipboardHistoryLimitField)

    public var errorDescription: String? {
        let field: ClipboardHistoryLimitField
        switch self {
        case let .outOfRange(value), let .inconsistent(value): field = value
        }
        let title: String
        switch field {
        case .retentionDays: title = L("保留时间", "Retention")
        case .recordCount: title = L("历史记录上限", "History Limit")
        case .textItemBytes: title = L("单条文本上限", "Max Text Item Size")
        case .totalTextBytes: title = L("文本总量上限", "Total Text Budget")
        case .imageBytes: title = L("单张图片上限", "Max Image Size")
        case .imagePixels: title = L("单张图片像素上限", "Max Image Pixels")
        case .imageDiskBytes: title = L("图片磁盘总量", "Total Image Disk Budget")
        }
        switch self {
        case .outOfRange:
            return L("\(title)超出允许范围。", "\(title) is out of the allowed range.")
        case .inconsistent:
            return L("\(title)必须不小于对应的单项预算。", "\(title) must be at least as large as the single-item limit.")
        }
    }
}

public enum HistoryBudgetInputError: Error, LocalizedError, Equatable, Sendable {
    case invalidInteger
    case outOfRange
    case overflow

    public var errorDescription: String? {
        switch self {
        case .invalidInteger:
            return L("只允许非负整数和正确的本地分组符。", "Only non-negative integers and valid grouping separators are allowed.")
        case .outOfRange:
            return L("数值超出允许范围。", "Value is out of the allowed range.")
        case .overflow:
            return L("单位换算后数值溢出。", "Value overflows after unit conversion.")
        }
    }
}

/// Strict parser shared by the settings UI and behavior tests.  NumberFormatter's permissive
/// parsing accepts prefixes, decimals and scientific notation, so budgets use an explicit
/// ASCII-integer grammar instead.
public enum HistoryBudgetInputParser {
    public static func parseUnsignedInteger(
        _ input: String,
        range: ClosedRange<Int64>,
        groupingSeparator: String = Locale.current.groupingSeparator ?? ","
    ) throws -> Int64 {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw HistoryBudgetInputError.invalidInteger }

        let groups: [String]
        if !groupingSeparator.isEmpty, value.contains(groupingSeparator) {
            groups = value.components(separatedBy: groupingSeparator)
            guard groups.count > 1,
                  (1...3).contains(groups[0].count),
                  groups.dropFirst().allSatisfy({ $0.count == 3 }) else {
                throw HistoryBudgetInputError.invalidInteger
            }
        } else {
            groups = [value]
        }
        guard groups.allSatisfy({ group in
            !group.isEmpty && group.unicodeScalars.allSatisfy { (48...57).contains($0.value) }
        }) else {
            throw HistoryBudgetInputError.invalidInteger
        }
        let normalized = groups.joined()
        guard let parsed = Int64(normalized) else { throw HistoryBudgetInputError.overflow }
        guard range.contains(parsed) else { throw HistoryBudgetInputError.outOfRange }
        return parsed
    }

    public static func scaled(_ value: Int64, by multiplier: Int64) throws -> Int64 {
        guard value >= 0, multiplier > 0, value <= Int64.max / multiplier else {
            throw HistoryBudgetInputError.overflow
        }
        return value * multiplier
    }
}

public struct HistoryUsage: Equatable, Sendable {
    public var recordCount: Int
    public var textBytes: Int64
    public var imageBytes: Int64
    public var imageRecordCount: Int

    public init(recordCount: Int = 0, textBytes: Int64 = 0, imageBytes: Int64 = 0, imageRecordCount: Int = 0) {
        self.recordCount = recordCount
        self.textBytes = textBytes
        self.imageBytes = imageBytes
        self.imageRecordCount = imageRecordCount
    }
}

public struct HistoryCleanupPreview: Equatable, Sendable {
    public var recordCount: Int
    public var textBytes: Int64
    public var imageBytes: Int64
    public var reason: String
    /// Monotonic persistence revision captured with the preview.  A later apply operation can
    /// reject a stale preview instead of silently deleting records that appeared meanwhile.
    public var revision: Int64

    public init(
        recordCount: Int = 0,
        textBytes: Int64 = 0,
        imageBytes: Int64 = 0,
        reason: String = "",
        revision: Int64 = 0
    ) {
        self.recordCount = recordCount
        self.textBytes = textBytes
        self.imageBytes = imageBytes
        self.reason = reason
        self.revision = revision
    }

    public var isEmpty: Bool { recordCount == 0 }

    public static func + (lhs: HistoryCleanupPreview, rhs: HistoryCleanupPreview) -> HistoryCleanupPreview {
        HistoryCleanupPreview(
            recordCount: lhs.recordCount + rhs.recordCount,
            textBytes: lhs.textBytes + rhs.textBytes,
            imageBytes: lhs.imageBytes + rhs.imageBytes,
            reason: lhs.reason.isEmpty ? rhs.reason : lhs.reason,
            revision: max(lhs.revision, rhs.revision)
        )
    }

    public static func += (lhs: inout HistoryCleanupPreview, rhs: HistoryCleanupPreview) {
        lhs = lhs + rhs
    }
}

public enum HistoryCleanupError: Error, LocalizedError, Equatable, Sendable {
    case stalePreview

    public var errorDescription: String? {
        switch self {
        case .stalePreview:
            return L("历史数据在确认期间发生变化，请重新预估后再应用。", "History changed during confirmation. Please re-estimate before applying.")
        }
    }
}

public struct HistoryQuery: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case all
        case text
        case link
        case image
        case file
        case textAndLink
    }

    public var query: String
    public var kind: Kind
    /// 收藏查询使用收藏时间排序，不受最近粘贴影响。
    public var favoritesOnly: Bool
    /// 收藏列表里不列出已经放进收藏夹的记录，它们在收藏夹卡片里。
    public var excludingFolderMembers: Bool
    public var offset: Int
    public var limit: Int
    public var cursor: HistoryCursor?

    public init(
        query: String = "",
        kind: Kind = .all,
        favoritesOnly: Bool = false,
        excludingFolderMembers: Bool = false,
        offset: Int = 0,
        limit: Int = 200,
        cursor: HistoryCursor? = nil
    ) {
        self.query = query
        self.kind = kind
        self.favoritesOnly = favoritesOnly
        self.excludingFolderMembers = excludingFolderMembers
        self.offset = max(0, offset)
        self.limit = min(max(1, limit), 600)
        self.cursor = cursor
    }
}

/// Stable keyset cursor for normal history paging.  `matchedOffset` is also retained so fuzzy
/// result pages can keep their existing ordered-scan semantics without exposing raw SQL offsets
/// to callers.
public struct HistoryCursor: Equatable, Sendable {
    public var createdAt: Date
    public var recordID: UUID
    public var matchedOffset: Int
    /// 收藏分页使用此时间作为稳定游标。
    public var favoritedAt: Date?

    public init(createdAt: Date, recordID: UUID, matchedOffset: Int, favoritedAt: Date? = nil) {
        self.createdAt = createdAt
        self.recordID = recordID
        self.matchedOffset = max(0, matchedOffset)
        self.favoritedAt = favoritedAt
    }
}

public struct HistoryPage: Equatable, Sendable {
    public var records: [ClipboardRecord]
    public var hasMore: Bool
    public var totalCount: Int
    public var query: HistoryQuery
    public var nextCursor: HistoryCursor?

    public init(
        records: [ClipboardRecord],
        hasMore: Bool,
        totalCount: Int,
        query: HistoryQuery,
        nextCursor: HistoryCursor? = nil
    ) {
        self.records = records
        self.hasMore = hasMore
        self.totalCount = totalCount
        self.query = query
        self.nextCursor = nextCursor
    }
}
