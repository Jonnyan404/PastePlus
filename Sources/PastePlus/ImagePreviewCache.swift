import AppKit
import CoreGraphics
import Foundation
import ImageIO

/// Shared downsampling cache for menu/history/collage previews.
enum ImagePreviewCache {
    /// 限流解码：最多同时解 3 张，既不让一屏卡片排成长队，也不会同时展开大量大图占满内存。
    private static let loader = PreviewLoader(maxConcurrentDecodes: 3)
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    /// 界面通过后台 actor 取图，缓存失效时也不在主线程读盘。
    static func loadPreview(at path: String, maxPixelSize: Int = 512) async -> NSImage? {
        await loader.preview(at: path, maxPixelSize: maxPixelSize)
    }

    private actor PreviewLoader {
        private let maxConcurrentDecodes: Int
        private var runningDecodes = 0
        private var waiters: [CheckedContinuation<Void, Never>] = []

        init(maxConcurrentDecodes: Int) {
            self.maxConcurrentDecodes = maxConcurrentDecodes
        }

        func preview(at path: String, maxPixelSize: Int) async -> NSImage? {
            guard !Task.isCancelled else { return nil }
            await acquireSlot()
            defer { releaseSlot() }
            // 排队期间卡片可能已经滚出视口，或同一张图已被别的请求解好。
            guard !Task.isCancelled else { return nil }
            if let cached = ImagePreviewCache.cachedPreview(at: path, maxPixelSize: maxPixelSize) {
                return cached
            }
            return await Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    ImagePreviewCache.preview(at: path, maxPixelSize: maxPixelSize)
                }
            }.value
        }

        private func acquireSlot() async {
            if runningDecodes < maxConcurrentDecodes {
                runningDecodes += 1
                return
            }
            await withCheckedContinuation { waiters.append($0) }
        }

        /// 名额直接转交给下一个等待者，计数保持不变。
        private func releaseSlot() {
            if waiters.isEmpty {
                runningDecodes -= 1
            } else {
                waiters.removeFirst().resume()
            }
        }
    }

    /// 只查内存缓存，不读盘。命中时可以在视图构建阶段同步拿到图，
    /// 滚动时重新出现的卡片就不会先闪一下「图片加载中」。
    static func cachedPreview(at path: String, maxPixelSize: Int = 512) -> NSImage? {
        let limit = max(32, maxPixelSize)
        return cache.object(forKey: "\(path)#\(limit)" as NSString)
    }

    static func preview(at path: String, maxPixelSize: Int = 512) -> NSImage? {
        let limit = max(32, maxPixelSize)
        let key = "\(path)#\(limit)" as NSString
        if let image = cache.object(forKey: key) {
            return image
        }
        guard let image = transientPreview(at: path, maxPixelSize: limit),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let cost = max(1, cgImage.width * cgImage.height * 4)
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }

    /// Uncached, eagerly decoded thumbnail for one-shot background rendering.
    static func transientPreview(at path: String, maxPixelSize: Int) -> NSImage? {
        let limit = max(32, maxPixelSize)
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: limit
                ] as CFDictionary
              ) else {
            return nil
        }
        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: cgImage.width, height: cgImage.height)
        )
    }

    static func pixelSize(at path: String) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0,
              height.intValue > 0 else { return nil }
        return (width.intValue, height.intValue)
    }

    static func downsample(_ image: NSImage, maxPixelSize: Int) -> NSImage? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let limit = max(32, maxPixelSize)
        guard cgImage.width > limit || cgImage.height > limit else {
            return image
        }
        let scale = min(
            Double(limit) / Double(max(1, cgImage.width)),
            Double(limit) / Double(max(1, cgImage.height))
        )
        let width = max(1, Int((Double(cgImage.width) * scale).rounded()))
        let height = max(1, Int((Double(cgImage.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let resized = context.makeImage() else { return nil }
        return NSImage(cgImage: resized, size: NSSize(width: width, height: height))
    }

    static func clear() {
        cache.removeAllObjects()
    }
}
