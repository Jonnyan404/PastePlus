import Foundation

// MARK: - Settings

/// Default export container for region recordings.
public enum ScreenRecordFileFormat: String, Codable, Sendable, CaseIterable, Equatable {
    case mp4
    case gif

    public var displayName: String {
        switch self {
        case .mp4: return "MP4"
        case .gif: return "GIF"
        }
    }

    public var pathExtension: String { rawValue }
}

/// Capture / encode quality for MP4 (GIF always uses a low, memory-safe path).
public enum ScreenRecordQuality: String, Codable, Sendable, CaseIterable, Equatable {
    /// Near-native Retina pixels, higher bitrate, larger files.
    case high
    /// Downscaled + lower bitrate (previous default behavior).
    case low

    public var displayName: String {
        switch self {
        case .high: return L("高", "High")
        case .low: return L("低", "Low")
        }
    }

    /// Longest capture edge in pixels.
    public var mp4MaxEdge: Double {
        switch self {
        case .high: return 3840
        case .low: return 1920
        }
    }

    /// Approximate average bitrate: max(floor, width*height*bitsPerPixel).
    public var bitsPerPixel: Int {
        switch self {
        case .high: return 12
        case .low: return 4
        }
    }

    public var minimumBitrate: Int {
        switch self {
        case .high: return 8_000_000
        case .low: return 1_200_000
        }
    }

    /// Above 30 fps each frame gets a smaller share of the bitrate, so raise it by half
    /// (inter-frame prediction makes doubling unnecessary) to keep per-frame quality.
    public func averageBitrate(width: Int, height: Int, framesPerSecond: Int = 30) -> Int {
        let base = max(minimumBitrate, width * height * bitsPerPixel)
        return framesPerSecond > 30 ? base * 3 / 2 : base
    }
}

/// User-configurable region recording defaults.
public struct ScreenRecordSettings: Equatable, Sendable, Codable {
    public var durationSeconds: Double
    public var framesPerSecond: Int
    public var showsCursor: Bool
    public var showClickEffects: Bool
    public var showKeyHUD: Bool
    /// Default export format (also used by the pre-record popover).
    public var exportFormat: ScreenRecordFileFormat
    /// Directory for auto-save when `askOutputPathEveryTime` is false.
    public var outputDirectoryPath: String
    /// When true, always present a save panel after recording.
    public var askOutputPathEveryTime: Bool
    /// When true, show 3-2-1 before capture starts.
    public var countdownEnabled: Bool
    /// MP4 capture/encode quality (high ≈ native, low ≈ smaller).
    public var quality: ScreenRecordQuality
    /// Post-process MP4 recordings with automatic zoom / pan driven by clicks.
    public var autoZoomEnabled: Bool
    public var autoZoomIntensity: ScreenRecordAutoZoomIntensity
    public var autoZoomSensitivity: ScreenRecordAutoZoomSensitivity
    /// The one-line "try auto zoom" tip was closed or the feature was turned on.
    public var autoZoomTipDismissed: Bool
    /// Record what the Mac is playing into the MP4 (GIF has no sound).
    public var recordSystemAudio: Bool
    /// Record the default microphone into the MP4 (GIF has no sound).
    public var recordMicrophone: Bool

    public static let `default` = ScreenRecordSettings()

    public static let durationRange: ClosedRange<Double> = 1...1_800
    public static let durationSecondsRange: ClosedRange<Int> = 1...1_800
    public static let durationPresets: [Int] = [5, 10, 15, 30, 60, 120]
    /// 60 fps applies to MP4 only; GIF export is still capped at `gifMaxFPS`.
    public static let allowedFrameRates: [Int] = [10, 15, 24, 30, 60]
    public static let gifMaxEdge: Double = 800
    /// Legacy name — low quality edge (high uses `quality.mp4MaxEdge`).
    public static let mp4MaxEdge: Double = ScreenRecordQuality.low.mp4MaxEdge
    public static let gifMaxFPS: Int = 15
    /// Fixed pre-roll countdown length when enabled.
    public static let countdownSeconds: Int = 3

