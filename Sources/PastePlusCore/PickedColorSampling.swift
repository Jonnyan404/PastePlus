import CoreGraphics
import Foundation

/// 屏幕截图的逐像素取色工具。
///
/// 8-bit 截图先直接解码原始通道，再用截图的 ICC 色彩空间转换到 sRGB。
/// 这样不会经过 1×1 的 8-bit 绘制和二次量化，纯黑仍然是 `#000000`。
public enum PickedColorSampling {
    private struct EncodedPixel {
        let r: UInt8
        let g: UInt8
        let b: UInt8
        let a: UInt8
        let isPremultiplied: Bool
    }

    /// 按屏幕点坐标取色；`sourceColorSpace` 用于 SCK 未写入 ICC 的截图。
    public static func sample(
        from image: CGImage,
        screenFrame: CGRect,
        point: CGPoint,
        sourceColorSpace: CGColorSpace? = nil
    ) -> PickedColor? {
        guard let pixel = pixelCoordinate(
            imageWidth: image.width,
            imageHeight: image.height,
            screenFrame: screenFrame,
            point: point
        ) else {
            return nil
        }
        return samplePixel(
            from: image,
            x: pixel.x,
            y: pixel.y,
            sourceColorSpace: sourceColorSpace
        )
    }

    /// 将 AppKit 的左下角坐标映射到 CGImage 的左上角像素坐标。
    public static func pixelCoordinate(
        imageWidth: Int,
        imageHeight: Int,
        screenFrame: CGRect,
        point: CGPoint
    ) -> (x: Int, y: Int)? {
        guard imageWidth > 0, imageHeight > 0,
              screenFrame.width > 0.5, screenFrame.height > 0.5 else {
            return nil
        }
        let scaleX = CGFloat(imageWidth) / screenFrame.width
        let scaleY = CGFloat(imageHeight) / screenFrame.height
        let localX = point.x - screenFrame.minX
        // AppKit 的 Y 轴向上，CGImage 的行号从顶部向下。
        let localYFromTop = screenFrame.maxY - point.y
        let px = min(max(Int((localX * scaleX).rounded(.down)), 0), imageWidth - 1)
        let py = min(max(Int((localYFromTop * scaleY).rounded(.down)), 0), imageHeight - 1)
        return (px, py)
    }

