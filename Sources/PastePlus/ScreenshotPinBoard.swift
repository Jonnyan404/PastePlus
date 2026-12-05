import AppKit
import ImageIO
import PastePlusCore
import SwiftUI
import UniformTypeIdentifiers

/// Keeps multiple screenshot pins floating above other windows (including fullscreen apps).
@MainActor
final class ScreenshotPinBoard {
    static let shared = ScreenshotPinBoard()

    private weak var appState: AppState?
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
    private var modalSuspensionDepth = 0
    private var newCollectionController: PinNewCollectionWindowController?
    private let maximumPinCount = 12
    private let maximumImageCost: Int64 = 256 * 1024 * 1024
    private let baseLevel = NSWindow.Level(
        rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 20
    )

    private init() {}

    func configure(appState: AppState) {
        self.appState = appState
    }

    /// Pre-flight capacity check so screenshot pinning does not insert a history item when the board is full.
    func canPin(
        image: NSImage,
        displaySize: NSSize,
        anchorCenter: NSPoint,
        preferredScreen: NSScreen?
    ) -> Bool {
        let prepared = prepareDisplayImage(
            image: image,
            displaySize: displaySize,
            anchorCenter: anchorCenter,
            preferredScreen: preferredScreen
        )
        return pins.count < maximumPinCount && totalImageCost + prepared.cost <= maximumImageCost
    }

    /// - Parameter displaySize: window size in **screen points** (matches capture selection).
    @discardableResult
    func pin(
        image: NSImage,
        displaySize: NSSize,
        anchorCenter: NSPoint,
        preferredScreen: NSScreen?,
        recordID: UUID? = nil,
        isImageContent: Bool = true,
        fallbackPNGData: Data? = nil
    ) -> Bool {
        let prepared = prepareDisplayImage(
            image: image,
            displaySize: displaySize,
            anchorCenter: anchorCenter,
            preferredScreen: preferredScreen
        )
        guard pins.count < maximumPinCount,
              totalImageCost + prepared.cost <= maximumImageCost else {
            return false
        }
        // Point size = window size; bitmap keeps native pixels for sharpness.
        let imageForWindow = (prepared.displayImage.copy() as? NSImage) ?? prepared.displayImage
        imageForWindow.size = prepared.size

        var origin = NSPoint(
            x: anchorCenter.x - prepared.size.width / 2,
            y: anchorCenter.y - prepared.size.height / 2
        )
        if let screen = prepared.screen {
            origin = clampOrigin(origin, size: prepared.size, to: screen.visibleFrame)
        }

        // Only keep raw PNG fallback in RAM when not backed by a persisted history record.
        let unlinkedFallback = recordID == nil ? fallbackPNGData : nil
        let initialLevel: NSWindow.Level = modalSuspensionDepth > 0
            ? .normal
            : NSWindow.Level(rawValue: baseLevel.rawValue + pins.count)

        let pin = PinnedScreenshotWindow(
            image: imageForWindow,
            contentSize: prepared.size,
            origin: origin,
            level: initialLevel,
            appState: appState,
            recordID: recordID,
            isImageContent: isImageContent,
            fallbackPNGData: unlinkedFallback
        )
        pin.onActivated = { [weak self, weak pin] in
            guard let self, let pin else { return }
            self.bringToFront(pin)
        }
        pin.onClose = { [weak self, weak pin] in
            guard let self, let pin else { return }
            self.remove(pin)
        }
        pin.onBeginModal = { [weak self] in
            self?.beginModalPresentation()
        }
        pin.onEndModal = { [weak self] in
            self?.endModalPresentation()
        }
        pin.onPresentNewCollection = { [weak self, weak pin] targetRecordID, defaultName in
            guard let self, let pin else { return }
            self.presentNewCollection(for: targetRecordID, defaultName: defaultName, from: pin)
        }
        pins.append(pin)
        pinCosts[ObjectIdentifier(pin)] = prepared.cost
        totalImageCost += prepared.cost
        installKeyMonitorIfNeeded()
        pin.show()
        bringToFront(pin)
        return true
    }

