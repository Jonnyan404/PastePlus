#if PASTEPLUS_DEBUG_TOOLS
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PastePlusCore
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Real L2 self-capture engine backed by macOS 14+ `SCScreenshotManager` with strict
/// `SCContentFilter` window whitelisting (only PastePlus's own target windows + optional
/// clean backdrop window are composited by WindowServer — zero user desktop/window leakage).
@MainActor
final class SelfCaptureEngine {
    enum CaptureError: LocalizedError {
        case screenNotFound
        case permissionDenied
        case noMatchingWindows
        case encodeFailed

        var errorDescription: String? {
            switch self {
            case .screenNotFound: return "No target screen available."
            case .permissionDenied: return "Screen Recording permission is not granted."
            case .noMatchingWindows: return "No visible PastePlus windows matched the whitelist."
            case .encodeFailed: return "Failed to encode captured CGImage to PNG."
            }
        }
    }

    struct CaptureResult: Sendable {
        let path: String
        let width: Int
        let height: Int
        let windowIDs: [Int]
        let scale: Double
    }

    private var backdropWindow: NSWindow?
    private var backdropScreen: NSScreen?

    var backdropWindowNumber: Int? {
        guard let backdropWindow, backdropWindow.isVisible else { return nil }
        return backdropWindow.windowNumber
    }

    var backdropFrame: NSRect? {
        guard let backdropWindow, backdropWindow.isVisible else { return nil }
        return backdropWindow.frame
    }

