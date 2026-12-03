import AppKit
import PastePlusCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum CollageRenderer {
    static func renderPNG(
        template: CollageTemplate,
        images: [Int: NSImage],
        placements: [Int: CollageImagePlacement] = [:],
        style: CollageStyle = .default,
        backgroundImage: NSImage? = nil,
        scale: CollageExportScale
    ) -> Data? {
        let size = CollageExportSize.pixelSize(aspect: template.aspect, scale: scale)
        let width = size.width
        let height = size.height
        guard width > 0, height > 0 else {
            return nil
        }

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = NSSize(width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high

        let canvas = NSRect(x: 0, y: 0, width: width, height: height)
        let canvasRadius = CollageStyleLayout.scaledLength(style.canvasCornerRadius, exportScale: scale)
        let slotRadius = CollageStyleLayout.scaledLength(style.slotCornerRadius, exportScale: scale)
        let borderWidth = CollageStyleLayout.scaledLength(style.borderWidth, exportScale: scale)

        // Transparent clear, then clip whole canvas to corner radius when needed.
        NSColor.clear.setFill()
        canvas.fill()

        context.saveGraphicsState()
        if canvasRadius > 0.5 {
            NSBezierPath(roundedRect: canvas, xRadius: canvasRadius, yRadius: canvasRadius).addClip()
        }

        // Background color
        if style.backgroundColor.a > 0.001 {
            nsColor(style.backgroundColor).setFill()
            canvas.fill()
        }

        // Background image (aspect fill)
        if let backgroundImage {
            drawAspectFill(image: backgroundImage, in: canvas, placement: .identity, flipsY: true)
        }

        let laidOut = CollageStyleLayout.layoutSlots(
            template: template,
            canvasWidth: Double(width),
            canvasHeight: Double(height),
            style: style,
            exportScale: scale
        )

        for slot in laidOut {
            // Top-left → AppKit bottom-left
            let slotRect = NSRect(
                x: slot.x,
                y: Double(height) - slot.y - slot.height,
                width: slot.width,
                height: slot.height
            )
            if let image = images[slot.id] {
                draw(
                    image: image,
                    in: slotRect,
                    placement: placements[slot.id] ?? .identity,
                    cornerRadius: slotRadius,
                    flipsY: true
                )
            }
            if borderWidth > 0.25 {
                drawSlotBorder(
                    in: slotRect,
                    cornerRadius: slotRadius,
                    width: borderWidth,
                    color: style.borderColor
                )
            }
        }

        context.restoreGraphicsState()
        NSGraphicsContext.restoreGraphicsState()
        return pngData(from: rep)
    }

    /// - Parameter flipsY: when true (AppKit bottom-left), positive UI `offsetY` moves the image downward.
    static func draw(
        image: NSImage,
        in rect: NSRect,
        placement: CollageImagePlacement,
        cornerRadius: Double = 0,
        flipsY: Bool
    ) {
        guard rect.width > 0, rect.height > 0 else {
            return
        }
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else {
            return
        }

        let drawSize = CollagePlacementMath.drawSize(
            imageWidth: Double(imageSize.width),
            imageHeight: Double(imageSize.height),
            slotWidth: Double(rect.width),
            slotHeight: Double(rect.height),
            placement: placement
        )
        let offset = CollagePlacementMath.centerOffset(
            placement: placement,
            drawWidth: drawSize.width,
            drawHeight: drawSize.height,
            slotWidth: Double(rect.width),
            slotHeight: Double(rect.height)
        )
        let ox = offset.x
        let oy = flipsY ? -offset.y : offset.y
        let drawRect = NSRect(
            x: Double(rect.midX) - drawSize.width / 2 + ox,
            y: Double(rect.midY) - drawSize.height / 2 + oy,
            width: drawSize.width,
            height: drawSize.height
        )

        NSGraphicsContext.current?.saveGraphicsState()
        if cornerRadius > 0.5 {
            NSBezierPath(
                roundedRect: rect,
                xRadius: min(cornerRadius, Double(rect.width) / 2),
                yRadius: min(cornerRadius, Double(rect.height) / 2)
            ).addClip()
        } else {
            rect.clip()
        }
        image.draw(
            in: drawRect,
            from: NSRect(origin: .zero, size: imageSize),
            operation: .sourceOver,
            fraction: 1.0,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high]
        )
        NSGraphicsContext.current?.restoreGraphicsState()
    }

    private static func drawAspectFill(
        image: NSImage,
        in rect: NSRect,
        placement: CollageImagePlacement,
        flipsY: Bool
    ) {
        draw(image: image, in: rect, placement: placement, cornerRadius: 0, flipsY: flipsY)
    }

    private static func drawSlotBorder(
        in rect: NSRect,
        cornerRadius: Double,
        width: Double,
        color: CollageColorRGBA
    ) {
        let path: NSBezierPath
        if cornerRadius > 0.5 {
            path = NSBezierPath(
                roundedRect: rect.insetBy(dx: width / 2, dy: width / 2),
                xRadius: min(cornerRadius, Double(rect.width) / 2),
                yRadius: min(cornerRadius, Double(rect.height) / 2)
            )
        } else {
            path = NSBezierPath(rect: rect.insetBy(dx: width / 2, dy: width / 2))
        }
        path.lineWidth = width
        nsColor(color).setStroke()
        path.stroke()
    }

    private static func nsColor(_ color: CollageColorRGBA) -> NSColor {
        NSColor(
            srgbRed: color.r,
            green: color.g,
            blue: color.b,
            alpha: color.a
        )
    }

    private static func pngData(from rep: NSBitmapImageRep) -> Data? {
        if let data = rep.representation(using: .png, properties: [:]) {
            return data
        }
        guard let cgImage = rep.cgImage else {
            return nil
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }
}