    public init(
        durationSeconds: Double = 5,
        framesPerSecond: Int = 15,
        showsCursor: Bool = true,
        showClickEffects: Bool = true,
        showKeyHUD: Bool = true,
        exportFormat: ScreenRecordFileFormat = .mp4,
        outputDirectoryPath: String = "",
        askOutputPathEveryTime: Bool = true,
        countdownEnabled: Bool = true,
        quality: ScreenRecordQuality = .high,
        autoZoomEnabled: Bool = false,
        autoZoomIntensity: ScreenRecordAutoZoomIntensity = .standard,
        autoZoomSensitivity: ScreenRecordAutoZoomSensitivity = .standard,
        autoZoomTipDismissed: Bool = false,
        recordSystemAudio: Bool = false,
        recordMicrophone: Bool = false
    ) {
        self.durationSeconds = Self.clampDuration(durationSeconds)
        self.framesPerSecond = Self.clampFPS(framesPerSecond)
        self.showsCursor = showsCursor
        self.showClickEffects = showClickEffects
        self.showKeyHUD = showKeyHUD
        self.exportFormat = exportFormat
        self.outputDirectoryPath = outputDirectoryPath
        self.askOutputPathEveryTime = askOutputPathEveryTime
        self.countdownEnabled = countdownEnabled
        self.quality = quality
        self.autoZoomEnabled = autoZoomEnabled
        self.autoZoomIntensity = autoZoomIntensity
        self.autoZoomSensitivity = autoZoomSensitivity
        self.autoZoomTipDismissed = autoZoomTipDismissed
        self.recordSystemAudio = recordSystemAudio
        self.recordMicrophone = recordMicrophone
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            durationSeconds: try container.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 5,
            framesPerSecond: try container.decodeIfPresent(Int.self, forKey: .framesPerSecond) ?? 15,
            showsCursor: try container.decodeIfPresent(Bool.self, forKey: .showsCursor) ?? true,
            showClickEffects: try container.decodeIfPresent(Bool.self, forKey: .showClickEffects) ?? true,
            showKeyHUD: try container.decodeIfPresent(Bool.self, forKey: .showKeyHUD) ?? true,
            exportFormat: try container.decodeIfPresent(ScreenRecordFileFormat.self, forKey: .exportFormat) ?? .mp4,
            outputDirectoryPath: try container.decodeIfPresent(String.self, forKey: .outputDirectoryPath) ?? "",
            askOutputPathEveryTime: try container.decodeIfPresent(Bool.self, forKey: .askOutputPathEveryTime) ?? true,
            countdownEnabled: try container.decodeIfPresent(Bool.self, forKey: .countdownEnabled) ?? true,
            quality: try container.decodeIfPresent(ScreenRecordQuality.self, forKey: .quality) ?? .high,
            autoZoomEnabled: try container.decodeIfPresent(Bool.self, forKey: .autoZoomEnabled) ?? false,
            autoZoomIntensity: try container.decodeIfPresent(
                ScreenRecordAutoZoomIntensity.self,
                forKey: .autoZoomIntensity
            ) ?? .standard,
            autoZoomSensitivity: try container.decodeIfPresent(
                ScreenRecordAutoZoomSensitivity.self,
                forKey: .autoZoomSensitivity
            ) ?? .standard,
            autoZoomTipDismissed: try container.decodeIfPresent(Bool.self, forKey: .autoZoomTipDismissed) ?? false,
            recordSystemAudio: try container.decodeIfPresent(Bool.self, forKey: .recordSystemAudio) ?? false,
            recordMicrophone: try container.decodeIfPresent(Bool.self, forKey: .recordMicrophone) ?? false
        )
    }

    public static func clampDuration(_ value: Double) -> Double {
        min(max(value, durationRange.lowerBound), durationRange.upperBound)
    }

    /// `3s` below one minute, `1:05` at 65s and above.
    public static func formatClock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        if total >= 60 {
            return String(format: "%d:%02d", total / 60, total % 60)
        }
        return "\(total)s"
    }

    public static func clampFPS(_ value: Int) -> Int {
        if allowedFrameRates.contains(value) {
            return value
        }
        // Nearest allowed rate.
        return allowedFrameRates.min(by: { abs($0 - value) < abs($1 - value) }) ?? 15
    }

    public static func estimatedFrameCount(durationSeconds: Double, framesPerSecond: Int) -> Int {
        let duration = clampDuration(durationSeconds)
        let fps = clampFPS(framesPerSecond)
        return max(1, Int((duration * Double(fps)).rounded(.up)))
    }

    public var estimatedFrameCount: Int {
        Self.estimatedFrameCount(durationSeconds: durationSeconds, framesPerSecond: framesPerSecond)
    }

    public var gifExportFPS: Int {
        min(framesPerSecond, Self.gifMaxFPS)
    }

    /// Sound is only written to MP4; GIF recordings stay silent whatever the switches say.
    public var capturesSystemAudio: Bool { recordSystemAudio && exportFormat == .mp4 }
    public var capturesMicrophone: Bool { recordMicrophone && exportFormat == .mp4 }

    /// Whether auto-save to a known directory is possible without a save panel.
    public var canAutoSaveWithoutPrompt: Bool {
        !askOutputPathEveryTime
    }

    private enum CodingKeys: String, CodingKey {
        case durationSeconds
        case framesPerSecond
        case showsCursor
        case showClickEffects
        case showKeyHUD
        case exportFormat
        case outputDirectoryPath
        case askOutputPathEveryTime
        case countdownEnabled
        case quality
        case autoZoomEnabled
        case autoZoomIntensity
        case autoZoomSensitivity
        case autoZoomTipDismissed
        case recordSystemAudio
        case recordMicrophone
    }
}