    func removeAll() {
        newCollectionController?.dismiss()
        newCollectionController = nil
        for pin in pins {
            pin.prepareForClose()
            pin.close()
        }
        pins.removeAll()
        pinCosts.removeAll()
        totalImageCost = 0
        modalSuspensionDepth = 0
        removeKeyMonitorIfNeeded()
    }

    private func prepareDisplayImage(
        image: NSImage,
        displaySize: NSSize,
        anchorCenter: NSPoint,
        preferredScreen: NSScreen?
    ) -> (displayImage: NSImage, size: NSSize, cost: Int64, screen: NSScreen?) {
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
        return (displayImage, size, cost, screen)
    }

    private func beginModalPresentation() {
        modalSuspensionDepth += 1
        if modalSuspensionDepth == 1 {
            for pin in pins {
                pin.level = .normal
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func endModalPresentation() {
        guard modalSuspensionDepth > 0 else { return }
        modalSuspensionDepth -= 1
        guard modalSuspensionDepth == 0 else { return }
        restorePinWindowLevels(bringToFront: true)
    }

    private func restorePinWindowLevels(bringToFront: Bool) {
        for (i, item) in pins.enumerated() {
            item.level = NSWindow.Level(rawValue: baseLevel.rawValue + i)
            if bringToFront {
                item.orderFrontRegardless()
            }
        }
    }

    private func presentNewCollection(
        for recordID: UUID,
        defaultName: String,
        from pin: PinnedScreenshotWindow
    ) {
        guard let appState else { return }
        newCollectionController?.dismiss()
        beginModalPresentation()

        let controller = PinNewCollectionWindowController(
            appState: appState,
            recordID: recordID,
            defaultName: defaultName,
            anchorFrame: pin.frame,
            preferredScreen: pin.screen,
            onResult: { [weak pin] message in
                pin?.showHUD(message)
            },
            onFinished: { [weak self] in
                self?.newCollectionController = nil
                self?.endModalPresentation()
            }
        )
        newCollectionController = controller
        controller.show()
    }

    private func bringToFront(_ pin: PinnedScreenshotWindow) {
        guard let index = pins.firstIndex(where: { $0 === pin }) else { return }
        pins.remove(at: index)
        pins.append(pin)
        if modalSuspensionDepth == 0 {
            for (i, item) in pins.enumerated() {
                item.level = NSWindow.Level(rawValue: baseLevel.rawValue + i)
            }
            pin.orderFrontRegardless()
        }
    }

    private func remove(_ pin: PinnedScreenshotWindow) {
        pins.removeAll { $0 === pin }
        totalImageCost -= pinCosts.removeValue(forKey: ObjectIdentifier(pin)) ?? 0
        totalImageCost = max(0, totalImageCost)
        pin.prepareForClose()
        pin.close()
        if modalSuspensionDepth == 0 {
            for (i, item) in pins.enumerated() {
                item.level = NSWindow.Level(rawValue: baseLevel.rawValue + i)
            }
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
    var onBeginModal: (() -> Void)?
    var onEndModal: (() -> Void)?
    var onPresentNewCollection: ((UUID, String) -> Void)?

    private weak var appState: AppState?
    private var recordID: UUID?
    private let isImageContent: Bool
    private var fallbackPNGData: Data?

    private let imageView: NonHitTestImageView
    private let borderView: PinnedBorderView
    private let closeButton: NSButton
    private let hudView: PinFeedbackHUDView
    private let baseContentSize: NSSize
    private let shadowPad: CGFloat = 10
    private var zoomScale: CGFloat = 1
    private var isDragging = false
    private var dragStartMouse: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var localDragMonitor: Any?
    private var globalDragMonitor: Any?
    private var activeSavePanel: NSSavePanel?
    private var ocrTask: Task<Void, Never>?
    private var hudDismissTask: Task<Void, Never>?

    private let closeSize: CGFloat = 20
    private let closeInset: CGFloat = 4
    private let minZoom: CGFloat = 0.35
    private let maxZoom: CGFloat = 4.0

    init(
        image: NSImage,
        contentSize: NSSize,
        origin: NSPoint,
        level: NSWindow.Level,
        appState: AppState? = nil,
        recordID: UUID? = nil,
        isImageContent: Bool = true,
        fallbackPNGData: Data? = nil
    ) {
        self.appState = appState
        self.recordID = recordID
        self.isImageContent = isImageContent
        self.fallbackPNGData = recordID == nil ? fallbackPNGData : nil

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
        hudView = PinFeedbackHUDView(frame: .zero)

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
        hudView.autoresizingMask = []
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
        container.addSubview(hudView)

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

    /// Place image, border, close button, and feedback HUD from the current zoom.
    /// Call only after the window/contentView size already matches `imageContentFrame` + shadow padding.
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
        layoutHUDView()
        contentView?.updateTrackingAreas()
    }

    private func layoutHUDView() {
        guard !hudView.isHidden else { return }
        let content = imageContentFrame
        let maxWidth = max(44, content.width - 16)
        let size = hudView.preferredSize(maxWidth: maxWidth)
        let insetY: CGFloat = min(12, max(4, (content.height - size.height) * 0.25))
        hudView.frame = NSRect(
            x: content.midX - size.width / 2,
            y: content.minY + insetY,
            width: size.width,
            height: size.height
        )
    }

    func showHUD(_ message: String, autoDismiss: Bool = true) {
        hudDismissTask?.cancel()
        hudDismissTask = nil
        hudView.setMessage(message)
        hudView.isHidden = false
        layoutHUDView()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            hudView.animator().alphaValue = 1
        }
        guard autoDismiss else { return }
        hudDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            guard let self, !Task.isCancelled else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                self.hudView.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, self.hudView.alphaValue <= 0.01 else { return }
                    self.hudView.isHidden = true
                }
            }
        }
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

    private func resetZoomToActualSize() {
        zoomScale = 1
        applyZoomLayout(preservingCenter: NSPoint(x: frame.midX, y: frame.midY))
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

    /// Call before destroying the window so drag monitors and async tasks are torn down.
    func prepareForClose() {
        stopDragMonitors()
        ocrTask?.cancel()
        ocrTask = nil
        hudDismissTask?.cancel()
        hudDismissTask = nil
        if let panel = activeSavePanel {
            activeSavePanel = nil
            panel.cancel(nil)
        }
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
            resetZoomToActualSize()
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

    // MARK: - Dynamic Context Menu

    private func resolveLiveRecord() -> ClipboardRecord? {
        guard let recordID, let appState else { return nil }
        return appState.fetchRecord(id: recordID)
    }

    private func showContextMenu(_ event: NSEvent) {
        onActivated?()
        let liveRecord = resolveLiveRecord()
        let entries = buildMenuEntries(liveRecord: liveRecord)
        let menu = NSMenu()
        HistoryMenuActionTarget().menuItems(entries).forEach { menu.addItem($0) }
        NSMenu.popUpContextMenu(menu, with: event, for: contentView ?? imageView)
    }

    private func buildMenuEntries(liveRecord: ClipboardRecord?) -> [HistoryMenuEntry] {
        // Group 1 — Content actions
        var entries: [HistoryMenuEntry] = [
            .action(L("复制", "Copy"), symbol: "doc.on.doc") { [weak self] in
                self?.performCopy(liveRecord: liveRecord)
            },
            .action(L("下载", "Download"), symbol: "arrow.down.circle") { [weak self] in
                self?.performDirectDownload(liveRecord: liveRecord)
            },
            .action(L("另存为…", "Save As…"), symbol: "square.and.arrow.down") { [weak self] in
                self?.performSaveAs(liveRecord: liveRecord)
            }
        ]

        if isImageContent && ScreenshotOCRService.isSupported {
            entries.append(.action(L("识别文字", "Recognize Text (OCR)"), symbol: "text.viewfinder") { [weak self] in
                self?.performOCR(liveRecord: liveRecord)
            })
        }

        if let urlString = liveRecord?.urlString, let url = URL(string: urlString) {
            entries.append(.action(L("打开链接", "Open Link"), symbol: "arrow.up.right") {
                NSWorkspace.shared.open(url)
            })
        }

        // Group 2 — History management (only when linked & record still exists in DB)
        if let record = liveRecord, let appState {
            entries.append(.separator)
            let folders = (appState.groupMembership[record.id] ?? []).compactMap(appState.group(id:))
            let favoriteTitle: String = if record.isFavorite {
                folders.isEmpty
                    ? L("取消收藏", "Unfavorite")
                    : L("取消收藏（移出 \(folders.count) 个收藏夹）", "Unfavorite (removes from \(folders.count) collections)")
            } else {
                L("收藏", "Favorite")
            }
            entries.append(.action(
                favoriteTitle,
                symbol: record.isFavorite ? "star.slash" : "star"
            ) { [weak self] in
                self?.performToggleFavorite(record)
            })

            entries.append(.submenu(
                L("收藏到", "Add to Collection"),
                symbol: "folder",
                FavoriteFolderMenu.addEntries(
                    appState: appState,
                    recordIDs: [record.id],
                    setMembership: { [weak self] groupID, isMember in
                        self?.performSetMembership(recordID: record.id, groupID: groupID, isMember: isMember)
                    },
                    newFolder: { [weak self] in
                        self?.onPresentNewCollection?(
                            record.id,
                            ClipboardGroupPalette.defaultName(for: record)
                        )
                    }
                )
            ))
        }

        // Group 3 — Pin view controls
        if abs(zoomScale - 1) > 0.01 {
            entries.append(.separator)
            entries.append(.action(L("恢复原始尺寸", "Actual Size"), symbol: "1.magnifyingglass") { [weak self] in
                self?.resetZoomToActualSize()
            })
        }

        // Group 4 — Close / Delete
        entries.append(.separator)
        if let record = liveRecord, appState != nil {
            entries.append(.action(
                L("从历史中删除并关闭", "Delete from History & Close"),
                symbol: "trash",
                isDestructive: true
            ) { [weak self] in
                self?.performDeleteFromHistoryAndClose(record)
            })
        }
        entries.append(.action(L("关闭图钉", "Close Pin"), symbol: "xmark") { [weak self] in
            self?.closeClicked()
        })

        return entries
    }

    // MARK: - Menu Actions

    private func performCopy(liveRecord: ClipboardRecord?) {
        if let record = liveRecord,
           ClipboardCoordinator.shared.writeRecord(record, policy: .ignore) {
            showHUD(L("已复制", "Copied"))
            return
        }
        if let data = fallbackPNGData,
           ClipboardCoordinator.shared.writePNG(data, policy: .ignore) {
            showHUD(L("已复制", "Copied"))
            return
        }
        if let image = imageView.image,
           ClipboardCoordinator.shared.writeImage(image, policy: .ignore) {
            showHUD(L("已复制", "Copied"))
            return
        }
        showHUD(L("复制失败", "Copy failed"))
    }

    private func performDirectDownload(liveRecord: ClipboardRecord?) {
        let configuredPath = appState?.settings.exportDirectoryPath ?? ""
        let fallbackData = fallbackPNGData ?? pngRepresentationOfDisplayImage()
        let isImagePin = isImageContent
        let timestamp = Self.exportTimestamp()

        Task { @MainActor [weak self] in
            do {
                let destination = try await Task.detached(priority: .userInitiated) {
                    if let record = liveRecord {
                        if record.kind == .image,
                           let path = record.imagePath,
                           FileManager.default.fileExists(atPath: path) {
                            return try ClipboardRecordExport.save(record, configuredPath: configuredPath)
                        }
                        if record.kind == .file,
                           isImagePin,
                           let firstPath = record.filePaths.first,
                           FileManager.default.fileExists(atPath: firstPath) {
                            let fileURL = URL(fileURLWithPath: firstPath)
                            let data = try Data(contentsOf: fileURL)
                            let ext = fileURL.pathExtension.isEmpty ? "png" : fileURL.pathExtension
                            return try ClipboardRecordExport.saveImageData(
                                data,
                                pathExtension: ext,
                                baseName: "PastePlus-\(record.id.uuidString)",
                                configuredPath: configuredPath
                            )
                        }
                        if record.kind != .image {
                            return try ClipboardRecordExport.save(record, configuredPath: configuredPath)
                        }
                    }
                    guard let data = fallbackData else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    let baseName = liveRecord.map { "PastePlus-\($0.id.uuidString)" } ?? "pasteplus-\(timestamp)"
                    return try ClipboardRecordExport.saveImageData(
                        data,
                        pathExtension: "png",
                        baseName: baseName,
                        configuredPath: configuredPath
                    )
                }.value
                let folder = destination.deletingLastPathComponent().lastPathComponent
                self?.showHUD(L("已下载到「\(folder)」", "Saved to \(folder)"))
                SoundFeedbackManager.shared.play(.screenshotComplete)
            } catch {
                self?.showHUD(L("下载失败", "Download failed"))
            }
        }
    }

    private func performSaveAs(liveRecord: ClipboardRecord?) {
        guard activeSavePanel == nil else { return }

        let spec = saveAsSpec(for: liveRecord)
        let savePanel = NSSavePanel()
        activeSavePanel = savePanel
        savePanel.allowedContentTypes = [spec.contentType]
        savePanel.canCreateDirectories = true
        savePanel.isExtensionHidden = false
        savePanel.nameFieldStringValue = ScreenRecordExporter.exportFileName(
            timestamp: Self.exportTimestamp(),
            pathExtension: spec.pathExtension
        )
        savePanel.directoryURL = ClipboardRecordExport.resolvedDirectory(
            configuredPath: appState?.settings.exportDirectoryPath ?? ""
        )
        savePanel.message = spec.panelMessage

        onBeginModal?()
        let endModal = onEndModal
        var didEndModal = false
        let finishModal: @MainActor () -> Void = {
            guard !didEndModal else { return }
            didEndModal = true
            endModal?()
        }

        savePanel.begin { [weak self] response in
            Task { @MainActor in
                defer { finishModal() }
                if let self, self.activeSavePanel === savePanel {
                    self.activeSavePanel = nil
                }
                guard response == .OK, let destination = savePanel.url else { return }
                do {
                    try await Task.detached(priority: .userInitiated) {
                        switch spec.payload {
                        case let .fileCopy(sourceURL):
                            let data = try Data(contentsOf: sourceURL)
                            try data.write(to: destination, options: [.atomic])
                        case let .data(data):
                            try data.write(to: destination, options: [.atomic])
                        }
                    }.value
                    self?.showHUD(L("已保存", "Saved"))
                    SoundFeedbackManager.shared.play(.screenshotComplete)
                } catch {
                    self?.showHUD(L("保存失败", "Save failed"))
                }
            }
        }
    }

    private func performOCR(liveRecord: ClipboardRecord?) {
        guard isImageContent && ScreenshotOCRService.isSupported else { return }
        ocrTask?.cancel()
        showHUD(L("正在识别文字…", "Recognizing text…"), autoDismiss: false)

        let sourcePath = fullResolutionImagePath(for: liveRecord)
        let fallbackData = fallbackPNGData
        let fallbackCGImage = imageView.image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let preferredLocales = ScreenshotOCRService.defaultPreferredLocales

        ocrTask = Task { @MainActor [weak self] in
            let loadedImage: CGImage? = await Task.detached(priority: .userInitiated) {
                if let sourcePath,
                   FileManager.default.fileExists(atPath: sourcePath),
                   let cg = Self.loadCGImage(from: URL(fileURLWithPath: sourcePath)) {
                    return cg
                }
                if let fallbackData,
                   let cg = Self.loadCGImage(from: fallbackData) {
                    return cg
                }
                return fallbackCGImage
            }.value

            guard let self, !Task.isCancelled else { return }
            guard let cgImage = loadedImage else {
                self.ocrTask = nil
                self.showHUD(L("文字识别失败", "OCR failed"))
                return
            }

            do {
                let result = try await ScreenshotOCRService.recognize(
                    cgImage,
                    preferredLocales: preferredLocales
                )
                guard !Task.isCancelled else { return }
                self.ocrTask = nil
                if result.transcript.isEmpty {
                    self.showHUD(L("未识别到文字", "No text found"))
                } else if ClipboardCoordinator.shared.writeString(
                    result.transcript,
                    policy: .ingestOnce(.text(result.transcript))
                ) {
                    self.showHUD(L("已识别并复制文字", "Text recognized and copied"))
                } else {
                    self.showHUD(L("复制识别文字失败", "Failed to copy recognized text"))
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.ocrTask = nil
                self.showHUD(L("文字识别失败", "OCR failed"))
            }
        }
    }

    private func performToggleFavorite(_ record: ClipboardRecord) {
        guard let appState else { return }
        let willFavorite = !record.isFavorite
        Task { @MainActor [weak self] in
            let ok = await appState.toggleFavorite(record)
            guard let self else { return }
            if ok {
                self.showHUD(willFavorite ? L("已收藏", "Favorited") : L("已取消收藏", "Unfavorited"))
            } else {
                self.showHUD(L("收藏保存失败", "Failed to save favorite"))
            }
        }
    }

    private func performSetMembership(recordID: UUID, groupID: UUID, isMember: Bool) {
        guard let appState else { return }
        Task { @MainActor [weak self] in
            let ok = await appState.setGroupMembership([recordID], groupID: groupID, isMember: isMember)
            guard let self else { return }
            if ok {
                let name = appState.group(id: groupID)?.name ?? L("收藏夹", "Collection")
                self.showHUD(
                    isMember
                        ? L("已加入「\(name)」", "Added to \"\(name)\"")
                        : L("已移出「\(name)」", "Removed from \"\(name)\"")
                )
            } else {
                self.showHUD(L("收藏夹保存失败", "Failed to update collection"))
            }
        }
    }

    private func performDeleteFromHistoryAndClose(_ record: ClipboardRecord) {
        guard let appState else { return }
        if appState.deleteRecord(record) {
            closeClicked()
        } else {
            showHUD(L("删除失败", "Delete failed"))
        }
    }

    // MARK: - Export Helpers

    private enum SaveAsPayload: Sendable {
        case fileCopy(URL)
        case data(Data)
    }

    private struct SaveAsSpec {
        let contentType: UTType
        let pathExtension: String
        let panelMessage: String
        let payload: SaveAsPayload
    }

    private func saveAsSpec(for liveRecord: ClipboardRecord?) -> SaveAsSpec {
        if let path = fullResolutionImagePath(for: liveRecord),
           FileManager.default.fileExists(atPath: path) {
            let sourceURL = URL(fileURLWithPath: path)
            let ext = sourceURL.pathExtension.lowercased()
            let (type, normalizedExt): (UTType, String) = if !ext.isEmpty,
                let resolved = UTType(filenameExtension: ext) {
                (resolved, ext)
            } else {
                (.png, "png")
            }
            return SaveAsSpec(
                contentType: type,
                pathExtension: normalizedExt,
                panelMessage: L("另存图片为 \(normalizedExt.uppercased())", "Save image as \(normalizedExt.uppercased())"),
                payload: .fileCopy(sourceURL)
            )
        }
        if let record = liveRecord,
           record.kind != .image,
           let text = record.text ?? record.urlString {
            return SaveAsSpec(
                contentType: .plainText,
                pathExtension: "txt",
                panelMessage: L("另存文本为 TXT", "Save text as TXT"),
                payload: .data(Data(text.utf8))
            )
        }
        let pngData = fallbackPNGData ?? pngRepresentationOfDisplayImage() ?? Data()
        return SaveAsSpec(
            contentType: .png,
            pathExtension: "png",
            panelMessage: L("将贴图保存为 PNG", "Save pinned image as PNG"),
            payload: .data(pngData)
        )
    }

    private func fullResolutionImagePath(for liveRecord: ClipboardRecord?) -> String? {
        guard let record = liveRecord else { return nil }
        switch record.kind {
        case .image:
            return record.imagePath
        case .file where isImageContent:
            let paths = record.filePaths
            return paths.count == 1 ? paths[0] : nil
        case .file, .text, .link:
            return nil
        }
    }

    private func pngRepresentationOfDisplayImage() -> Data? {
        guard let image = imageView.image,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return rep.representation(using: .png, properties: [:])
    }

    private nonisolated static func loadCGImage(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private nonisolated static func loadCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func exportTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

// MARK: - New Collection Floating Panel

@MainActor
private final class PinNewCollectionWindowController: NSObject, NSWindowDelegate {
    private let panel: PinDialogPanel
    private let onFinished: () -> Void
    private var didFinish = false

    init(
        appState: AppState,
        recordID: UUID,
        defaultName: String,
        anchorFrame: NSRect,
        preferredScreen: NSScreen?,
        onResult: @escaping (String) -> Void,
        onFinished: @escaping () -> Void
    ) {
        self.onFinished = onFinished

        let size = NSSize(width: 400, height: 184)
        let screen = preferredScreen
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: anchorFrame.midX, y: anchorFrame.midY)) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        var origin = NSPoint(
            x: anchorFrame.midX - size.width / 2,
            y: anchorFrame.midY - size.height / 2
        )
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 12), visible.maxX - size.width - 12)
            origin.y = min(max(origin.y, visible.minY + 12), visible.maxY - size.height - 12)
        }

        panel = PinDialogPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.onCancel = { [weak self] in
            self?.dismiss()
        }

        let rootView = PinNewCollectionSheetView(
            appState: appState,
            recordID: recordID,
            initialName: defaultName,
            initialColorIndex: appState.nextGroupColorIndex,
            onCompleted: { [weak self] message in
                self?.dismiss()
                onResult(message)
            },
            onCancel: { [weak self] in
                self?.dismiss()
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        panel.orderOut(nil)
        panel.close()
        finishIfNeeded()
    }

    func windowWillClose(_ notification: Notification) {
        finishIfNeeded()
    }

    private func finishIfNeeded() {
        guard !didFinish else { return }
        didFinish = true
        onFinished()
    }
}

@MainActor
private final class PinDialogPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onCancel?()
            return
        }
        super.keyDown(with: event)
    }
}

private struct PinNewCollectionSheetView: View {
    @ObservedObject var appState: AppState
    let recordID: UUID
    let onCompleted: (String) -> Void
    let onCancel: () -> Void

