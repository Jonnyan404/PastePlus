import AppKit
import PastePlusCore
import SwiftUI

/// Keeps multiple screenshot pins floating above other windows (including fullscreen apps).
@MainActor
final class ScreenshotPinBoard {
    static let shared = ScreenshotPinBoard()

    private var pins: [PinnedScreenshotWindow] = []
    /// 屏幕上是否还有贴图；自动更新重启会丢掉它们。
    var hasPins: Bool { !pins.isEmpty }
    #if PASTEPLUS_DEBUG_TOOLS
    var windowNumbers: [Int] { pins.compactMap { $0.isVisible ? $0.windowNumber : nil } }
    var windowFrames: [(windowNumber: Int, frame: NSRect, level: Int)] {
        pins.compactMap { pin in
            guard pin.isVisible else { return nil }
            return (pin.windowNumber, pin.frame, pin.level.rawValue)
        }
    }
    #endif
    private var pinCosts: [ObjectIdentifier: Int64] = [:]
    private var totalImageCost: Int64 = 0
    private var localKeyMonitor: Any?
    private let maximumPinCount = 12
    private let maximumImageCost: Int64 = 256 * 1024 * 1024
    private let baseLevel = NSWindow.Level(
        rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 20
    )

    private init() {}

    /// - Parameter displaySize: window size in **screen points** (matches capture selection).
    @discardableResult
    func pin(
        image: NSImage,
        displaySize: NSSize,
        anchorCenter: NSPoint,
        preferredScreen: NSScreen?
    ) -> Bool {
        let size = NSSize(
            width: max(40, displaySize.width),
            height: max(40, displaySize.height)
        )
        let screen = preferredScreen
            ?? NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let targetPixels = Int((max(size.width, size.height) * (screen?.backingScaleFactor ?? 2)).rounded())
        let displayImage = ImagePreviewCache.downsample(image, maxPixelSize: targetPixels) ?? image
        let cost = imageCost(displayImage)
        guard pins.count < maximumPinCount,
              totalImageCost + cost <= maximumImageCost else {
            return false
        }
        // Point size = window size; bitmap keeps native pixels for sharpness.
        let imageForWindow = (displayImage.copy() as? NSImage) ?? displayImage
        imageForWindow.size = size

        var origin = NSPoint(
            x: anchorCenter.x - size.width / 2,
            y: anchorCenter.y - size.height / 2
        )
        if let screen {
            origin = clampOrigin(origin, size: size, to: screen.visibleFrame)
        }

        let pin = PinnedScreenshotWindow(
            image: imageForWindow,
            contentSize: size,
            origin: origin,
            level: NSWindow.Level(rawValue: baseLevel.rawValue + pins.count)
        )
        pin.onActivated = { [weak self, weak pin] in
            guard let self, let pin else { return }
            self.bringToFront(pin)
        }
        pin.onClose = { [weak self, weak pin] in
            guard let self, let pin else { return }
            self.remove(pin)
        }
        pins.append(pin)
        pinCosts[ObjectIdentifier(pin)] = cost
        totalImageCost += cost
        installKeyMonitorIfNeeded()
        pin.show()
        bringToFront(pin)
        return true
    }

    func removeAll() {
        for pin in pins {
            pin.prepareForClose()
            pin.close()
        }
        pins.removeAll()
        pinCosts.removeAll()
        totalImageCost = 0
        removeKeyMonitorIfNeeded()
    }

    private func bringToFront(_ pin: PinnedScreenshotWindow) {
        guard let index = pins.firstIndex(where: { $0 === pin }) else { return }
        pins.remove(at: index)
        pins.append(pin)
        for (i, item) in pins.enumerated() {
            item.level = NSWindow.Level(rawValue: baseLevel.rawValue + i)
        }
        pin.orderFrontRegardless()
    }

