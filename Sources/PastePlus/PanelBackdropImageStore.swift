import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import PastePlusCore

private struct PanelBackdropRenderOutput: Sendable {
    let cgImage: CGImage
    let sourcePixelSize: CGSize
}

/// Off-main-actor image decoder, aspect-fill cropper, scaler, and optional Gaussian blur baker.
private enum PanelBackdropImageRenderer {
    private static let ciContext = CIContext(options: [
        .cacheIntermediates: false,
    ])

    static func render(
        sourceURL: URL,
        targetPixelWidth: Int,
        targetPixelHeight: Int,
        verticalPosition: Double,
        blurRadiusPixels: Double
    ) -> PanelBackdropRenderOutput? {
        guard targetPixelWidth > 0, targetPixelHeight > 0 else { return nil }
        guard let imageSource = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              CGImageSourceGetCount(imageSource) > 0
        else {
            return nil
        }

        // Decode with EXIF orientation applied and a generous pixel ceiling so huge images
        // (e.g. 50MP photos) never blow up memory during preprocessing.
        let maxDecodeEdge = max(4096, max(targetPixelWidth, targetPixelHeight) * 2)
        let decodeOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDecodeEdge,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let oriented = CGImageSourceCreateThumbnailAtIndex(
            imageSource,
            0,
            decodeOptions as CFDictionary
        ) else {
            return nil
        }

        let sourceWidth = Double(oriented.width)
        let sourceHeight = Double(oriented.height)
        let crop = PanelBackdropPolicy.aspectFillCropRect(
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            targetWidth: Double(targetPixelWidth),
            targetHeight: Double(targetPixelHeight),
            verticalPosition: verticalPosition
        )
        let bounds = CGRect(x: 0, y: 0, width: oriented.width, height: oriented.height)
        let cropRect = CGRect(
            x: floor(crop.x),
            y: floor(crop.y),
            width: max(1, ceil(crop.width)),
            height: max(1, ceil(crop.height))
        ).intersection(bounds)
        guard !cropRect.isEmpty, let cropped = oriented.cropping(to: cropRect) else {
            return nil
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(
            data: nil,
            width: targetPixelWidth,
            height: targetPixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: targetPixelWidth, height: targetPixelHeight))
        guard let scaled = context.makeImage() else {
            return nil
        }

        var finalImage = scaled
        if blurRadiusPixels > 0.05 {
            let input = CIImage(cgImage: scaled)
            let extent = input.extent
            let blurred = input
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadiusPixels])
                .cropped(to: extent)
            if let baked = ciContext.createCGImage(blurred, from: extent) {
                finalImage = baked
            }
        }

        return PanelBackdropRenderOutput(
            cgImage: finalImage,
            sourcePixelSize: CGSize(width: sourceWidth, height: sourceHeight)
        )
    }

    static func canDecodeImage(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return false
        }
        return CGImageSourceGetCount(source) > 0
    }
}

/// Manages the archived custom backdrop source image on disk and a single preprocessed bitmap
/// in memory sized to the active panel viewport. All cards and floating toolbars share this
/// one cached `NSImage` with zero per-scroll decoding or rebuilding.
@MainActor
final class PanelBackdropImageStore: ObservableObject {
    static let shared = PanelBackdropImageStore()

    @Published private(set) var settings: PanelBackdropSettings = .default
    @Published private(set) var cachedImage: NSImage?
    @Published private(set) var cachedPointSize: CGSize = .zero
    @Published private(set) var previewImage: NSImage?
    @Published private(set) var sourcePixelSize: CGSize?
    @Published private(set) var isRendering = false
    @Published private(set) var lastErrorMessage: String?

    private var cachedKey: PanelBackdropCacheKey?
    private var inFlightKey: PanelBackdropCacheKey?
    private var renderTask: Task<Void, Never>?
    private var lastViewportSize: CGSize = .zero
    private var lastDisplayScale: CGFloat = 2.0

    private var previewCachedKey: PanelBackdropCacheKey?
    private var previewInFlightKey: PanelBackdropCacheKey?
    private var previewTask: Task<Void, Never>?
    private var lastPreviewSize: CGSize = .zero
    private var lastPreviewScale: CGFloat = 2.0

