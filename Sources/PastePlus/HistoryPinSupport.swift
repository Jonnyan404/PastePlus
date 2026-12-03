import AppKit
import PastePlusCore

/// Pins a clipboard history record to the screen (images as-is; text/link rendered as a card).
enum HistoryPinSupport {
    @MainActor
    @discardableResult
    static func pin(
        _ record: ClipboardRecord,
        anchorCenter: NSPoint? = nil,
        preferredScreen: NSScreen? = nil
    ) -> Bool {
        guard let prepared = prepare(record) else {
            return false
        }
        let anchor = anchorCenter ?? NSEvent.mouseLocation
        let screen = preferredScreen
            ?? NSScreen.screens.first(where: { $0.frame.contains(anchor) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        return ScreenshotPinBoard.shared.pin(
            image: prepared.image,
            displaySize: prepared.displaySize,
            anchorCenter: anchor,
            preferredScreen: screen,
            recordID: record.id,
            isImageContent: prepared.isImage
        )
    }

    @MainActor
    static func prepare(_ record: ClipboardRecord) -> (image: NSImage, displaySize: NSSize, isImage: Bool)? {
        switch record.kind {
        case .image:
            // 一次性的大图解码不进共享缓存：一张 1600px 图约 10 MiB，
            // 会挤掉十张左右的卡片预览，回到面板时又得重新解码。
            guard let path = record.imagePath,
                  let image = ImagePreviewCache.transientPreview(at: path, maxPixelSize: 1600) else {
                return nil
            }
            let display = clampedDisplaySize(image.size, maxWidth: 520, maxHeight: 720)
            return (image, display, true)

        case .file:
            // A single image file pins as the picture itself; everything else as a name card.
            let paths = record.filePaths
            if paths.count == 1,
               let image = ImagePreviewCache.transientPreview(at: paths[0], maxPixelSize: 1600) {
                return (image, clampedDisplaySize(image.size, maxWidth: 520, maxHeight: 720), true)
            }
            let names = paths.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n")
            guard !names.isEmpty else { return nil }
            guard let card = renderTextCard(names) else { return nil }
            return (card.image, card.displaySize, false)

        case .text, .link:
            let text = (record.text ?? record.preview)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            guard let card = renderTextCard(text) else { return nil }
            return (card.image, card.displaySize, false)
        }
    }

    private static func clampedDisplaySize(
        _ size: NSSize,
        maxWidth: CGFloat,
        maxHeight: CGFloat
    ) -> NSSize {
        let w = max(size.width, 1)
        let h = max(size.height, 1)
        let scale = min(1, min(maxWidth / w, maxHeight / h))
        return NSSize(width: w * scale, height: h * scale)
    }

    @MainActor
    private static func renderTextCard(_ text: String) -> (image: NSImage, displaySize: NSSize)? {
        let maxContentWidth: CGFloat = 340
        let horizontalPad: CGFloat = 18
        let verticalPad: CGFloat = 14
        let font = NSFont.systemFont(ofSize: 14, weight: .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = .left
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: PanelDesign.nsTextPrimary,
            .paragraphStyle: paragraph
        ]
        let constraint = NSSize(width: maxContentWidth, height: 2_000)
        let textBounds = (text as NSString).boundingRect(
            with: constraint,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let textSize = NSSize(
            width: min(maxContentWidth, ceil(textBounds.width)),
            height: ceil(textBounds.height)
        )
        let cardSize = NSSize(
            width: textSize.width + horizontalPad * 2,
            height: textSize.height + verticalPad * 2
        )
        // Render at 2x for Retina sharpness.
        let scale: CGFloat = 2
        let pixelW = max(1, Int((cardSize.width * scale).rounded()))
        let pixelH = max(1, Int((cardSize.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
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
        rep.size = cardSize

        NSGraphicsContext.saveGraphicsState()
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        NSGraphicsContext.current = context
        let cg = context.cgContext
        cg.setShouldAntialias(true)

        let bounds = NSRect(origin: .zero, size: cardSize)
        cg.clear(CGRect(origin: .zero, size: CGSize(width: pixelW, height: pixelH)))

        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        PanelDesign.nsCardFill.setFill()
        path.fill()
        PanelDesign.nsBorder.setStroke()
        path.lineWidth = 1
        path.stroke()

        let textRect = NSRect(
            x: horizontalPad,
            y: verticalPad,
            width: textSize.width,
            height: textSize.height
        )
        (text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)

        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: cardSize)
        image.addRepresentation(rep)
        return (image, cardSize)
    }
}
