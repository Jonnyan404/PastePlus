#if PASTEPLUS_DEBUG_TOOLS
import Foundation

/// Dynamic JSON value for JSON-RPC 2.0 NDJSON local control plane messages.
public enum ControlJSONValue: Equatable, Sendable, Codable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([ControlJSONValue])
    case object([String: ControlJSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([ControlJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: ControlJSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let value): return Int(value)
        case .double(let value): return Int(value)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        default: return nil
        }
    }

    public var arrayValue: [ControlJSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: ControlJSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }
}

public struct ControlRPCRequest: Equatable, Sendable, Codable {
    public var jsonrpc: String
    /// JSON-RPC 2.0 允许字符串或数字 id，响应原样带回。
    public var id: ControlJSONValue?
    public var token: String?
    public var method: String
    public var params: [String: ControlJSONValue]?

    public init(
        jsonrpc: String = "2.0",
        id: ControlJSONValue? = .string(UUID().uuidString),
        token: String? = nil,
        method: String,
        params: [String: ControlJSONValue]? = nil
    ) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.token = token
        self.method = method
        self.params = params
    }
}

public struct ControlRPCError: Equatable, Sendable, Codable {
    public var code: Int
    public var message: String

    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }

    public static let parseError = -32700
    public static let invalidRequest = -32600
    public static let methodNotFound = -32601
    public static let invalidParams = -32602
    public static let internalError = -32603
    public static let unauthorized = -32001
    public static let forbidden = -32003
}

public struct ControlRPCResponse: Equatable, Sendable, Codable {
    public var jsonrpc: String
    public var id: ControlJSONValue?
    public var result: ControlJSONValue?
    public var error: ControlRPCError?

    public init(
        jsonrpc: String = "2.0",
        id: ControlJSONValue? = nil,
        result: ControlJSONValue? = nil,
        error: ControlRPCError? = nil
    ) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.result = result
        self.error = error
    }

    public static func success(id: ControlJSONValue?, result: ControlJSONValue) -> ControlRPCResponse {
        ControlRPCResponse(id: id, result: result, error: nil)
    }

    public static func failure(id: ControlJSONValue?, code: Int, message: String) -> ControlRPCResponse {
        ControlRPCResponse(id: id, result: nil, error: ControlRPCError(code: code, message: message))
    }
}

/// Pure-core secret redactor applied before returning clipboard text to external Agent/CLI callers.
public enum SecretRedactor {
    private struct Rule: Sendable {
        let pattern: String
        let replacement: String
        /// 用于可见性匹配检查的替换文本：去掉敏感片段本身，且不引入 `[REDACTED:...]` 占位词。
        let strippedReplacement: String
        let options: NSRegularExpression.Options
    }

    private static let rules: [Rule] = [
        Rule(
            // 没有 END 标记（被截断的片段）时一直遮到文本末尾。
            pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----(?:[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----|[\s\S]*\z)"#,
            replacement: "[REDACTED:PRIVATE_KEY]",
            strippedReplacement: " ",
            options: []
        ),
        Rule(
            pattern: #"(?i)\bBearer\s+[A-Za-z0-9\-._~+/]+=*\b"#,
            replacement: "Bearer [REDACTED:TOKEN]",
            strippedReplacement: "Bearer ",
            options: []
        ),
        Rule(
            pattern: #"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#,
            replacement: "[REDACTED:JWT]",
            strippedReplacement: " ",
            options: []
        ),
        Rule(
            pattern: #"\b(?:sk-(?:proj-|ant-)?[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16})\b"#,
            replacement: "[REDACTED:API_KEY]",
            strippedReplacement: " ",
            options: []
        )
    ]

    public static func redact(_ text: String) -> (text: String, didRedact: Bool) {
        applyRules(to: text, stripped: false)
    }

    private static func applyRules(to text: String, stripped: Bool) -> (text: String, didRedact: Bool) {
        var current = text
        var didRedact = false
        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: rule.options) else {
                continue
            }
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            let updated = regex.stringByReplacingMatches(
                in: current,
                options: [],
                range: range,
                withTemplate: stripped ? rule.strippedReplacement : rule.replacement
            )
            if updated != current {
                current = updated
                didRedact = true
            }
        }
        return (current, didRedact)
    }

    /// 给外部调用方的剪贴板搜索结果摘要。
    ///
    /// 先对全文脱敏再截断，避免截断位置把密钥切成规则认不出的残片；
    /// 含密钥的条目只有在剔除敏感片段后的可见内容或来源应用名仍能命中查询时才返回，
    /// 避免调用方借助逐字符查询或 `[REDACTED:...]` 占位词子序列试探出密钥。返回 nil 表示不应返回这条记录。
    public static func searchResultPreview(
        fullText: String,
        query: String,
        sourceApplicationName: String?,
        limit: Int = 240
    ) -> (text: String, didRedact: Bool)? {
        let redacted = redact(fullText)
        let normalizedQuery = FuzzySearch.normalize(query)
        if redacted.didRedact, !normalizedQuery.isEmpty {
            let visibleOnly = applyRules(to: fullText, stripped: true).text
            let visibleMatch = FuzzySearch.matches(normalizedQuery, in: FuzzySearch.normalize(visibleOnly))
                || FuzzySearch.matchesSourceApplication(normalizedQuery, name: sourceApplicationName)
            guard visibleMatch else { return nil }
        }
        return (String(redacted.text.prefix(max(0, limit))), redacted.didRedact)
    }
}
#endif