/// Approximate on-disk cost for a region recording. Capture RAM stays bounded either way.
public struct ScreenRecordStorageEstimate: Equatable, Sendable {
    public var bytes: Int64
    public var isGIFTemp: Bool

    public static let largeThresholdBytes: Int64 = 1_000_000_000

    public init(bytes: Int64, isGIFTemp: Bool) {
        self.bytes = max(0, bytes)
        self.isGIFTemp = isGIFTemp
    }

    public var isLarge: Bool { bytes >= Self.largeThresholdBytes }

    public var byteLabel: String { Self.formatBytes(bytes) }

    public var caption: String {
        L("约占用 \(byteLabel)", "Est. \(byteLabel)")
    }

    public static func estimate(
        settings: ScreenRecordSettings,
        pointWidth: Double,
        pointHeight: Double,
        backingScale: Double
    ) -> ScreenRecordStorageEstimate {
        estimate(
            durationSeconds: settings.durationSeconds,
            framesPerSecond: settings.framesPerSecond,
            format: settings.exportFormat,
            quality: settings.quality,
            pointWidth: pointWidth,
            pointHeight: pointHeight,
            backingScale: backingScale
        )
    }

    public static func estimate(
        durationSeconds: Double,
        framesPerSecond: Int,
        format: ScreenRecordFileFormat,
        quality: ScreenRecordQuality,
        pointWidth: Double,
        pointHeight: Double,
        backingScale: Double
    ) -> ScreenRecordStorageEstimate {
        let duration = ScreenRecordSettings.clampDuration(durationSeconds)
        let native = ScreenCaptureGeometry.nativePixelSize(
            pointWidth: pointWidth,
            pointHeight: pointHeight,
            backingScale: backingScale
        )
        switch format {
        case .gif:
            let fps = min(
                ScreenRecordSettings.clampFPS(framesPerSecond),
                ScreenRecordSettings.gifMaxFPS
            )
            let frames = max(1, Int((duration * Double(fps)).rounded(.up)))
            let fit = ScreenRecordExportScale.fit(
                width: Double(native.width),
                height: Double(native.height),
                maxEdge: ScreenRecordSettings.gifMaxEdge
            )
            let pixels = Int64(max(fit.width, 1)) * Int64(max(fit.height, 1))
            return ScreenRecordStorageEstimate(bytes: Int64(frames) * pixels * 4, isGIFTemp: true)
        case .mp4:
            let fit = ScreenRecordExportScale.fit(
                width: Double(native.width),
                height: Double(native.height),
                maxEdge: quality.mp4MaxEdge
            )
            let bitrate = quality.averageBitrate(
                width: max(fit.width, 2),
                height: max(fit.height, 2),
                framesPerSecond: ScreenRecordSettings.clampFPS(framesPerSecond)
            )
            let bytes = Int64((Double(bitrate) / 8.0 * duration).rounded())
            return ScreenRecordStorageEstimate(bytes: bytes, isGIFTemp: false)
        }
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let value = max(bytes, 0)
        let kib: Int64 = 1024
        let mib = kib * 1024
        let gib = mib * 1024
        if value >= gib {
            let gb = Double(value) / Double(gib)
            return String(format: "%.1f GB", (gb * 10).rounded() / 10)
        }
        if value >= mib {
            return "\(max(Int((Double(value) / Double(mib)).rounded()), 1)) MB"
        }
        if value >= kib {
            return "\(max(Int((Double(value) / Double(kib)).rounded()), 1)) KB"
        }
        return "\(value) B"
    }
}

