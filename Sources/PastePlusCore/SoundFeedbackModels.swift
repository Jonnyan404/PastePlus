import Foundation

public enum SoundFeedbackEvent: String, Codable, CaseIterable, Hashable, Identifiable, Sendable, CodingKeyRepresentable {
    case clipboardCopy
    case clipboardPaste
    case screenshotComplete
    case recordingStart
    case recordingStop

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .clipboardCopy:
            return L("复制入库", "Clipboard Copy")
        case .clipboardPaste:
            return L("粘贴完成", "Paste Completed")
        case .screenshotComplete:
            return L("截图完成", "Screenshot Completed")
        case .recordingStart:
            return L("录屏开始", "Recording Started")
        case .recordingStop:
            return L("录屏结束", "Recording Stopped")
        }
    }

    public var cooldownInterval: Double {
        switch self {
        case .clipboardCopy:
            return 0.25
        case .clipboardPaste, .screenshotComplete, .recordingStart, .recordingStop:
            return 0.15
        }
    }

    public var fallbackSystemSoundName: String {
        switch self {
        case .clipboardCopy:
            return "Tink"
        case .clipboardPaste:
            return "Pop"
        case .screenshotComplete:
            return "Glass"
        case .recordingStart:
            return "Tink"
        case .recordingStop:
            return "Morse"
        }
    }

    public var defaultChoice: SoundChoice {
        switch self {
        case .clipboardCopy:
            return .system(name: "Tink")
        case .clipboardPaste:
            return .system(name: "Pop")
        case .screenshotComplete:
            return .coreAudioSystem(fileName: "Screen Capture.aif")
        case .recordingStart:
            return .coreAudioSystem(fileName: "begin_record.caf")
        case .recordingStop:
            return .coreAudioSystem(fileName: "end_record.caf")
        }
    }

    public var suppressedDuringRecording: Bool {
        switch self {
        case .clipboardCopy, .clipboardPaste, .screenshotComplete:
            return true
        case .recordingStart, .recordingStop:
            return false
        }
    }
}

public enum SoundChoice: Codable, Equatable, Hashable, Sendable {
    case none
    case system(name: String)
    case coreAudioSystem(fileName: String)
    case userSound(fileName: String)

    private enum CodingKeys: String, CodingKey {
        case kind
        case value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "none"
        let value = try container.decodeIfPresent(String.self, forKey: .value)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        switch kind {
        case "none":
            self = .none
        case "system":
            if let value, !value.isEmpty {
                self = .system(name: value)
            } else {
                self = .none
            }
        case "coreAudioSystem":
            if let value, !value.isEmpty {
                self = .coreAudioSystem(fileName: value)
            } else {
                self = .none
            }
        case "userSound":
            if let value, !value.isEmpty {
                self = .userSound(fileName: value)
            } else {
                self = .none
            }
        default:
            self = .none
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try container.encode("none", forKey: .kind)
        case let .system(name):
            try container.encode("system", forKey: .kind)
            try container.encode(name, forKey: .value)
        case let .coreAudioSystem(fileName):
            try container.encode("coreAudioSystem", forKey: .kind)
            try container.encode(fileName, forKey: .value)
        case let .userSound(fileName):
            try container.encode("userSound", forKey: .kind)
            try container.encode(fileName, forKey: .value)
        }
    }
}

public struct CoreAudioSoundEntry: Equatable, Hashable, Sendable {
    public let fileName: String
    public let titleZh: String
    public let titleEn: String
    public let fallbackSystemSoundName: String

    public init(
        fileName: String,
        titleZh: String,
        titleEn: String,
        fallbackSystemSoundName: String
    ) {
        self.fileName = fileName
        self.titleZh = titleZh
        self.titleEn = titleEn
        self.fallbackSystemSoundName = fallbackSystemSoundName
    }

    public var displayName: String {
        L(titleZh, titleEn)
    }

    public var choice: SoundChoice {
        .coreAudioSystem(fileName: fileName)
    }
}

public enum SoundFeedbackCatalogSpec {
    public static let systemSoundsDirectoryPath = "/System/Library/Sounds"
    public static let localLibrarySoundsDirectoryPath = "/Library/Sounds"
    public static let coreAudioDirectoryPath =
        "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system"

    public static let coreAudioWhitelist: [CoreAudioSoundEntry] = [
        CoreAudioSoundEntry(
            fileName: "Screen Capture.aif",
            titleZh: "系统截屏快门",
            titleEn: "Screen Capture",
            fallbackSystemSoundName: "Glass"
        ),
        CoreAudioSoundEntry(
            fileName: "Shutter.aif",
            titleZh: "相机快门",
            titleEn: "Camera Shutter",
            fallbackSystemSoundName: "Glass"
        ),
        CoreAudioSoundEntry(
            fileName: "begin_record.caf",
            titleZh: "录屏开始音",
            titleEn: "Start Recording",
            fallbackSystemSoundName: "Tink"
        ),
        CoreAudioSoundEntry(
            fileName: "end_record.caf",
            titleZh: "录屏结束音",
            titleEn: "Stop Recording",
            fallbackSystemSoundName: "Morse"
        )
    ]