    private func remove(_ pin: PinnedScreenshotWindow) {
        pins.removeAll { $0 === pin }
        totalImageCost -= pinCosts.removeValue(forKey: ObjectIdentifier(pin)) ?? 0
        totalImageCost = max(0, totalImageCost)
        pin.prepareForClose()
        pin.close()
        for (i, item) in pins.enumerated() {
            item.level = NSWindow.Level(rawValue: baseLevel.rawValue + i)
        }
        if pins.isEmpty {
            removeKeyMonitorIfNeeded()
        }
    }

    private func imageCost(_ image: NSImage) -> Int64 {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return Int64(max(1, cgImage.width)) * Int64(max(1, cgImage.height)) * 4
        }
        if let representation = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first {
            return Int64(max(1, representation.pixelsWide))
                * Int64(max(1, representation.pixelsHigh)) * 4
        }
        return Int64(max(1, Int(image.size.width)))
            * Int64(max(1, Int(image.size.height))) * 4
    }

    private func installKeyMonitorIfNeeded() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  event.keyCode == 53,
                  let active = NSApp.keyWindow as? PinnedScreenshotWindow,
                  PanelEventRouting.accepts(event, in: active),
                  self.pins.contains(where: { $0 === active }) else {
                return event
            }
            self.remove(active)
            return nil
        }
    }

    private func removeKeyMonitorIfNeeded() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    private func clampOrigin(_ origin: NSPoint, size: NSSize, to visible: NSRect) -> NSPoint {
        var o = origin
        o.x = min(max(o.x, visible.minX), visible.maxX - size.width)
        o.y = min(max(o.y, visible.minY), visible.maxY - size.height)
        return o
    }
}

// MARK: - Pin window

@MainActor
final class PinnedScreenshotWindow: NSPanel {
    var onActivated: (() -> Void)?
    var onClose: (() -> Void)?

    private let imageView: NonHitTestImageView
    private let borderView: PinnedBorderView
    private let closeButton: NSButton
    private let baseContentSize: NSSize
    private let shadowPad: CGFloat = 10
    private var zoomScale: CGFloat = 1
    private var isDragging = false
    private var dragStartMouse: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var localDragMonitor: Any?
    private var globalDragMonitor: Any?

    private let closeSize: CGFloat = 20
    private let closeInset: CGFloat = 4
    private let minZoom: CGFloat = 0.35
    private let maxZoom: CGFloat = 4.0