// MARK: - Geometry

public enum ScreenCaptureGeometry {
    /// 冻结帧/流的像素尺寸：屏幕点数 × backing scale，不使用 SCDisplay 的逻辑尺寸。
    public static func nativePixelSize(
        pointWidth: Double,
        pointHeight: Double,
        backingScale: Double
    ) -> (width: Int, height: Int) {
        let scale = max(backingScale, 0)
        return (
            width: max(2, Int((pointWidth * scale).rounded())),
            height: max(2, Int((pointHeight * scale).rounded()))
        )
    }

    /// SCStream / CGImage top-left crop rect in display-local points (or pixels when scaled).
    public static func sourceRect(
        selection: ScreenshotRect,
        screenFrame: (minX: Double, minY: Double, width: Double, height: Double)
    ) -> (x: Double, y: Double, width: Double, height: Double) {
        let sel = selection.standardized
        let x = sel.minX - screenFrame.minX
        let y = (screenFrame.minY + screenFrame.height) - sel.maxY
        return (x, y, sel.width, sel.height)
    }

    /// Map global AppKit point into selection-local top-left coordinates (y down).
    public static func selectionLocalPoint(
        globalX: Double,
        globalY: Double,
        selection: ScreenshotRect
    ) -> (x: Double, y: Double)? {
        let sel = selection.standardized
        guard sel.contains(x: globalX, y: globalY) else {
            return nil
        }
        let localX = globalX - sel.minX
        // AppKit Y up → content Y down.
        let localY = sel.maxY - globalY
        return (localX, localY)
    }
}

// MARK: - Click pulses

public enum ScreenRecordClickButton: String, Equatable, Sendable, Codable {
    case left
    case right
}

public struct ScreenRecordClickPulse: Equatable, Sendable, Identifiable {
    public var id: UUID
    /// Selection-local top-left coordinates (points).
    public var x: Double
    public var y: Double
    public var button: ScreenRecordClickButton
    public var startedAt: TimeInterval

    public static let lifetime: TimeInterval = 0.22

    public init(
        id: UUID = UUID(),
        x: Double,
        y: Double,
        button: ScreenRecordClickButton,
        startedAt: TimeInterval
    ) {
        self.id = id
        self.x = x
        self.y = y
        self.button = button
        self.startedAt = startedAt
    }

    /// 0…1 animation progress; nil when expired.
    public func progress(at time: TimeInterval) -> Double? {
        let elapsed = time - startedAt
        guard elapsed >= 0, elapsed <= Self.lifetime else {
            return nil
        }
        return min(max(elapsed / Self.lifetime, 0), 1)
    }
}

public enum ScreenRecordClickPulseLogic {
    public static func active(
        pulses: [ScreenRecordClickPulse],
        at time: TimeInterval
    ) -> [(pulse: ScreenRecordClickPulse, progress: Double)] {
        pulses.compactMap { pulse in
            guard let progress = pulse.progress(at: time) else { return nil }
            return (pulse, progress)
        }
    }

