import AppKit
import PastePlusCore
import CoreGraphics
import Foundation

struct ScreenRecordAccent: Sendable {
    let red: Double
    let green: Double
    let blue: Double

    init(_ color: NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        red = Double(rgb.redComponent)
        green = Double(rgb.greenComponent)
        blue = Double(rgb.blueComponent)
    }

    func color(alpha: Double) -> CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }
}

enum ScreenRecordCompositor {
    static func composite(
        base: CGImage,
        selectionWidthPoints: Double,
        selectionHeightPoints: Double,
        pulses: [(ScreenRecordClickPulse, Double)],
        keys: [(ScreenRecordKeyChip, Double)],
        accent: ScreenRecordAccent
    ) -> CGImage? {
        let width = base.width
        let height = base.height
        guard width > 0, height > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // Draw base. CGContext origin is bottom-left; CGImage draws upright with this.
        context.interpolationQuality = .high
        context.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))
        drawOverlays(
            in: context,
            width: width,
            height: height,
            selectionWidthPoints: selectionWidthPoints,
            selectionHeightPoints: selectionHeightPoints,
            pulses: pulses,
            keys: keys,
            accent: accent
        )
        return context.makeImage()
    }

    /// 在已有画面的上下文上叠加点击波纹与按键提示。
    /// MP4 路径直接在编码缓冲上调用，避免整帧在 CGImage 与像素缓冲之间来回转换。
    static func drawOverlays(
        in context: CGContext,
        width: Int,
        height: Int,
        selectionWidthPoints: Double,
        selectionHeightPoints: Double,
        pulses: [(ScreenRecordClickPulse, Double)],
        keys: [(ScreenRecordKeyChip, Double)],
        accent: ScreenRecordAccent
    ) {
        let scaleX = Double(width) / max(selectionWidthPoints, 1)
        let scaleY = Double(height) / max(selectionHeightPoints, 1)

        // Click rings — selection-local is top-left; convert to CG bottom-left.
        for (pulse, progress) in pulses {
            let cx = pulse.x * scaleX
            let cyTop = pulse.y * scaleY
            let cy = Double(height) - cyTop
            let radius = ScreenRecordClickPulseLogic.ringRadius(progress: progress) * ((scaleX + scaleY) / 2)
            let opacity = ScreenRecordClickPulseLogic.ringOpacity(progress: progress)
            let color: CGColor
            if pulse.button == .left {
                color = accent.color(alpha: opacity)
            } else {
                color = CGColor(red: 1, green: 1, blue: 1, alpha: opacity * 0.85)
            }
            context.setStrokeColor(color)
            context.setLineWidth(max(2, 2.5 * ((scaleX + scaleY) / 2)))
            if pulse.button == .right {
                context.setLineDash(phase: 0, lengths: [4, 3])
            } else {
                context.setLineDash(phase: 0, lengths: [])
            }
            context.addEllipse(in: CGRect(
                x: cx - radius,
                y: cy - radius,
                width: radius * 2,
                height: radius * 2
            ))
            context.strokePath()
            // Inner fill pulse.
            context.setFillColor(accent.color(alpha: opacity * 0.25))
            let inner = radius * 0.35
            context.fillEllipse(in: CGRect(
                x: cx - inner,
                y: cy - inner,
                width: inner * 2,
                height: inner * 2
            ))
        }

        // Key HUD bottom-left.
        if !keys.isEmpty {
            let layout = ScreenRecordKeyHUDLogic.layout(
                chipCount: keys.count,
                selectionWidth: selectionWidthPoints,
                selectionHeight: selectionHeightPoints
            )
            let chipH = layout.chipHeight * ((scaleX + scaleY) / 2)
            let spacing = layout.spacing * ((scaleX + scaleY) / 2)
            var cursorX = layout.originX * scaleX
            let bottomY = layout.originYFromBottom * scaleY

            for (chip, opacity) in keys {
                let fontSize = max(11, min(chipH * 0.55, 18))
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold),
                    .foregroundColor: NSColor.white.withAlphaComponent(opacity)
                ]
                let text = NSAttributedString(string: chip.label, attributes: attributes)
                let textSize = text.size()
                let padX = 8 * ((scaleX + scaleY) / 2)
                let padY = 4 * ((scaleX + scaleY) / 2)
                let chipW = textSize.width + padX * 2
                let chipHeight = textSize.height + padY * 2
                let rect = CGRect(
                    x: cursorX,
                    y: bottomY,
                    width: chipW,
                    height: chipHeight
                )
                let path = CGPath(
                    roundedRect: rect,
                    cornerWidth: min(8, chipHeight / 2),
                    cornerHeight: min(8, chipHeight / 2),
                    transform: nil
                )
                context.setFillColor(CGColor(gray: 0.08, alpha: 0.78 * opacity))
                context.addPath(path)
                context.fillPath()
                context.setStrokeColor(CGColor(gray: 1, alpha: 0.18 * opacity))
                context.setLineWidth(1)
                context.setLineDash(phase: 0, lengths: [])
                context.addPath(path)
                context.strokePath()

                // NSAttributedString draws via NSGraphicsContext bridge.
                NSGraphicsContext.saveGraphicsState()
                let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
                NSGraphicsContext.current = nsContext
                let textOrigin = CGPoint(
                    x: rect.minX + padX,
                    y: rect.minY + padY
                )
                text.draw(at: textOrigin)
                NSGraphicsContext.restoreGraphicsState()

                cursorX += chipW + spacing
            }
        }
    }
}
