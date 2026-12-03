import Foundation

public enum FuzzySearch {
    public static func filter(_ records: [ClipboardRecord], query: String) -> [ClipboardRecord] {
        let normalizedQuery = normalize(query)
        guard !normalizedQuery.isEmpty else {
            return records
        }
        let matchedRecords = records.filter { record in
            // Preview first (usually enough); only fall through to heavier fields on miss.
            if matches(normalizedQuery, in: normalize(record.preview)) {
                return true
            }
            if let text = record.text, text != record.preview,
               matches(normalizedQuery, in: normalize(text)) {
                return true
            }
            if let url = record.urlString, url != record.preview,
               matches(normalizedQuery, in: normalize(url)) {
                return true
            }
            return false
        }
        // 按完整、连续、模糊命中分组，同组保留传入的时间顺序。
        var rankedRecords = [[ClipboardRecord]](repeating: [], count: 3)
        for record in matchedRecords {
            let value = normalize(record.text ?? record.urlString ?? record.preview)
            let rank = value == normalizedQuery ? 0 : (value.contains(normalizedQuery) ? 1 : 2)
            rankedRecords[rank].append(record)
        }
        // 内容没命中、但来源应用名命中的记录排在最后，仍按时间顺序。
        let matchedIDs = Set(matchedRecords.map(\.id))
        let sourceMatches = records.filter { record in
            !matchedIDs.contains(record.id)
                && matchesSourceApplication(normalizedQuery, name: record.sourceApplicationName)
        }
        return rankedRecords.flatMap { $0 } + sourceMatches
    }

    /// 来源应用名是否包含关键词；`normalizedQuery` 需先经过 `normalize`。
    /// 应用名用连续包含匹配，避免子序列匹配把无关应用的记录全部带出来。
    public static func matchesSourceApplication(_ normalizedQuery: String, name: String?) -> Bool {
        guard !normalizedQuery.isEmpty, let name, !name.isEmpty else { return false }
        return normalize(name).contains(normalizedQuery)
    }

    public static func matches(_ query: String, in value: String) -> Bool {
        guard !query.isEmpty else {
            return true
        }
        var searchIndex = value.startIndex
        for character in query {
            guard let found = value[searchIndex...].firstIndex(of: character) else {
                return false
            }
            searchIndex = value.index(after: found)
        }
        return true
    }

    public static func normalize(_ value: String) -> String {
        // Avoid per-character filter allocation on long clipboard bodies.
        value
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: "\r", with: "")
    }
}