    /// Radius grows; opacity fades.
    public static func ringRadius(progress: Double, maxRadius: Double = 22) -> Double {
        maxRadius * (0.25 + 0.75 * progress)
    }

    public static func ringOpacity(progress: Double) -> Double {
        max(0, 0.75 * (1 - progress))
    }
}

// MARK: - Key HUD

public struct ScreenRecordKeyChip: Equatable, Sendable, Identifiable {
    public var id: UUID
    public var label: String
    public var startedAt: TimeInterval

    public static let lifetime: TimeInterval = 1.0
    public static let maxVisible = 5

    public init(id: UUID = UUID(), label: String, startedAt: TimeInterval) {
        self.id = id
        self.label = label
        self.startedAt = startedAt
    }

    public func opacity(at time: TimeInterval) -> Double? {
        let elapsed = time - startedAt
        guard elapsed >= 0, elapsed <= Self.lifetime else {
            return nil
        }
        if elapsed < Self.lifetime - 0.2 {
            return 1
        }
        return max(0, (Self.lifetime - elapsed) / 0.2)
    }
}

public enum ScreenRecordKeyHUDLogic {
    /// Session control keys that should not appear in the HUD.
    public static let suppressedKeyCodes: Set<UInt16> = [
        53, // Escape
        49  // Space (stop recording)
    ]

    /// Only Command / Option / Control make an ordinary key worth showing. Shift alone types capital
    /// letters and symbols (passwords included), so it must never reveal printable keys; Shift still
    /// appears in the label when it is combined with one of these or with a navigation key.
    public static func hasMeaningfulModifier(command: Bool, option: Bool, control: Bool) -> Bool {
        command || option || control
    }

    public static func shouldDisplay(
        keyCode: UInt16,
        isModifierOnly: Bool,
        hasMeaningfulModifier: Bool = false
    ) -> Bool {
        if isModifierOnly { return false }
        if suppressedKeyCodes.contains(keyCode) { return false }
        // Unmodified printable keys can contain passwords or other demo input. Keep only
        // navigation/editing/function keys unless a real modifier was pressed.
        if hasMeaningfulModifier { return true }
        return [36, 76, 48, 51, 117, 123, 124, 125, 126,
                122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
            .contains(keyCode)
    }

    public static func append(
        chips: [ScreenRecordKeyChip],
        label: String,
        at time: TimeInterval
    ) -> [ScreenRecordKeyChip] {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return chips }
        var next = chips.filter { $0.opacity(at: time) != nil }
        next.append(ScreenRecordKeyChip(label: trimmed, startedAt: time))
        if next.count > ScreenRecordKeyChip.maxVisible {
            next.removeFirst(next.count - ScreenRecordKeyChip.maxVisible)
        }
        return next
    }

    public static func visible(
        chips: [ScreenRecordKeyChip],
        at time: TimeInterval
    ) -> [(chip: ScreenRecordKeyChip, opacity: Double)] {
        chips.compactMap { chip in
            guard let opacity = chip.opacity(at: time) else { return nil }
            return (chip, opacity)
        }
    }

    /// Bottom-left layout in selection-local top-left coordinates.
    public static func layout(
        chipCount: Int,
        selectionWidth: Double,
        selectionHeight: Double
    ) -> (originX: Double, originYFromBottom: Double, chipHeight: Double, spacing: Double) {
        let shortSide = min(selectionWidth, selectionHeight)
        let chipHeight = min(max(shortSide * 0.06, 18), 28)
        let spacing = 6.0
        let margin = 12.0
        return (margin, margin, chipHeight, spacing)
    }
}

// MARK: - Export scale helpers

public enum ScreenRecordExportScale {
    public static func fit(
        width: Double,
        height: Double,
        maxEdge: Double
    ) -> (width: Int, height: Int, scale: Double) {
        let w = max(width, 1)
        let h = max(height, 1)
        let longest = max(w, h)
        let scale = longest > maxEdge ? maxEdge / longest : 1
        let outW = max(1, Int((w * scale).rounded()))
        let outH = max(1, Int((h * scale).rounded()))
        // H.264 prefers even dimensions.
        return (outW - outW % 2, outH - outH % 2, scale)
    }
}
