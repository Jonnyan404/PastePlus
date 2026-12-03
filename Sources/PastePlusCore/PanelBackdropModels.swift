import Foundation

/// User configuration for the custom panel backdrop image.
/// Only the archived file name (inside `custom-backdrop/`) is stored here so large images
/// never bloat the SQLite / JSON settings store.
public struct PanelBackdropSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var imageFileName: String?
    /// Monotonically incremented whenever a new image is imported so caches invalidate even when
    /// the replacement file shares the same `source.<ext>` file name.
    public var imageRevision: Int
    /// Backdrop visibility strength in `0...1` (higher = more image visible, lower theme scrim).
    public var imageIntensity: Double
    /// Vertical crop anchor in `0...1` (`0` = top edge, `0.5` = center, `1` = bottom edge).
    public var verticalPosition: Double
    /// Optional Gaussian blur radius in points (`0...20`) baked into the cached bitmap.
    public var blurRadius: Double

    public static let `default` = PanelBackdropSettings()

    public init(
        enabled: Bool = false,
        imageFileName: String? = nil,
        imageRevision: Int = 0,
        imageIntensity: Double = 0.45,
        verticalPosition: Double = 0.5,
        blurRadius: Double = 0.0
    ) {
        self.enabled = enabled
        let trimmed = imageFileName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.imageFileName = (trimmed?.isEmpty == false) ? trimmed : nil
        self.imageRevision = max(0, imageRevision)
        self.imageIntensity = PanelBackdropPolicy.clampedIntensity(imageIntensity)
        self.verticalPosition = PanelBackdropPolicy.clampedVerticalPosition(verticalPosition)
        self.blurRadius = PanelBackdropPolicy.clampedBlurRadius(blurRadius)
    }

    public var hasImage: Bool {
        imageFileName?.isEmpty == false
    }

    public var isActive: Bool {
        enabled && hasImage
    }

    public func clamped() -> PanelBackdropSettings {
        PanelBackdropSettings(
            enabled: enabled,
            imageFileName: imageFileName,
            imageRevision: imageRevision,
            imageIntensity: imageIntensity,
            verticalPosition: verticalPosition,
            blurRadius: blurRadius
        )
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case imageFileName
        case imageRevision
        case imageIntensity
        case verticalPosition
        case blurRadius
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let imageFileName = try container.decodeIfPresent(String.self, forKey: .imageFileName)
        let imageRevision = try container.decodeIfPresent(Int.self, forKey: .imageRevision) ?? 0
        let imageIntensity = try container.decodeIfPresent(Double.self, forKey: .imageIntensity) ?? 0.45
        let verticalPosition = try container.decodeIfPresent(Double.self, forKey: .verticalPosition) ?? 0.5
        let blurRadius = try container.decodeIfPresent(Double.self, forKey: .blurRadius) ?? 0.0
        self.init(
            enabled: enabled,
            imageFileName: imageFileName,
            imageRevision: imageRevision,
            imageIntensity: imageIntensity,
            verticalPosition: verticalPosition,
            blurRadius: blurRadius
        )
    }
}

/// Top-left-origin pixel crop rectangle computed in pure core code.
public struct PanelBackdropCropRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let zero = PanelBackdropCropRect(x: 0, y: 0, width: 0, height: 0)

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Deterministic cache key for the preprocessed panel-sized backdrop bitmap.
public struct PanelBackdropCacheKey: Hashable, Equatable, Sendable {
    public var imageRevision: Int
    public var imageFileName: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var verticalPositionMilli: Int
    public var blurRadiusTenths: Int

    public init(
        settings: PanelBackdropSettings,
        pixelWidth: Int,
        pixelHeight: Int
    ) {
        self.imageRevision = max(0, settings.imageRevision)
        self.imageFileName = settings.imageFileName ?? ""
        self.pixelWidth = max(1, pixelWidth)
        self.pixelHeight = max(1, pixelHeight)
        self.verticalPositionMilli = Int((PanelBackdropPolicy.clampedVerticalPosition(settings.verticalPosition) * 1000).rounded())
        self.blurRadiusTenths = Int((PanelBackdropPolicy.clampedBlurRadius(settings.blurRadius) * 10).rounded())
    }
}