    private init() {}

    /// True when the user enabled a custom backdrop and a preprocessed bitmap is ready to draw.
    var isActive: Bool {
        settings.isActive && cachedImage != nil
    }

    func updateSettings(_ next: PanelBackdropSettings) {
        let clamped = next.clamped()
        guard clamped != settings else { return }
        settings = clamped
        lastErrorMessage = nil

        if !clamped.hasImage {
            clearAllCaches()
            return
        }

        if clamped.enabled {
            if lastViewportSize.width >= 8, lastViewportSize.height >= 8 {
                prepare(viewportSize: lastViewportSize, displayScale: lastDisplayScale)
            }
        } else {
            renderTask?.cancel()
            renderTask = nil
            inFlightKey = nil
            cachedKey = nil
            cachedImage = nil
            cachedPointSize = .zero
            isRendering = false
        }

        if lastPreviewSize.width >= 8, lastPreviewSize.height >= 8 {
            prepareSettingsPreview(size: lastPreviewSize, displayScale: lastPreviewScale)
        }
    }

    /// Ensures the shared panel-sized bitmap matches the current settings and viewport pixel size.
    /// Returns immediately in O(1) when the cache key already matches (e.g. show/hide/scroll).
    func prepare(viewportSize: CGSize, displayScale: CGFloat) {
        guard viewportSize.width >= 8, viewportSize.height >= 8 else { return }
        let scale = max(1.0, displayScale)
        lastViewportSize = viewportSize
        lastDisplayScale = scale

        guard settings.isActive, let fileName = settings.imageFileName else {
            renderTask?.cancel()
            renderTask = nil
            inFlightKey = nil
            cachedKey = nil
            cachedImage = nil
            cachedPointSize = .zero
            isRendering = false
            return
        }

        let pixelWidth = max(1, Int((viewportSize.width * scale).rounded()))
        let pixelHeight = max(1, Int((viewportSize.height * scale).rounded()))
        let key = PanelBackdropCacheKey(
            settings: settings,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
        if cachedKey == key, cachedImage != nil {
            return
        }
        if inFlightKey == key {
            return
        }

        renderTask?.cancel()
        inFlightKey = key
        isRendering = true

        let sourceURL = AppPaths.customBackdropDirectory.appendingPathComponent(fileName)
        let verticalPosition = settings.verticalPosition
        let blurPixels = settings.blurRadius * Double(scale)

        renderTask = Task { [weak self] in
            let output = await Task.detached(priority: .userInitiated) {
                PanelBackdropImageRenderer.render(
                    sourceURL: sourceURL,
                    targetPixelWidth: pixelWidth,
                    targetPixelHeight: pixelHeight,
                    verticalPosition: verticalPosition,
                    blurRadiusPixels: blurPixels
                )
            }.value

            guard let self, !Task.isCancelled, self.inFlightKey == key else { return }
            self.inFlightKey = nil
            self.isRendering = false

            guard let output else {
                self.cachedKey = nil
                self.cachedImage = nil
                self.cachedPointSize = .zero
                return
            }

            let image = NSImage(cgImage: output.cgImage, size: viewportSize)
            self.cachedImage = image
            self.cachedPointSize = viewportSize
            self.cachedKey = key
            self.sourcePixelSize = output.sourcePixelSize
        }
    }

    /// Prepares a lightweight horizontal strip preview for the Settings appearance tab.
    func prepareSettingsPreview(size: CGSize, displayScale: CGFloat) {
        guard size.width >= 8, size.height >= 8 else { return }
        let scale = max(1.0, displayScale)
        lastPreviewSize = size
        lastPreviewScale = scale

        guard settings.hasImage, let fileName = settings.imageFileName else {
            previewTask?.cancel()
            previewTask = nil
            previewInFlightKey = nil
            previewCachedKey = nil
            previewImage = nil
            return
        }

        let pixelWidth = max(1, Int((size.width * scale).rounded()))
        let pixelHeight = max(1, Int((size.height * scale).rounded()))
        let key = PanelBackdropCacheKey(
            settings: settings,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
        if previewCachedKey == key, previewImage != nil {
            return
        }
        if previewInFlightKey == key {
            return
        }

        previewTask?.cancel()
        previewInFlightKey = key

        let sourceURL = AppPaths.customBackdropDirectory.appendingPathComponent(fileName)
        let verticalPosition = settings.verticalPosition
        let blurPixels = settings.blurRadius * Double(scale)

        previewTask = Task { [weak self] in
            let output = await Task.detached(priority: .userInitiated) {
                PanelBackdropImageRenderer.render(
                    sourceURL: sourceURL,
                    targetPixelWidth: pixelWidth,
                    targetPixelHeight: pixelHeight,
                    verticalPosition: verticalPosition,
                    blurRadiusPixels: blurPixels
                )
            }.value

            guard let self, !Task.isCancelled, self.previewInFlightKey == key else { return }
            self.previewInFlightKey = nil

            guard let output else {
                self.previewCachedKey = nil
                self.previewImage = nil
                return
            }

            self.previewImage = NSImage(cgImage: output.cgImage, size: size)
            self.previewCachedKey = key
            self.sourcePixelSize = output.sourcePixelSize
        }
    }

    /// Copies the user-selected image into `custom-backdrop/source.<ext>` so moving or deleting
    /// the original file never breaks the panel backdrop.
    func importImage(
        from sourceURL: URL,
        currentSettings: PanelBackdropSettings
    ) -> PanelBackdropSettings? {
        guard PanelBackdropImageRenderer.canDecodeImage(at: sourceURL) else {
            lastErrorMessage = L("无法读取该图片文件，请选择常见图片格式（PNG / JPG / WebP / HEIC）。",
                                 "Could not read this image. Choose PNG, JPG, WebP, or HEIC.")
            return nil
        }

        let fm = FileManager.default
        let dir = AppPaths.customBackdropDirectory
        let targetFileName = PanelBackdropPolicy.sanitizedSourceFileName(forExtension: sourceURL.pathExtension)
        let destinationURL = dir.appendingPathComponent(targetFileName)
        let tempURL = dir.appendingPathComponent(".importing-\(UUID().uuidString)-\(targetFileName)")

        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.copyItem(at: sourceURL, to: tempURL)

            if let existing = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for item in existing where item.lastPathComponent.hasPrefix("source.") {
                    try? fm.removeItem(at: item)
                }
            }
            try fm.moveItem(at: tempURL, to: destinationURL)
        } catch {
            try? fm.removeItem(at: tempURL)
            lastErrorMessage = L("保存背景图片失败：\(error.localizedDescription)",
                                 "Failed to save backdrop image: \(error.localizedDescription)")
            return nil
        }

        lastErrorMessage = nil
        var updated = currentSettings.clamped()
        updated.enabled = true
        updated.imageFileName = targetFileName
        updated.imageRevision = currentSettings.imageRevision + 1
        updateSettings(updated)
        return updated
    }

    /// Removes the archived backdrop image from disk and disables custom backdrop rendering.
    func removeImage(currentSettings: PanelBackdropSettings) -> PanelBackdropSettings {
        let fm = FileManager.default
        let dir = AppPaths.customBackdropDirectory
        if let existing = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for item in existing where item.lastPathComponent.hasPrefix("source.") {
                try? fm.removeItem(at: item)
            }
        }
        lastErrorMessage = nil
        var updated = currentSettings.clamped()
        updated.enabled = false
        updated.imageFileName = nil
        updated.imageRevision = currentSettings.imageRevision + 1
        updateSettings(updated)
        return updated
    }

    private func clearAllCaches() {
        renderTask?.cancel()
        renderTask = nil
        inFlightKey = nil
        cachedKey = nil
        cachedImage = nil
        cachedPointSize = .zero
        isRendering = false

        previewTask?.cancel()
        previewTask = nil
        previewInFlightKey = nil
        previewCachedKey = nil
        previewImage = nil
        sourcePixelSize = nil
    }
}