    public static let supportedExtensions: Set<String> = [
        "aiff", "aif", "wav", "caf", "m4a", "mp3"
    ]

    public static func coreAudioEntry(for fileName: String) -> CoreAudioSoundEntry? {
        coreAudioWhitelist.first { $0.fileName == fileName }
    }
}

public struct SoundFeedbackSettings: Codable, Equatable, Sendable {
    public static let defaultVolume: Double = 0.5
    public static let `default` = SoundFeedbackSettings()

    public var isEnabled: Bool
    public var volume: Double
    public var eventSounds: [SoundFeedbackEvent: SoundChoice]

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case volume
        case eventSounds
    }

    public static func defaultEventSounds() -> [SoundFeedbackEvent: SoundChoice] {
        var result: [SoundFeedbackEvent: SoundChoice] = [:]
        for event in SoundFeedbackEvent.allCases {
            result[event] = event.defaultChoice
        }
        return result
    }

    public init(
        isEnabled: Bool = false,
        volume: Double = SoundFeedbackSettings.defaultVolume,
        eventSounds: [SoundFeedbackEvent: SoundChoice] = SoundFeedbackSettings.defaultEventSounds()
    ) {
        self.isEnabled = isEnabled
        self.volume = Self.clampVolume(volume)
        self.eventSounds = Self.normalizedEventSounds(eventSounds)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        let decodedVolume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? Self.defaultVolume
        volume = Self.clampVolume(decodedVolume)

        var resolved = Self.defaultEventSounds()
        if let rawMap = try? container.decodeIfPresent([String: SoundChoice].self, forKey: .eventSounds) {
            for (rawKey, choice) in rawMap {
                guard let event = SoundFeedbackEvent(rawValue: rawKey) else { continue }
                resolved[event] = choice
            }
        }
        eventSounds = resolved
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(Self.clampVolume(volume), forKey: .volume)
        var rawMap: [String: SoundChoice] = [:]
        for event in SoundFeedbackEvent.allCases {
            rawMap[event.rawValue] = choice(for: event)
        }
        try container.encode(rawMap, forKey: .eventSounds)
    }

    public func choice(for event: SoundFeedbackEvent) -> SoundChoice {
        eventSounds[event] ?? event.defaultChoice
    }

    public mutating func setChoice(_ choice: SoundChoice, for event: SoundFeedbackEvent) {
        eventSounds[event] = choice
    }

    public func clamped() -> SoundFeedbackSettings {
        SoundFeedbackSettings(
            isEnabled: isEnabled,
            volume: Self.clampVolume(volume),
            eventSounds: Self.normalizedEventSounds(eventSounds)
        )
    }

    private static func clampVolume(_ value: Double) -> Double {
        guard value.isFinite else { return defaultVolume }
        return min(max(value, 0.0), 1.0)
    }

    private static func normalizedEventSounds(
        _ input: [SoundFeedbackEvent: SoundChoice]
    ) -> [SoundFeedbackEvent: SoundChoice] {
        var result = defaultEventSounds()
        for event in SoundFeedbackEvent.allCases {
            if let choice = input[event] {
                result[event] = choice
            }
        }
        return result
    }
}

public enum SoundFeedbackResolution {
    public static func fallbackChoice(
        for choice: SoundChoice,
        event: SoundFeedbackEvent
    ) -> SoundChoice? {
        switch choice {
        case let .coreAudioSystem(fileName):
            let fallbackName = SoundFeedbackCatalogSpec.coreAudioEntry(for: fileName)?.fallbackSystemSoundName
                ?? event.fallbackSystemSoundName
            return .system(name: fallbackName)
        case .none, .system, .userSound:
            return nil
        }
    }
}

public struct SoundFeedbackCooldownTracker: Equatable, Sendable {
    private var lastPlayedAt: [SoundFeedbackEvent: Double] = [:]

    public init() {}

    public mutating func shouldPlay(
        event: SoundFeedbackEvent,
        now: Double,
        isRecordingSuppressed: Bool
    ) -> Bool {
        if isRecordingSuppressed && event.suppressedDuringRecording {
            return false
        }
        if let previous = lastPlayedAt[event], now - previous < event.cooldownInterval {
            return false
        }
        lastPlayedAt[event] = now
        return true
    }

    public mutating func reset() {
        lastPlayedAt.removeAll()
    }
}