    init(image: NSImage, contentSize: NSSize, origin: NSPoint, level: NSWindow.Level) {
        // Leave room for the active-theme drop shadow outside the image bounds.
        baseContentSize = NSSize(
            width: max(40, contentSize.width),
            height: max(40, contentSize.height)
        )
        let outerSize = NSSize(
            width: baseContentSize.width + shadowPad * 2,
            height: baseContentSize.height + shadowPad * 2
        )
        let imageFrame = NSRect(
            x: shadowPad,
            y: shadowPad,
            width: baseContentSize.width,
            height: baseContentSize.height
        )

        imageView = NonHitTestImageView(frame: imageFrame)
        imageView.image = image
        imageView.imageScaling = .scaleAxesIndependently
        imageView.imageAlignment = .alignCenter
        imageView.imageFrameStyle = .none
        imageView.isEditable = false
        imageView.animates = false
        imageView.wantsLayer = true
        imageView.layer?.backgroundColor = NSColor.clear.cgColor
        // masksToBounds must be false so the layer shadow is visible outside the image.
        imageView.layer?.masksToBounds = false

        borderView = PinnedBorderView(frame: imageFrame)
        borderView.isHidden = true

        // Frame is assigned in layoutContentViews(); placeholder avoids zero-size init edge cases.
        closeButton = PinCloseButton(frame: .zero)

        super.init(
            contentRect: NSRect(origin: origin.offsetting(by: -shadowPad), size: outerSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        self.level = level
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .transient
        ]
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true

        let container = PinnedScreenshotContentView(frame: NSRect(origin: .zero, size: outerSize))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        // Hit-test only on the image rect so transparent shadow padding is not draggable dead zone.
        container.interactiveBoundsProvider = { [weak self] in
            self?.imageContentFrame ?? imageFrame
        }
        container.closeButtonFrameProvider = { [weak self] in self?.closeButton.frame }
        container.onMouseDown = { [weak self] event in
            self?.beginDrag(with: event)
        }
        container.onRightMouseDown = { [weak self] event in
            self?.showContextMenu(event)
        }
        container.onHoverChanged = { [weak self] hovering in
            self?.setHovering(hovering)
        }
        container.onScrollWheel = { [weak self] event in
            self?.handleScrollZoom(event) ?? false
        }

        // Manual layout during zoom; autoresizing would drift the close button after setFrame.
        imageView.autoresizingMask = []
        borderView.autoresizingMask = []
        closeButton.autoresizingMask = []
        container.addSubview(imageView)
        container.addSubview(borderView)

        closeButton.bezelStyle = .circular
        closeButton.isBordered = false
        closeButton.wantsLayer = true
        closeButton.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        closeButton.layer?.cornerRadius = closeSize / 2
        closeButton.layer?.borderWidth = 1
        closeButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        closeButton.contentTintColor = .white
        closeButton.image = AppSymbols.image(for: "xmark", pointSize: 8)
        closeButton.setAccessibilityLabel(L("关闭", "Close"))
        closeButton.imagePosition = .imageOnly
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.isHidden = true
        closeButton.alphaValue = 0
        container.addSubview(closeButton)

        contentView = container
        setFrame(NSRect(origin: origin.offsetting(by: -shadowPad), size: outerSize), display: true)
        layoutContentViews()
        // After the view is in the hierarchy, layer bounds are valid for shadow path.
        imageView.layoutSubtreeIfNeeded()
        applyAccentShadow(to: imageView.layer, elevated: false)
    }

    private var imageContentFrame: NSRect {
        NSRect(
            x: shadowPad,
            y: shadowPad,
            width: baseContentSize.width * zoomScale,
            height: baseContentSize.height * zoomScale
        )
    }

    /// Place image, border, and close button from the current zoom. Call only after the
    /// window/contentView size already matches `imageContentFrame` + shadow padding.
    private func layoutContentViews() {
        let content = imageContentFrame
        imageView.frame = content
        borderView.frame = content
        // AppKit y grows upward: maxY is the visual top-right of the image.
        closeButton.frame = NSRect(
            x: content.maxX - closeSize - closeInset,
            y: content.maxY - closeSize - closeInset,
            width: closeSize,
            height: closeSize
        )
        contentView?.updateTrackingAreas()
    }

    /// Scroll when this pin is the key (selected) window. Positive delta zooms in.
    @discardableResult
    private func handleScrollZoom(_ event: NSEvent) -> Bool {
        guard isKeyWindow, !isDragging else { return false }
        let rawDelta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.deltaY
        guard abs(rawDelta) > 0.01 else { return false }

        // Match natural trackpad feel: scroll up / fingers up → zoom in.
        let direction: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        let factor = exp(rawDelta * direction * 0.012)
        let nextScale = min(max(zoomScale * factor, minZoom), maxZoom)
        guard abs(nextScale - zoomScale) > 0.000_5 else { return true }

        let previousCenter = NSPoint(x: frame.midX, y: frame.midY)
        zoomScale = nextScale
        applyZoomLayout(preservingCenter: previousCenter)
        return true
    }

    private func applyZoomLayout(preservingCenter center: NSPoint) {
        let content = imageContentFrame
        let outerSize = NSSize(
            width: content.width + shadowPad * 2,
            height: content.height + shadowPad * 2
        )
        var origin = NSPoint(
            x: center.x - outerSize.width / 2,
            y: center.y - outerSize.height / 2
        )
        if let screen = screen
            ?? NSScreen.screens.first(where: { $0.frame.contains(center) })
            ?? NSScreen.main {
            origin = clampPinOrigin(origin, size: outerSize, to: screen.visibleFrame)
        }

        // Resize window first, then place subviews. Doing it the other way lets autoresizing
        // (or a residual layout pass) move the close button off the image corner.
        setFrame(NSRect(origin: origin, size: outerSize), display: true)
        layoutContentViews()
        imageView.layoutSubtreeIfNeeded()
        applyAccentShadow(to: imageView.layer, elevated: !(borderView.isHidden))
    }

    private func clampPinOrigin(_ origin: NSPoint, size: NSSize, to visible: NSRect) -> NSPoint {
        var o = origin
        // Keep at least a sliver of the pin on-screen while allowing large zooms.
        let minVisible: CGFloat = 40
        o.x = min(max(o.x, visible.minX + minVisible - size.width), visible.maxX - minVisible)
        o.y = min(max(o.y, visible.minY + minVisible - size.height), visible.maxY - minVisible)
        return o
    }

    private func applyAccentShadow(to layer: CALayer?, elevated: Bool) {
        guard let layer else { return }
        layer.shadowColor = PanelDesign.nsAccent.cgColor
        layer.shadowOpacity = elevated ? 0.55 : 0.40
        layer.shadowRadius = elevated ? 7 : 5
        layer.shadowOffset = CGSize(width: 0, height: elevated ? -1.5 : -1)
        let bounds = layer.bounds.isEmpty ? imageView.bounds : layer.bounds
        layer.shadowPath = CGPath(
            roundedRect: bounds,
            cornerWidth: 4,
            cornerHeight: 4,
            transform: nil
        )
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func show() {
        orderFrontRegardless()
    }

    /// Call before destroying the window so drag monitors are torn down.
    func prepareForClose() {
        stopDragMonitors()
    }

    @objc private func closeClicked() {
        prepareForClose()
        onClose?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            closeClicked()
            return
        }
        super.keyDown(with: event)
    }

    /// Press-and-drag in one gesture via local+global mouse monitors.
    /// Works on the first click even when another pin (or app) currently holds key focus —
    /// content view returns `true` from `acceptsFirstMouse`.
    private func beginDrag(with event: NSEvent) {
        guard !isDragging else { return }
        onActivated?()
        // Prefer orderFront so drag starts without waiting for key-window transition;
        // still become key so Esc closes this pin.
        orderFrontRegardless()
        makeKey()

        // 双击恢复首次钉图的显示尺寸，不进入拖动状态。
        if event.clickCount == 2 {
            zoomScale = 1
            applyZoomLayout(preservingCenter: NSPoint(x: frame.midX, y: frame.midY))
            return
        }

        isDragging = true
        dragStartMouse = NSEvent.mouseLocation
        dragStartOrigin = frame.origin
        borderView.isHidden = false
        borderView.emphasized = true
        closeButton.alphaValue = 0
        closeButton.isHidden = true
        NSCursor.closedHand.set()

        stopDragMonitors()

        localDragMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            self?.handleDragEvent(event)
            return nil
        }
        globalDragMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            Task { @MainActor in
                self?.handleDragEvent(event)
            }
        }
    }

    private func handleDragEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDragged:
            guard let startMouse = dragStartMouse, let startOrigin = dragStartOrigin else { return }
            let current = NSEvent.mouseLocation
            setFrameOrigin(
                NSPoint(
                    x: startOrigin.x + (current.x - startMouse.x),
                    y: startOrigin.y + (current.y - startMouse.y)
                )
            )
        case .leftMouseUp:
            endDrag()
        default:
            break
        }
    }

    private func endDrag() {
        stopDragMonitors()
        isDragging = false
        dragStartMouse = nil
        dragStartOrigin = nil
        if let content = contentView as? PinnedScreenshotContentView, content.isHovering {
            setHovering(true)
        } else {
            setHovering(false)
        }
    }

    private func stopDragMonitors() {
        if let localDragMonitor {
            NSEvent.removeMonitor(localDragMonitor)
            self.localDragMonitor = nil
        }
        if let globalDragMonitor {
            NSEvent.removeMonitor(globalDragMonitor)
            self.globalDragMonitor = nil
        }
    }

    private func setHovering(_ hovering: Bool) {
        if isDragging { return }
        borderView.isHidden = !hovering
        borderView.emphasized = hovering
        applyAccentShadow(to: imageView.layer, elevated: hovering)
        if hovering {
            NSCursor.openHand.set()
            closeButton.isHidden = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.1
                closeButton.animator().alphaValue = 1
            }
        } else {
            NSCursor.arrow.set()
            closeButton.alphaValue = 0
            closeButton.isHidden = true
        }
    }

    private func showContextMenu(_ event: NSEvent) {
        onActivated?()
        let menu = NSMenu()
        menu.addItem(withTitle: L("关闭图钉", "Close Pin"), action: #selector(closeClicked), keyEquivalent: "")
        menu.items.first?.target = self
        menu.addItem(withTitle: L("复制图片", "Copy Image"), action: #selector(copyImage), keyEquivalent: "")
        menu.items.last?.target = self
        NSMenu.popUpContextMenu(menu, with: event, for: contentView ?? imageView)
    }

    @objc private func copyImage() {
        guard let image = imageView.image else { return }
        ClipboardCoordinator.shared.writeImage(image, policy: .ignore)
    }
}

// MARK: - Views

@MainActor
private final class NonHitTestImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// One-click close without first activating the pin window.
@MainActor
private final class PinCloseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private final class PinnedBorderView: NSView {
    var emphasized = false {
        didSet { needsDisplay = true }
    }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard emphasized else { return }
        let accent = PanelDesign.nsAccent
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
        path.lineWidth = 2
        accent.setStroke()
        path.stroke()
        let outer = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        outer.lineWidth = 3
        accent.withAlphaComponent(0.28).setStroke()
        outer.stroke()
    }
}