public enum PanelBackdropPolicy {
    public static let intensityRange: ClosedRange<Double> = 0.0...1.0
    public static let verticalPositionRange: ClosedRange<Double> = 0.0...1.0
    public static let blurRadiusRange: ClosedRange<Double> = 0.0...20.0

    public static func clampedIntensity(_ value: Double) -> Double {
        guard value.isFinite else { return 0.45 }
        return min(max(value, intensityRange.lowerBound), intensityRange.upperBound)
    }

    public static func clampedVerticalPosition(_ value: Double) -> Double {
        guard value.isFinite else { return 0.5 }
        return min(max(value, verticalPositionRange.lowerBound), verticalPositionRange.upperBound)
    }

    public static func clampedBlurRadius(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(max(value, blurRadiusRange.lowerBound), blurRadiusRange.upperBound)
    }

    /// Theme scrim opacity applied on top of a clothesline card or floating toolbar slice.
    /// Higher `intensity` lowers the scrim so more of the image shows through while keeping a
    /// safe readability floor for both light and dark themes.
    public static func scrimOpacity(
        intensity: Double,
        isDark: Bool,
        reduceTransparency: Bool = false
    ) -> Double {
        if reduceTransparency { return 1.0 }
        let t = clampedIntensity(intensity)
        return isDark ? (0.88 - t * 0.44) : (0.90 - t * 0.42)
    }

    /// Base container scrim opacity for the standard horizontal card bar panel.
    public static func cardBarPanelScrimOpacity(
        intensity: Double,
        isDark: Bool,
        reduceTransparency: Bool = false
    ) -> Double {
        if reduceTransparency { return 1.0 }
        let t = clampedIntensity(intensity)
        return isDark ? (0.82 - t * 0.46) : (0.84 - t * 0.44)
    }

    /// Card fill opacity inside the standard horizontal card bar when a panel backdrop is active.
    public static func cardBarCardScrimOpacity(
        intensity: Double,
        isDark: Bool,
        reduceTransparency: Bool = false
    ) -> Double {
        if reduceTransparency { return 1.0 }
        let t = clampedIntensity(intensity)
        return isDark ? (0.90 - t * 0.26) : (0.92 - t * 0.24)
    }

    /// Computes an `aspectFill` crop rectangle in source pixel coordinates (top-left origin).
    /// When the source image is taller than the target strip (the common case for 16:9 / portrait
    /// images inside a wide horizontal panel), `verticalPosition` pans between the top (`0`) and
    /// bottom (`1`) of the image. When the source is wider than the target, it crops horizontally
    /// centered.
    public static func aspectFillCropRect(
        sourceWidth: Double,
        sourceHeight: Double,
        targetWidth: Double,
        targetHeight: Double,
        verticalPosition: Double
    ) -> PanelBackdropCropRect {
        guard sourceWidth > 0, sourceHeight > 0, targetWidth > 0, targetHeight > 0 else {
            return .zero
        }
        let sourceAspect = sourceWidth / sourceHeight
        let targetAspect = targetWidth / targetHeight
        if sourceAspect < targetAspect {
            let cropWidth = sourceWidth
            let cropHeight = min(sourceHeight, sourceWidth / targetAspect)
            let maxOffsetY = max(0, sourceHeight - cropHeight)
            let y = maxOffsetY * clampedVerticalPosition(verticalPosition)
            return PanelBackdropCropRect(x: 0, y: y, width: cropWidth, height: cropHeight)
        } else {
            let cropHeight = sourceHeight
            let cropWidth = min(sourceWidth, sourceHeight * targetAspect)
            let x = max(0, (sourceWidth - cropWidth) * 0.5)
            return PanelBackdropCropRect(x: x, y: 0, width: cropWidth, height: cropHeight)
        }
    }

    /// Produces a safe archive file name (`source.<ext>`) for a user-selected image extension.
    public static func sanitizedSourceFileName(forExtension rawExtension: String) -> String {
        let filtered = rawExtension
            .lowercased()
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let ext = filtered.isEmpty ? "png" : String(filtered.prefix(8))
        return "source.\(ext)"
    }
}