    @State private var name: String
    @State private var colorIndex: Int
    @State private var collects = false
    @State private var isSubmitting = false

    init(
        appState: AppState,
        recordID: UUID,
        initialName: String,
        initialColorIndex: Int,
        onCompleted: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.appState = appState
        self.recordID = recordID
        self.onCompleted = onCompleted
        self.onCancel = onCancel
        _name = State(initialValue: initialName)
        _colorIndex = State(initialValue: initialColorIndex)
    }

    var body: some View {
        GroupEditorForm(
            isNew: true,
            recordCount: 1,
            name: $name,
            colorIndex: $colorIndex,
            collects: $collects,
            onConfirm: submit,
            onCancel: onCancel
        )
        .disabled(isSubmitting)
        .clipShape(PanelChromeShape(role: .card, corner: PanelDesign.cardRadius))
        .overlay(
            PanelChromeShape(role: .card, corner: PanelDesign.cardRadius)
                .strokeBorder(PanelDesign.hairline, lineWidth: 1)
        )
        .appColorScheme()
    }

    private func submit() {
        guard !isSubmitting else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSubmitting = true
        let selectedColor = colorIndex
        let shouldCollect = collects
        Task { @MainActor in
            if let group = await appState.createGroup(
                name: trimmed,
                colorIndex: selectedColor,
                recordIDs: [recordID],
                startCollecting: shouldCollect
            ) {
                onCompleted(L("已加入「\(group.name)」", "Added to \"\(group.name)\""))
            } else {
                isSubmitting = false
                onCompleted(L("收藏夹保存失败", "Failed to save collection"))
            }
        }
    }
}

// MARK: - Views

@MainActor
private final class PinFeedbackHUDView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let horizontalPadding: CGFloat = 12
    private let verticalPadding: CGFloat = 5

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        isHidden = true
        alphaValue = 0

        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalPadding),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalPadding),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    func setMessage(_ text: String) {
        label.stringValue = text
    }

    func preferredSize(maxWidth: CGFloat) -> NSSize {
        let textSize = label.intrinsicContentSize
        let width = min(maxWidth, ceil(textSize.width) + horizontalPadding * 2)
        let height = ceil(textSize.height) + verticalPadding * 2
        return NSSize(width: max(44, width), height: max(22, height))
    }
}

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