@MainActor
private final class PinnedScreenshotContentView: NSView {
    var onMouseDown: ((NSEvent) -> Void)?
    var onRightMouseDown: ((NSEvent) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    /// Return `true` when the scroll event was consumed (e.g. zoom).
    var onScrollWheel: ((NSEvent) -> Bool)?
    var closeButtonFrameProvider: (() -> NSRect?)?
    /// Image rect inside the padded container (excludes shadow gutter).
    var interactiveBoundsProvider: (() -> NSRect)?
    private(set) var isHovering = false
    private var tracking: NSTrackingArea?

    override var isOpaque: Bool { false }

    private var interactiveBounds: NSRect {
        interactiveBoundsProvider?() ?? bounds
    }

    /// Inactive / non-key pins must receive the first press so drag starts immediately
    /// (otherwise AppKit only activates the window and discards the mouse-down).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let closeFrame = closeButtonFrameProvider?(),
           closeFrame.contains(point),
           let close = subviews.first(where: { $0 is NSButton && !$0.isHidden }) {
            return close
        }
        return interactiveBounds.contains(point) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: interactiveBounds,
            options: [.activeAlways, .mouseEnteredAndExited, .cursorUpdate, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func cursorUpdate(with event: NSEvent) {
        if isHovering { NSCursor.openHand.set() }
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightMouseDown?(event)
    }

    override func scrollWheel(with event: NSEvent) {
        if onScrollWheel?(event) == true {
            return
        }
        super.scrollWheel(with: event)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        onHoverChanged?(true)
        NSCursor.openHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        onHoverChanged?(false)
        NSCursor.arrow.set()
    }

    override var mouseDownCanMoveWindow: Bool { false }
}

private extension NSPoint {
    func offsetting(by delta: CGFloat) -> NSPoint {
        NSPoint(x: x + delta, y: y + delta)
    }
}
