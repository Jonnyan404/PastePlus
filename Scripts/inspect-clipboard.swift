import AppKit
import CryptoKit
import Foundation
import ImageIO

@MainActor
func clipboardReport(for pasteboard: NSPasteboard) -> String {
    let changeCount = pasteboard.changeCount
    let items = pasteboard.pasteboardItems ?? []
    var lines = [
        "changeCount=\(changeCount) items=\(items.count)",
        "boardTypes=\((pasteboard.types ?? []).map(\.rawValue).joined(separator: ", "))"
    ]
    var totalBytes = 0
    for (index, item) in items.enumerated() {
        lines.append("item=\(index) types=\(item.types.count)")
        for type in item.types {
            guard let data = item.data(forType: type) else {
                lines.append("  type=\(type.rawValue) unreadable")
                continue
            }
            totalBytes += data.count
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            var details = "  type=\(type.rawValue) bytes=\(data.count) sha256=\(hash)"
            if [.png, .tiff, NSPasteboard.PasteboardType("public.jpeg")].contains(type),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
               let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
                details += " pixels=\(width.intValue)x\(height.intValue)"
            }
            lines.append(details)
        }
    }
    lines.append("representationBytes=\(totalBytes) (sum before preview deduplication and snapshot encoding)")
    lines.append("unchanged=\(pasteboard.changeCount == changeCount)")
    return lines.joined(separator: "\n")
}

private final class UnreadableClipboardProvider: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {}
}

@MainActor
func checkClipboardReport() {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let nativeType = NSPasteboard.PasteboardType("Adobe Illustrator 15.0")
    let nativeData = Data("editable artwork fixture".utf8)
    pasteboard.declareTypes([nativeType, .tiff], owner: nil)
    precondition(pasteboard.setData(nativeData, forType: nativeType))
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 331, pixelsHigh: 99,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    let imageData = bitmap.tiffRepresentation!
    precondition(pasteboard.setData(imageData, forType: .tiff))
    let changeCount = pasteboard.changeCount
    let types = pasteboard.types
    let report = clipboardReport(for: pasteboard)
    precondition(report.contains("pixels=331x99"))
    precondition(report.contains("bytes=\(nativeData.count)"))
    precondition(report.contains("unchanged=true"))
    precondition(!report.contains(String(decoding: nativeData, as: UTF8.self)))
    precondition(pasteboard.changeCount == changeCount && pasteboard.types == types)
    precondition(pasteboard.data(forType: nativeType) == nativeData)
    precondition(pasteboard.data(forType: .tiff) == imageData)
    let nativeItemType = pasteboard.pasteboardItems!.first!.types.first!

    let item = NSPasteboardItem()
    let provider = UnreadableClipboardProvider()
    precondition(item.setDataProvider(provider, forTypes: [nativeItemType]))
    pasteboard.clearContents()
    precondition(pasteboard.writeObjects([item]))
    precondition(clipboardReport(for: pasteboard).contains("unreadable"))
    print("Clipboard inspection checks passed (isolated pasteboard, 331x99 TIFF, legacy Adobe type, unreadable provider)")
}

MainActor.assumeIsolated {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch arguments {
    case ["--self-test"]:
        checkClipboardReport()
    case [], ["--wait"]:
        let pasteboard = NSPasteboard.general
        if arguments == ["--wait"] {
            let changeCount = pasteboard.changeCount
            let deadline = Date().addingTimeInterval(60)
            print("Waiting up to 60 seconds. Switch to Illustrator and copy the grouped artwork now.")
            fflush(stdout)
            while pasteboard.changeCount == changeCount, Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            guard pasteboard.changeCount != changeCount else {
                print("No clipboard change detected.")
                exit(1)
            }
        }
        print(clipboardReport(for: pasteboard))
    default:
        print("Usage: swift Scripts/inspect-clipboard.swift [--wait|--self-test]")
        exit(1)
    }
}
