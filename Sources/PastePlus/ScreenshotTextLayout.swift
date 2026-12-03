import AppKit
import PastePlusCore

/// 文字输入、命中和导出共用的换行与边界布局。
enum ScreenshotTextLayout {
    static let horizontalPadding: CGFloat = 8
    static let verticalPadding: CGFloat = 5
    static let drawingOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    /// 编号占据首列，后续行与正文左侧对齐。
    static func attributedText(
        _ text: String,
        sequenceNumber: Int?,
        fontSize: CGFloat,
        color: NSColor = .textColor
    ) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        if let sequenceNumber {
            let prefix = ScreenshotAnnotation.sequenceLabel(for: sequenceNumber) + " "
            paragraph.headIndent = (prefix as NSString).size(withAttributes: [.font: font]).width
        }
        return NSAttributedString(
            string: ScreenshotAnnotation.displayText(text: text, sequenceNumber: sequenceNumber),
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        )
    }

    /// 靠近右边时预留输入空间，文字增高时向上避让截图边界。
    static func frame(
        text: String,
        sequenceNumber: Int?,
        fontSize: CGFloat,
        anchor: CGPoint,
        selectionSize: CGSize,
        isEditing: Bool = false
    ) -> CGRect {
        let maximumWidth = max(1, selectionSize.width - horizontalPadding * 2)
        let prefixWidth = sequenceNumber.map {
            attributedText("", sequenceNumber: $0, fontSize: fontSize).size().width
        } ?? 0
        let minimumWidth = max(160, ceil(prefixWidth + fontSize * 2))
        let availableWidth = min(maximumWidth, max(minimumWidth, selectionSize.width - anchor.x - horizontalPadding))
        let attributed = attributedText(text.isEmpty ? L("说明", "Note") : text, sequenceNumber: sequenceNumber, fontSize: fontSize)
        let contentWidth = ceil(attributed.size().width) + (isEditing ? fontSize : 1)
        let width = min(availableWidth, max(isEditing ? minimumWidth : 28, contentWidth))
        let measured = attributed.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: drawingOptions
        )
        let height = ceil(measured.height)
        return CGRect(
            x: max(horizontalPadding, min(anchor.x, selectionSize.width - horizontalPadding - max(minimumWidth, width))),
            y: max(verticalPadding, min(anchor.y, selectionSize.height - verticalPadding - height)),
            width: width,
            height: height
        )
    }
}