    func resolveScreen(_ key: String?) -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        switch key?.lowercased() {
        case "retina", "hidpi", nil:
            return screens.max(by: { $0.backingScaleFactor < $1.backingScaleFactor }) ?? NSScreen.main ?? screens.first
        case "main", "primary":
            return NSScreen.main ?? screens.first
        default:
            if let named = screens.first(where: { $0.localizedName.localizedCaseInsensitiveContains(key ?? "") }) {
                return named
            }
            return screens.max(by: { $0.backingScaleFactor < $1.backingScaleFactor }) ?? screens.first
        }
    }

    func showBackdrop(
        screenKey: String? = "retina",
        preset: String = "light",
        width: CGFloat? = nil,
        height: CGFloat? = nil
    ) -> NSRect? {
        guard let screen = resolveScreen(screenKey) else { return nil }
        let visible = screen.visibleFrame
        let targetFrame: NSRect
        if let width, let height, width > 100, height > 100 {
            let clampedW = min(width, visible.width)
            let clampedH = min(height, visible.height)
            let x = visible.minX + (visible.width - clampedW) / 2
            let y = visible.minY
            targetFrame = NSRect(x: x.rounded(), y: y.rounded(), width: clampedW.rounded(), height: clampedH.rounded())
        } else {
            targetFrame = visible
        }

        if backdropWindow == nil {
            let win = NSWindow(
                contentRect: targetFrame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.title = "PastePlus Backdrop"
            win.level = .normal
            win.isOpaque = true
            win.hasShadow = false
            win.ignoresMouseEvents = true
            win.isReleasedWhenClosed = false
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            backdropWindow = win
        }

        guard let win = backdropWindow else { return nil }
        let view = BackdropGradientView(frame: NSRect(origin: .zero, size: targetFrame.size), preset: preset)
        win.contentView = view
        win.setFrame(targetFrame, display: true)
        win.orderBack(nil)
        win.orderFrontRegardless()
        backdropScreen = screen
        return targetFrame
    }

    func hideBackdrop() {
        backdropWindow?.orderOut(nil)
        backdropScreen = nil
    }

    /// Captures whitelisted PastePlus windows via `SCScreenshotManager` (macOS 14+).
    func captureSelf(
        screenKey: String? = "retina",
        explicitWindowIDs: [Int]? = nil,
        includeBackdrop: Bool = true,
        includeOwnedPopovers: Bool = true,
        cropRect: NSRect? = nil,
        outputWidth: Int? = nil,
        outputHeight: Int? = nil,
        outPath: String
    ) async throws -> CaptureResult {
        guard CGPreflightScreenCaptureAccess() else {
            throw CaptureError.permissionDenied
        }
        guard let screen = (includeBackdrop ? backdropScreen : nil) ?? resolveScreen(screenKey) else {
            throw CaptureError.screenNotFound
        }
        guard let displayID = displayID(for: screen) else {
            throw CaptureError.screenNotFound
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.screenNotFound
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownSCWindows = content.windows.filter { window in
            window.owningApplication?.processID == ownPID && window.isOnScreen
        }

        var wantedIDs = Set<Int>()
        if let explicitWindowIDs, !explicitWindowIDs.isEmpty {
            wantedIDs.formUnion(explicitWindowIDs)
        } else {
            for win in NSApp.windows where win.isVisible && win.windowNumber > 0 {
                if !includeBackdrop && win === backdropWindow { continue }
                wantedIDs.insert(win.windowNumber)
            }
        }
        if includeBackdrop, let bid = backdropWindowNumber {
            wantedIDs.insert(bid)
        }
        if includeOwnedPopovers {
            // Include child windows / NSPopovers / tooltips / pins belonging to our isolated PID on the screen.
            for scWin in ownSCWindows {
                let wid = Int(scWin.windowID)
                if !includeBackdrop && wid == backdropWindowNumber { continue }
                // Skip tiny status bar / invisible helper windows.
                if scWin.frame.width >= 30 && scWin.frame.height >= 30 {
                    wantedIDs.insert(wid)
                }
            }
        }

        let targetSCWindows = ownSCWindows.filter { wantedIDs.contains(Int($0.windowID)) }
        guard !targetSCWindows.isEmpty else {
            throw CaptureError.noMatchingWindows
        }

        let scale = Double(screen.backingScaleFactor)
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.captureResolution = .best

        let capturedImage: CGImage
        if !includeBackdrop && targetSCWindows.count == 1 && cropRect == nil {
            let single = targetSCWindows[0]
            let filter = SCContentFilter(desktopIndependentWindow: single)
            config.ignoreShadowsSingleWindow = false
            config.width = Int((Double(single.frame.width) * scale).rounded())
            config.height = Int((Double(single.frame.height) * scale).rounded())
            capturedImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        } else {
            let filter = SCContentFilter(display: scDisplay, including: targetSCWindows)
            let effectiveAppKitRect = cropRect
                ?? (includeBackdrop ? backdropFrame : nil)
                ?? screen.visibleFrame
            let displayLocalTopLeft = displayLocalSourceRect(appKitRect: effectiveAppKitRect, on: screen)
            config.sourceRect = displayLocalTopLeft
            config.width = max(1, Int((Double(displayLocalTopLeft.width) * scale).rounded()))
            config.height = max(1, Int((Double(displayLocalTopLeft.height) * scale).rounded()))
            config.scalesToFit = true
            capturedImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        }

        let finalImage: CGImage
        if let outW = outputWidth, let outH = outputHeight, outW > 0, outH > 0,
           (capturedImage.width != outW || capturedImage.height != outH) {
            finalImage = resizeCGImage(capturedImage, width: outW, height: outH) ?? capturedImage
        } else if let outW = outputWidth, outputHeight == nil, outW > 0, capturedImage.width != outW {
            let ratio = Double(outW) / Double(max(1, capturedImage.width))
            let outH = max(1, Int((Double(capturedImage.height) * ratio).rounded()))
            finalImage = resizeCGImage(capturedImage, width: outW, height: outH) ?? capturedImage
        } else {
            finalImage = capturedImage
        }

        let outURL = URL(fileURLWithPath: outPath)
        try FileManager.default.createDirectory(
            at: outURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let destination = CGImageDestinationCreateWithURL(
            outURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw CaptureError.encodeFailed
        }
        CGImageDestinationAddImage(destination, finalImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CaptureError.encodeFailed
        }

        return CaptureResult(
            path: outURL.path,
            width: finalImage.width,
            height: finalImage.height,
            windowIDs: targetSCWindows.map { Int($0.windowID) },
            scale: scale
        )
    }

    private func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return screen.deviceDescription[key] as? CGDirectDisplayID
    }

    /// Converts an AppKit global bottom-left `NSRect` to ScreenCaptureKit display-local top-left `CGRect`.
    private func displayLocalSourceRect(appKitRect: NSRect, on screen: NSScreen) -> CGRect {
        let screenFrame = screen.frame
        let clamped = appKitRect.intersection(screenFrame)
        let rect = clamped.isNull ? screenFrame : clamped
        let localX = rect.minX - screenFrame.minX
        let localY = screenFrame.maxY - rect.maxY
        return CGRect(
            x: max(0, localX),
            y: max(0, localY),
            width: max(1, rect.width),
            height: max(1, rect.height)
        )
    }

    private func resizeCGImage(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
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
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}

/// Pure visual backdrop view (soft desktop wallpaper gradient, zero fake menu bars or UI chrome).
private final class BackdropGradientView: NSView {
    private let preset: String

    init(frame: NSRect, preset: String) {
        self.preset = preset
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let colors: [NSColor]
        switch preset.lowercased() {
        case "dark", "ink":
            colors = [
                NSColor(red: 0.09, green: 0.10, blue: 0.15, alpha: 1),
                NSColor(red: 0.12, green: 0.13, blue: 0.20, alpha: 1),
                NSColor(red: 0.08, green: 0.09, blue: 0.13, alpha: 1)
            ]
        case "neutral", "paper":
            colors = [
                NSColor(red: 0.94, green: 0.95, blue: 0.98, alpha: 1),
                NSColor(red: 0.96, green: 0.95, blue: 0.98, alpha: 1)
            ]
        case "sakura":
            colors = [
                NSColor(red: 0.96, green: 0.90, blue: 0.93, alpha: 1),
                NSColor(red: 0.94, green: 0.91, blue: 0.96, alpha: 1),
                NSColor(red: 0.97, green: 0.93, blue: 0.95, alpha: 1)
            ]
        default: // "light"
            colors = [
                NSColor(red: 0.88, green: 0.92, blue: 0.99, alpha: 1),
                NSColor(red: 0.95, green: 0.92, blue: 0.98, alpha: 1),
                NSColor(red: 0.97, green: 0.95, blue: 0.95, alpha: 1)
            ]
        }
        if let gradient = NSGradient(colors: colors) {
            gradient.draw(in: bounds, angle: -25)
        } else {
            (colors.first ?? .windowBackgroundColor).setFill()
            bounds.fill()
        }
    }
}
#endif