    /// 直接读取一个像素，并在需要时做高精度 ICC → sRGB 转换。
    public static func samplePixel(
        from image: CGImage,
        x: Int,
        y: Int,
        sourceColorSpace: CGColorSpace? = nil
    ) -> PickedColor? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }

        let px = min(max(x, 0), width - 1)
        let py = min(max(y, 0), height - 1)
        let colorSpace = sourceColorSpace ?? image.colorSpace

        if let encoded = readEncodedPixel(from: image, px: px, py: py) {
            // 在 ICC 转换前保留精确黑色；部分显示器 profile 的黑点量化值并非零。
            if encoded.r == 0, encoded.g == 0, encoded.b == 0 {
                return PickedColor(r: 0, g: 0, b: 0)
            }
            // 色彩空间未知时保留原始编码，避免凭空套用错误的 ICC。
            if let colorSpace, isSRGB(colorSpace) {
                return pickedColor(from: encoded)
            }
            if let colorSpace,
               let converted = convertToSRGB(encoded, from: colorSpace) {
                return converted
            }
            return pickedColor(from: encoded)
        }

        return sampleByDrawing(
            from: image,
            px: px,
            py: py,
            sourceColorSpace: colorSpace
        )
    }

    private static func isSRGB(_ colorSpace: CGColorSpace) -> Bool {
        colorSpace.name == CGColorSpace.sRGB
            || colorSpace.name == CGColorSpace.extendedSRGB
    }

    /// 解码 CoreGraphics 的常见 8-bit RGB(A)/BGR(A) 布局。
    private static func readEncodedPixel(
        from image: CGImage,
        px: Int,
        py: Int
    ) -> EncodedPixel? {
        // 带 decode 数组的图像可能反转或重映射通道，交给浮点兜底路径处理。
        guard image.bitsPerComponent == 8, image.decode == nil else { return nil }
        let bitsPerPixel = image.bitsPerPixel
        guard bitsPerPixel == 32 || bitsPerPixel == 24,
              let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else {
            return nil
        }

        let bytesPerPixel = bitsPerPixel / 8
        let offset = py * image.bytesPerRow + px * bytesPerPixel
        let length = CFDataGetLength(data)
        guard offset >= 0, offset + bytesPerPixel <= length else { return nil }

        let b0 = bytes[offset]
        let b1 = bytes[offset + 1]
        let b2 = bytes[offset + 2]
        let b3 = bytesPerPixel == 4 ? bytes[offset + 3] : 255
        let alphaInfo = image.alphaInfo

        // 默认/32Big 按组件顺序（ARGB/RGBA）读取；32Little 会反转
        // 32-bit 字节序，因此 first-alpha 是 BGRA、last-alpha 是 ABGR。
        let order = image.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue
        let littleEndian = order == CGBitmapInfo.byteOrder32Little.rawValue

        switch alphaInfo {
        case .premultipliedFirst, .first, .noneSkipFirst:
            guard bytesPerPixel == 4 else { return nil }
            if littleEndian {
                // BGRA / BGRX。
                return EncodedPixel(
                    r: b2,
                    g: b1,
                    b: b0,
                    a: alphaInfo == .noneSkipFirst ? 255 : b3,
                    isPremultiplied: alphaInfo == .premultipliedFirst
                )
            }
            // ARGB / XRGB。
            return EncodedPixel(
                r: b1,
                g: b2,
                b: b3,
                a: alphaInfo == .noneSkipFirst ? 255 : b0,
                isPremultiplied: alphaInfo == .premultipliedFirst
            )

        case .premultipliedLast, .last, .noneSkipLast:
            guard bytesPerPixel == 4 else { return nil }
            if littleEndian {
                // 32Little 会反转 last-alpha 的 32-bit 字：ABGR / XBGR。
                return EncodedPixel(
                    r: b3,
                    g: b2,
                    b: b1,
                    a: alphaInfo == .noneSkipLast ? 255 : b0,
                    isPremultiplied: alphaInfo == .premultipliedLast
                )
            }
            // 32Big/default 的 last-alpha 布局是 RGBA/RGBX。
            return EncodedPixel(
                r: b0,
                g: b1,
                b: b2,
                a: alphaInfo == .noneSkipLast ? 255 : b3,
                isPremultiplied: alphaInfo == .premultipliedLast
            )

        case .none:
            // 24-bit kCGImageAlphaNone 是连续 RGB；32-bit 无 alpha 的布局不够明确。
            guard bytesPerPixel == 3 else { return nil }
            return EncodedPixel(r: b0, g: b1, b: b2, a: 255, isPremultiplied: false)

        default:
            return nil
        }
    }

    /// 将编码通道还原为直通道，再以浮点精度转换到 sRGB。
    private static func convertToSRGB(
        _ pixel: EncodedPixel,
        from sourceColorSpace: CGColorSpace
    ) -> PickedColor? {
        let channels = straightChannels(pixel)
        let sourceComponents: [CGFloat]
        switch sourceColorSpace.model {
        case .rgb:
            sourceComponents = [
                CGFloat(channels.r),
                CGFloat(channels.g),
                CGFloat(channels.b),
                CGFloat(channels.a)
            ]
        case .monochrome:
            sourceComponents = [
                CGFloat(channels.r),
                CGFloat(channels.a)
            ]
        default:
            return nil
        }

        guard let source = CGColor(
            colorSpace: sourceColorSpace,
            components: sourceComponents
        ),
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
        let converted = source.converted(
            to: sRGB,
            intent: .defaultIntent,
            options: nil
        ),
        let components = converted.components,
        components.count >= 3 else {
            return nil
        }

        return PickedColor(
            r: quantize(components[0]),
            g: quantize(components[1]),
            b: quantize(components[2])
        )
    }

    /// 返回直通道的 0…1 值；预乘 alpha 只在这里解除一次。
    private static func straightChannels(
        _ pixel: EncodedPixel
    ) -> (r: Double, g: Double, b: Double, a: Double) {
        let alpha = Double(pixel.a) / 255.0
        guard pixel.a > 0 else {
            return (0, 0, 0, 0)
        }
        guard pixel.isPremultiplied else {
            return (
                Double(pixel.r) / 255.0,
                Double(pixel.g) / 255.0,
                Double(pixel.b) / 255.0,
                alpha
            )
        }

        let factor = 1.0 / alpha
        return (
            min(Double(pixel.r) / 255.0 * factor, 1.0),
            min(Double(pixel.g) / 255.0 * factor, 1.0),
            min(Double(pixel.b) / 255.0 * factor, 1.0),
            alpha
        )
    }

    private static func pickedColor(from pixel: EncodedPixel) -> PickedColor {
        let channels = straightChannels(pixel)
        return PickedColor(
            r: quantize(channels.r),
            g: quantize(channels.g),
            b: quantize(channels.b)
        )
    }

    /// 非标准位图的最后兜底使用 32-bit 浮点 context，避免再次 8-bit 量化。
    private static func sampleByDrawing(
        from image: CGImage,
        px: Int,
        py: Int,
        sourceColorSpace: CGColorSpace?
    ) -> PickedColor? {
        guard let cropped = image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else {
            return nil
        }
        let drawImage = taggedImage(cropped, with: sourceColorSpace) ?? cropped

        let sourceOrder = image.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue
        let usesBigEndian = sourceOrder == CGBitmapInfo.byteOrder16Big.rawValue
            || sourceOrder == CGBitmapInfo.byteOrder32Big.rawValue
        var bytes = [UInt8](repeating: 0, count: 16)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let sampled: (r: Double, g: Double, b: Double, a: Double)? = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 32,
                bytesPerRow: 16,
                space: colorSpace,
                bitmapInfo: (usesBigEndian
                    ? CGBitmapInfo.byteOrder32Big.rawValue
                    : CGBitmapInfo.byteOrder32Little.rawValue)
                    | CGBitmapInfo.floatComponents.rawValue
                    | CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }
            context.interpolationQuality = .none
            context.setAllowsAntialiasing(false)
            context.draw(drawImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            func component(at offset: Int) -> Double {
                let bits: UInt32
                if usesBigEndian {
                    bits = UInt32(buffer[offset]) << 24
                        | UInt32(buffer[offset + 1]) << 16
                        | UInt32(buffer[offset + 2]) << 8
                        | UInt32(buffer[offset + 3])
                } else {
                    bits = UInt32(buffer[offset])
                        | UInt32(buffer[offset + 1]) << 8
                        | UInt32(buffer[offset + 2]) << 16
                        | UInt32(buffer[offset + 3]) << 24
                }
                return Double(Float(bitPattern: bits))
            }
            return (
                component(at: 0),
                component(at: 4),
                component(at: 8),
                component(at: 12)
            )
        }
        guard let sampled else { return nil }

        // 兜底路径保留浮点渲染结果，最后一步才量化到 RGB 8-bit。
        let alpha = sampled.a
        guard alpha > 0 else { return PickedColor(r: 0, g: 0, b: 0) }
        let factor = 1.0 / alpha
        return PickedColor(
            r: quantize(min(sampled.r * factor, 1.0)),
            g: quantize(min(sampled.g * factor, 1.0)),
            b: quantize(min(sampled.b * factor, 1.0))
        )
    }

    /// 给未带 ICC 的 CGImage 绑定 ICC，只改元数据，不重采样像素。
    private static func taggedImage(_ image: CGImage, with colorSpace: CGColorSpace?) -> CGImage? {
        let imageHasICC = image.colorSpace.map {
            $0.copyICCData() != nil
        } ?? false
        guard !imageHasICC, let colorSpace, let provider = image.dataProvider else {
            return nil
        }
        return CGImage(
            width: image.width,
            height: image.height,
            bitsPerComponent: image.bitsPerComponent,
            bitsPerPixel: image.bitsPerPixel,
            bytesPerRow: image.bytesPerRow,
            space: colorSpace,
            bitmapInfo: image.bitmapInfo,
            provider: provider,
            decode: image.decode,
            shouldInterpolate: false,
            intent: image.renderingIntent
        )
    }

    private static func quantize(_ value: CGFloat) -> Int {
        quantize(Double(value))
    }

    private static func quantize(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return min(max(Int((min(max(value, 0), 1) * 255).rounded()), 0), 255)
    }
}
