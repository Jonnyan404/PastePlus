import AppKit
import ApplicationServices
import PastePlusCore
import CoreGraphics
import CoreVideo
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

enum CaptureInteractionState {
    case idle
    case selecting
    case annotating
    case scrollingCapture
    case countdown
    case recording
    case exporting
}

private struct ScreenshotRenderSnapshot: @unchecked Sendable {
    let source: CGImage
    let screenFrame: CGRect
    let selection: ScreenshotRect
    let annotations: [ScreenshotAnnotation]
    let style: ScreenshotStyle
}

private struct ScreenshotStoredImage: @unchecked Sendable {
    let image: CGImage?
}

private struct ScreenshotWindowCandidate: Sendable {
    let windowID: CGWindowID
    let rect: ScreenshotRect
    let processID: pid_t
}

/// Isolated hover presentation state for the `.selecting` phase so 60–120 Hz
/// snap updates and spring morphs never invalidate `ScreenshotOverlayView`'s
/// full-screen background `Image` or annotation chrome.
@MainActor
final class ScreenshotHoverState: ObservableObject {
    private var morph = ScreenshotSnapMorph()
    private var settleFallbackTask: Task<Void, Never>?
    private var reduceMotion = false

    @Published private(set) var snapTarget: ScreenshotHoverTarget?
    @Published private(set) var snapLevelHint: String?
    @Published private(set) var isAnimating = false

    func setReduceMotion(_ value: Bool) {
        guard reduceMotion != value else { return }
        reduceMotion = value
        if value, let target = snapTarget {
            settleFallbackTask?.cancel()
            settleFallbackTask = nil
            morph.setTarget(target, at: ProcessInfo.processInfo.systemUptime, reduceMotion: true)
            if isAnimating {
                isAnimating = false
            }
        }
    }

    func setSnapTarget(_ target: ScreenshotHoverTarget?) {
        guard snapTarget != target else { return }
        snapTarget = target
        settleFallbackTask?.cancel()
        settleFallbackTask = nil

        guard let target else {
            morph.reset()
            if isAnimating {
                isAnimating = false
            }
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        morph.setTarget(target, at: now, reduceMotion: reduceMotion)
        if morph.evaluate(at: now)?.settled ?? true {
            if isAnimating {
                isAnimating = false
            }
            return
        }

        if !isAnimating {
            isAnimating = true
        }
        let fallbackDelay = UInt64((ScreenshotSnapMorph.maximumSettleDuration + 0.02) * 1_000_000_000)
        settleFallbackTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: fallbackDelay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.settleFallbackTask = nil
            if self.isAnimating {
                self.isAnimating = false
            }
        }
    }

    func setSnapLevelHint(_ hint: String?) {
        guard snapLevelHint != hint else { return }
        snapLevelHint = hint
    }

    func sample() -> ScreenshotSnapMorph.Sample? {
        morph.evaluate(at: ProcessInfo.processInfo.systemUptime)
    }

    /// Stops `TimelineView(.animation)` on the next MainActor turn as soon as
    /// `morph.evaluate` reports `settled == true`.
    func notifySettledIfNeeded() {
        guard isAnimating else { return }
        settleFallbackTask?.cancel()
        settleFallbackTask = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.isAnimating,
               self.morph.evaluate(at: ProcessInfo.processInfo.systemUptime)?.settled ?? true {
                self.isAnimating = false
            }
        }
    }

    func reset() {
        settleFallbackTask?.cancel()
        settleFallbackTask = nil
        morph.reset()
        if snapTarget != nil {
            snapTarget = nil
        }
        if snapLevelHint != nil {
            snapLevelHint = nil
        }
        if isAnimating {
            isAnimating = false
        }
    }
}

@MainActor
final class ScreenshotCaptureController: ObservableObject {
    typealias Phase = CaptureInteractionState

    enum HoverTarget: Equatable {
        case none
        case selection
        case resize(ScreenshotResizeHandle)
        case annotation(UUID)
    }

    private enum DragSession {
        case selectingRegion(start: (x: Double, y: Double))
        case drawingAnnotation(start: (x: Double, y: Double))
        /// 画笔笔迹，点存在 `penStroke` 里。
        case drawingPen
        case movingSelection(origin: ScreenshotRect, start: (x: Double, y: Double))
        case resizingSelection(
            origin: ScreenshotRect,
            annotations: [ScreenshotAnnotation],
            handle: ScreenshotResizeHandle
        )
        case movingAnnotation(id: UUID, origin: ScreenshotAnnotation, start: (x: Double, y: Double))
    }

    /// 文字草稿只在提交时写回；编辑取消时保留原标注。
    struct TextDraft: Equatable {
        let id = UUID()
        var annotationID: UUID?
        var anchorX: Double
        var anchorY: Double
        var text: String
        var color: ScreenshotAnnotationColor = .default
        var sequenceNumber: Int?
        var fontSizeNormalized: Double = ScreenshotStyle.defaultTextFontNormalized
    }

    #if PASTEPLUS_DEBUG_TOOLS
    /// 调试版 `--allow-self-snap`：允许窗口吸附到 PastePlus 自己的面板，方便截产品界面。
    var allowSelfSnap = false
    /// 控制通道打开的演示会话；真实截图会换新的 `captureSessionID`，两者不再相等。
    private var demoCaptureSessionID: UUID?
    var isDemoSessionActive: Bool {
        demoCaptureSessionID != nil && demoCaptureSessionID == captureSessionID
    }
    #else
    private var allowSelfSnap: Bool { false }
    #endif

    @Published private(set) var phase: Phase = .idle
    /// 工具栏实际屏幕区域，避免边缘布局被误判为截图画布。
    var annotationToolbarFrame: CGRect = .zero
    @Published var annotationTool: ScreenshotAnnotationKind = .rectangle
    /// 用户上次手动选择的工具，随截图样式持久化。双击文字进入编辑等临时切换不算。
    private var rememberedAnnotationTool: ScreenshotAnnotationKind = .rectangle
    /// Continuous stroke width (normalized to selection short side). Slider-driven.
    @Published var strokeWidthNormalized: Double = ScreenshotStyle.defaultStrokeWidthNormalized
    /// Continuous text font size (normalized to selection short side).
    @Published var textFontNormalized: Double = ScreenshotStyle.defaultTextFontNormalized
    /// Shared mosaic block size for the current screenshot, in screen points.
    @Published var mosaicBlockSize: Double = ScreenshotStyle.defaultMosaicBlockSize
    @Published private(set) var mosaicPreviewImage: NSImage?
    @Published private(set) var screenPreviewImage: NSImage?
    /// Active stroke / text color for new annotations.
    @Published var annotationColor: ScreenshotAnnotationColor = .default
    /// 最近一次在色盘里选的颜色，作为色板最后一格保留。
    @Published private(set) var customAnnotationColor: ScreenshotAnnotationColor?

    /// 色板：6 个预设色 + 色盘选过的颜色（只留最后一次）。
    var annotationColorSwatches: [ScreenshotAnnotationColor] {
        ScreenshotAnnotationColor.presets + [customAnnotationColor].compactMap { $0 }.filter { !$0.isPreset }
    }
    /// 新建文字是否带编号，随截图样式持久化。
    @Published var numberedTextEnabled = false
    /// 新建箭头是否带弧度，随截图样式持久化。
    @Published var arrowCurved = false
    /// 新建直线的线型，随截图样式持久化。
    @Published var lineStyle: ScreenshotLineStyle = .solid
    /// 新建矩形的圆角（屏幕点），随截图样式持久化。
    @Published var rectangleCornerRadius: Double = 0
    @Published var annotations: [ScreenshotAnnotation] = [] {
        didSet {
            if let selectedAnnotationID, !annotations.contains(where: { $0.id == selectedAnnotationID }) {
                self.selectedAnnotationID = nil
            }
        }
    }
    /// 当前可用删除键操作的标注，新建和单击均可选中。
    @Published private(set) var selectedAnnotationID: UUID? {
        didSet { annotationSelectionFeedbackID = nil }
    }
    /// 仅单击已有标注时刷新，避免新建或提交文字触发呼吸。
    @Published private(set) var annotationSelectionFeedbackID: UUID?
    /// Isolated observable state for `.selecting` hover highlight & morph.
    let hoverState = ScreenshotHoverState()
    var hoverWindow: ScreenshotRect?
    /// Accessibility element under the pointer while choosing a region.
    var hoverUIElement: ScreenshotRect?
    /// Active hover snap target (element → window → fullScreen) shown in the overlay.
    var hoverSnapTarget: ScreenshotHoverTarget? {
        get { hoverState.snapTarget }
        set { hoverState.setSnapTarget(newValue) }
    }
    /// Transient pill label shown while stepping snap hierarchy via scroll wheel.
    var hoverSnapLevelHint: String? {
        get { hoverState.snapLevelHint }
        set { hoverState.setSnapLevelHint(newValue) }
    }
    @Published var selection: ScreenshotRect?
    @Published var draftSelection: ScreenshotRect?
    @Published var draftAnnotation: ScreenshotAnnotation?
    @Published var textDraft: TextDraft?
    @Published var hoverTarget: HoverTarget = .none
    @Published var isDraggingMove = false
    @Published private(set) var isDragging = false
    @Published var statusMessage: String?

    // OCR / Live Text
    @Published private(set) var isOCRPresented = false
    @Published private(set) var ocrState: ScreenshotOCRState = .idle
    @Published private(set) var ocrResult: ScreenshotOCRResult?
    @Published private(set) var translationRequest: ScreenshotTranslationRequest?
    @Published private(set) var translationResult: ScreenshotTranslationResult?
    @Published private(set) var translationState: ScreenshotTranslationState = .idle

    // Live export style fields (published individually so slider edits cannot desync nested structs).
    @Published var liveCornerRadius: Double = 0
    @Published var liveShadowEnabled: Bool = false
    @Published var liveShadowBlur: Double = 18
    @Published var liveContentPadding: Double = 24

    // Eyedropper
    @Published var isPickingColor = false
    @Published var pickedPreview: PickedColor?
    @Published var pickedFormat: PickedColorFormat = .hex
    /// Screen-point location of the pointer while picking (for HUD placement).
    @Published var pickPointerLocation: CGPoint = .zero
    /// Row-major `(2 * pickLoupeRadius + 1)^2` neighborhood around the sampled pixel.
    @Published private(set) var pickLoupePixels: [PickedColor] = []
    static let pickLoupeRadius = 4
    var pickLoupeSide: Int { Self.pickLoupeRadius * 2 + 1 }

    // Region recording
    @Published var showRecordPopover = false
    @Published var recordDraft = ScreenRecordSettings.default
    @Published var recordElapsed: TimeInterval = 0
    @Published var recordRemaining: TimeInterval = 0
    @Published var recordTotalDuration: TimeInterval = 5
    /// 3 / 2 / 1 during pre-roll; nil when not counting down.
    @Published var recordCountdownValue: Int?
    @Published var keyHUDUnavailableHint = false

    /// Panel / quick-action hotkeys stay available while recording so PastePlus itself can be
    /// demoed; they are blocked only around countdown, export and scrolling capture.
    var blocksGlobalPanelActions: Bool {
        if activeSavePanel != nil { return true }
        switch phase {
        case .countdown, .exporting, .scrollingCapture:
            return true
        case .idle, .selecting, .annotating, .recording:
            return false
        }
    }

    /// A new screenshot would reuse this controller, so it stays blocked during recording too.
    var blocksScreenshotStart: Bool {
        blocksGlobalPanelActions || phase == .recording
    }

    /// Recording chrome that must not appear in the video (PastePlus panels stay visible).
    private var recordChromeWindowIDs: [CGWindowID] {
        [recordHUDPanel, recordFramePanel, recordCountdownPanel].compactMap { window in
            guard let window, window.windowNumber > 0 else { return nil }
            return CGWindowID(window.windowNumber)
        }
    }

    /// After a successful long-capture, the session source is a stitched image (not a live screen freeze).
    @Published private(set) var isLongImageSession = false
    @Published private(set) var scrollStripCount = 0
    @Published private(set) var scrollEstimatedHeight = 0
    @Published private(set) var scrollStatusHint: String?
    /// Complete stitched image at thumbnail resolution; its height grows with captured content.
    @Published private(set) var scrollComposePreviewImage: NSImage?

    private(set) var screenImage: CGImage?
    private(set) var screenFrame: CGRect = .zero
    private(set) var windows: [ScreenshotRect] = []
    private var baselineScreenImage: CGImage?
    private var baselineScreenFrame: CGRect = .zero
    private var baselineDisplayUUID: String?
    private var currentDisplayUUID: String?
    /// 当前截图屏幕的分辨率键，粗细与字号按此分别记住。
    private var toolSizeDisplayKey: String?
    private var toolSizesByDisplay: [String: ScreenshotToolSizes] = [:]
    /// 绘制中的最后指针位置，Shift 按下或松开时据此刷新直线草稿。
    private var lastDrawingPoint: NSPoint?
    /// 正在绘制的画笔笔迹（归一化坐标）。
    private var penStroke: [ScreenshotPoint] = []
    /// 最近一次采进笔迹的屏幕点，用于过滤过密的采样。
    private var lastPenScreenPoint: (x: Double, y: Double)?
    private var windowCandidates: [ScreenshotWindowCandidate] = []
    private var activeRegionEntryID: String?
    private var snapshotRestoreID = UUID()
    private var isRestoringSnapshot = false
    private var pendingSnapshotImages: [String: CGImage] = [:]
    private var recordSession: ScreenRecordSession?
    private var recordOverlay = ScreenRecordInputOverlay()
    private var pendingRecordingResult: ScreenRecordSession.Result?
    /// Auto-zoom render started as soon as recording stops, so it overlaps the save panel.
    private var autoZoomPrerender: Task<URL, Error>?
    private var scrollingSession: ScrollingCaptureSession?
    private var scrollingSessionID = UUID()
    /// Snapshot restored when long-capture is cancelled or fails.
    private var preScrollScreenImage: CGImage?
    private var preScrollScreenFrame: CGRect = .zero
    private var preScrollSelection: ScreenshotRect?
    private var preScrollAnnotations: [ScreenshotAnnotation] = []
    private var preScrollPreviewImage: NSImage?
    private var preScrollIsLongImageSession = false
    private var scrollPreviewPanel: NSPanel?
    private var scrollPreviewHostingView: NSView?
    /// Compact floating HUD while the full-screen capture panel is hidden (click-through).
    private var recordHUDPanel: NSPanel?
    private var recordHUDHostingView: NSView?
    /// Opaque, draggable settings window shown before recording starts.
    private var recordSettingsPanel: NSPanel?
    /// Click-through border around the capture region (excluded from SCStream).
    private var recordFramePanel: NSPanel?
    /// Large 3-2-1 number over the selection (click-through).
    private var recordCountdownPanel: NSPanel?
    private var recordCountdownHosting: NSHostingView<RecordCountdownView>?
    private var recordPrepareTask: Task<Void, Never>?
    private var recordExportTask: Task<Void, Never>?
    private var imageRenderTask: Task<Void, Never>?
    private var ocrTask: Task<Void, Never>?
    private var recordingSessionID = UUID()
    private var captureSessionID = UUID()
    /// Drops a stale screenshot if the hotkey fires again while SCK is still capturing.
    private var captureStartID = UUID()
    private var ocrRequestID = UUID()
    private var ocrSelection: ScreenshotRect?
    private var shouldOpenOCRAfterSelection = false
    private var translationPreviousPanelLevel: NSWindow.Level?
    /// Session cursor into `recentScreenshotRegions` (`-1` = not applied yet).
    private var regionHistoryIndex: Int = -1

    /// Live style for overlay preview + export — always rebuilt from live fields.
    var sessionStyle: ScreenshotStyle {
        get { currentSessionStyle }
        set { applySessionStyle(newValue) }
    }

    var exportStyle: ScreenshotStyle { sessionStyle }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var isEditingText: Bool { textDraft != nil }
    var isTextTool: Bool { annotationTool == .text }
    var isMosaicTool: Bool { annotationTool == .mosaic }
    var isTranslationAvailable: Bool {
        ScreenshotTranslationProviderResolver.preferredProvider != nil
    }
    var isTranslationInProgress: Bool {
        if case .translating = translationState { return true }
        return false
    }
    private func assignedHotKeyDisplay(_ keyPath: KeyPath<AppSettings, HotKey>, fallback: HotKey) -> String? {
        let key = appState?.settings[keyPath: keyPath] ?? fallback
        return key.isAssigned ? key.displayString : nil
    }

    var pinHotKeyDisplay: String? { assignedHotKeyDisplay(\.pinHotKey, fallback: .pinDefault) }
    var copyHotKeyDisplay: String? { assignedHotKeyDisplay(\.copyHotKey, fallback: .copyDefault) }
    var saveHotKeyDisplay: String? { assignedHotKeyDisplay(\.screenshotSaveHotKey, fallback: .screenshotSaveDefault) }
    var longCaptureHotKeyDisplay: String? {
        assignedHotKeyDisplay(\.screenshotLongCaptureHotKey, fallback: .screenshotLongCaptureDefault)
    }
    var ocrHotKeyDisplay: String? { assignedHotKeyDisplay(\.screenshotOCRHotKey, fallback: .screenshotOCRDefault) }
    var recordHotKeyDisplay: String? { assignedHotKeyDisplay(\.screenshotRecordHotKey, fallback: .screenshotRecordDefault) }
    var colorPickerHotKeyDisplay: String? {
        assignedHotKeyDisplay(\.screenshotColorPickerHotKey, fallback: .screenshotColorPickerDefault)
    }

    var pickedColorDisplayString: String? {
        guard let pickedPreview else { return nil }
        return PickedColorFormatting.string(pickedPreview, format: pickedFormat)
    }

    /// 十字准星中心就是采样点。旧取色器把左上角 Y 坐标直接当作
    /// AppKit（左下角原点）的热点，实际采样点会偏离尖端约 14pt。
    private static let eyedropperCursor: NSCursor = {
        let extent: CGFloat = 17
        let mid: CGFloat = 8
        let img = NSImage(size: NSSize(width: extent, height: extent))
        img.lockFocus()
        NSColor.clear.setFill()
        NSRect(origin: .zero, size: NSSize(width: extent, height: extent)).fill()

        func drawCross(color: NSColor, width: CGFloat, gap: CGFloat) {
            color.setStroke()
            let path = NSBezierPath()
            path.lineWidth = width
            path.lineCapStyle = .square
            path.move(to: NSPoint(x: 1, y: mid))
            path.line(to: NSPoint(x: mid - gap, y: mid))
            path.move(to: NSPoint(x: mid + gap, y: mid))
            path.line(to: NSPoint(x: extent - 1, y: mid))
            path.move(to: NSPoint(x: mid, y: 1))
            path.line(to: NSPoint(x: mid, y: mid - gap))
            path.move(to: NSPoint(x: mid, y: mid + gap))
            path.line(to: NSPoint(x: mid, y: extent - 1))
            path.stroke()
        }

        drawCross(color: NSColor.white.withAlphaComponent(0.95), width: 3, gap: 2.5)
        drawCross(color: NSColor.black, width: 1, gap: 2.5)
        img.unlockFocus()
        return NSCursor(image: img, hotSpot: NSPoint(x: mid, y: mid))
    }()

    private static let northwestSoutheastResizeCursor = diagonalResizeCursor(
        symbolName: "arrow.up.left.and.arrow.down.right"
    )
    private static let northeastSouthwestResizeCursor = diagonalResizeCursor(
        symbolName: "arrow.up.right.and.arrow.down.left"
    )

    private static func diagonalResizeCursor(symbolName: String) -> NSCursor {
        guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: L("调整截图选区", "Resize screenshot selection")) else {
            return .crosshair
        }
        let image = symbol.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        ) ?? symbol
        image.size = NSSize(width: 18, height: 18)
        return NSCursor(image: image, hotSpot: NSPoint(x: 9, y: 9))
    }

    static let strokeWidthRange: ClosedRange<Double> = ScreenshotStyle.strokeWidthRange
    static let textFontRange: ClosedRange<Double> = ScreenshotStyle.textFontRange
    static let mosaicBlockSizeRange: ClosedRange<Double> = ScreenshotStyle.mosaicBlockSizeRange
    static let cornerRadiusRange: ClosedRange<Double> = 0...120
    static let rectangleCornerRadiusRange: ClosedRange<Double> = ScreenshotStyle.rectangleCornerRadiusRange
    static let contentPaddingRange: ClosedRange<Double> = 0...120
    static let defaultTextFontNormalized: Double = ScreenshotStyle.defaultTextFontNormalized
    private var configuredElementSnapDelayMilliseconds: Int {
        ScreenshotStyle.clampedElementSnapDelayMilliseconds(
            appState?.settings.screenshotStyle.elementSnapDelayMilliseconds
                ?? ScreenshotStyle.defaultElementSnapDelayMilliseconds
        )
    }
    private var elementSnapDelayNanoseconds: UInt64 {
        UInt64(configuredElementSnapDelayMilliseconds) * 1_000_000
    }
    private static let uiElementMovementThreshold: Double = 3
    private static let uiElementScrollLockedMovementThreshold: Double = 10
    private static let scrollHintHideDelayNanoseconds: UInt64 = 1_500_000_000
    /// Leading-edge / latest-wins coalescing window when `elementSnapDelayMilliseconds == 0`.
    private static let uiElementCoalesceIntervalNanoseconds: UInt64 = 20_000_000
    /// Progressive zero-delay wake retries (300 ms → 800 ms → 1800 ms) triggered
    /// only when Chromium/Electron AX wake was freshly issued.
    private static let uiElementWakeRetryDelaysNanoseconds: [UInt64] = [
        300_000_000,
        500_000_000,
        1_000_000_000
    ]

    private enum CursorKind: Equatable {
        case arrow
        case crosshair
        case eyedropper
        case openHand
        case closedHand
        case resizeLeftRight
        case resizeUpDown
        case resizeNWSE
        case resizeNESW
    }

    private weak var appState: AppState?
    private var panel: ScreenshotOverlayPanel?
    /// 保存对话框独占交互，阻止快捷键重开截图或修改待保存选区。
    private var activeSavePanel: NSSavePanel?
    private var dragSession: DragSession? {
        didSet {
            let active = dragSession != nil
            if isDragging != active {
                isDragging = active
            }
        }
    }
    private var localKeyMonitor: Any?
    private var localMouseMonitor: Any?
    private var uiElementDetectionTask: Task<Void, Never>?
    private var uiElementCancellation: ScreenshotUIElementDetector.CancellationFlag?
    private var inFlightProbeWindowID: CGWindowID?
    private var lastProbeDispatchUptime: UInt64 = 0
    private var pendingCoalescedLocation: NSPoint?
    private var coalescedFlushTask: Task<Void, Never>?
    private var uiElementWakeRetryTask: Task<Void, Never>?
    private var uiElementDetectionRequestID = UUID()
    private var uiElementCandidatePoint: NSPoint?
    private var currentHoverWindowID: CGWindowID?
    private var spatialIndex = ScreenshotSpatialIndex()
    private var axSessionContext: ScreenshotUIElementDetector.SessionContext = .empty
    private var activeCursorKind: CursorKind?
    private var pointerMovementGeneration = 0
    private var uiElementAutoSelectionSuppressed = false
    private var hoverSnapHierarchy: ScreenshotSnapHierarchy = .empty
    private var isScrollLevelLocked = false
    private var scrollAccumulator = ScreenshotSnapScrollAccumulator()
    private var scrollHintHideTask: Task<Void, Never>?
    private var hasDetectedElementsForCurrentPoint = false
    private var onPermissionNeeded: (() -> Void)?
    /// Snapshots of `annotations` for ⌘Z / ⇧⌘Z.
    private var undoStack: [[ScreenshotAnnotation]] = []
    private var redoStack: [[ScreenshotAnnotation]] = []

    func configure(
        appState: AppState,
        onPermissionNeeded: @escaping () -> Void
    ) {
        self.appState = appState
        self.onPermissionNeeded = onPermissionNeeded
    }

    func start(autoOpenOCR: Bool = false) {
        guard activeSavePanel == nil else { return }
        switch phase {
        case .countdown, .recording, .exporting, .scrollingCapture:
            statusMessage = L("录制、长截图或导出中，请先结束当前任务。", "Recording, scrolling capture, or export is in progress. Finish it first.")
            DiagnosticLogger.warn(.screenshot, "start denied=busy phase=\(phase)")
            return
        case .idle, .selecting, .annotating:
            break
        }

        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
            if !CGPreflightScreenCaptureAccess() {
                statusMessage = L("需要屏幕录制权限才能截图。", "Screen Recording permission is required to take screenshots.")
                DiagnosticLogger.warn(.screenshot, "start denied=screenCapture")
                onPermissionNeeded?()
                return
            }
        }

        // Capture immediately while PastePlus panels (history / todo / settings / collage)
        // stay on-screen so users can document their own UI. The overlay freezes this frame.
        let startID = UUID()
        captureStartID = startID
        Task { @MainActor in
            await beginCapture(autoOpenOCR: autoOpenOCR, startID: startID)
        }
    }

    private func beginCapture(autoOpenOCR: Bool, startID: UUID) async {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
                ?? NSScreen.main
                ?? NSScreen.screens.first else {
            statusMessage = L("无法确定当前屏幕。", "Unable to determine the current display.")
            DiagnosticLogger.error(.screenshot, "capture failed=noScreen")
            return
        }

        let capturedImage = await captureDisplay(screen: screen)
        guard startID == captureStartID else { return }
        guard let cgImage = capturedImage else {
            statusMessage = L("截取屏幕失败，请检查屏幕录制权限。", "Screen capture failed. Check Screen Recording permission.")
            DiagnosticLogger.error(.screenshot, "capture failed=noImage")
            onPermissionNeeded?()
            return
        }
        DiagnosticLogger.info(
            .screenshot,
            "capture began ocr=\(autoOpenOCR) size=\(cgImage.width)x\(cgImage.height)"
        )

        // Preserve the current overlay in the captured frame before closing its session.
        // This makes repeated screenshots deterministic instead of relying on window-close timing.
        if phase == .selecting || phase == .annotating {
            cancel()
        }
        shouldOpenOCRAfterSelection = autoOpenOCR

        screenImage = cgImage
        baselineScreenImage = cgImage
        mosaicPreviewImage = nil
        captureSessionID = UUID()
        imageRenderTask?.cancel()
        imageRenderTask = nil
        invalidateOCRCache()
        screenFrame = screen.frame
        baselineScreenFrame = screen.frame
        baselineDisplayUUID = displayUUID(for: screen)
        currentDisplayUUID = baselineDisplayUUID
        toolSizeDisplayKey = Self.toolSizeDisplayKey(for: screen)
        screenPreviewImage = nsImage(from: cgImage, screenFrame: screen.frame)
        windowCandidates = collectWindowCandidates(on: screen)
        windows = windowCandidates.map(\.rect)
        spatialIndex.reset(
            windows: windowCandidates.map {
                ScreenshotSpatialIndex.WindowEntry(
                    windowID: $0.windowID,
                    rect: $0.rect,
                    processID: $0.processID
                )
            }
        )
        axSessionContext = ScreenshotUIElementDetector.makeSessionContext(
            for: windowCandidates.map(\.processID)
        )
        // Copy settings style so in-session slider edits are used for preview AND export.
        applySessionStyle(appState?.settings.screenshotStyle ?? .default)
        phase = .selecting
        annotations = []
        undoStack = []
        redoStack = []
        selection = nil
        draftSelection = nil
        draftAnnotation = nil
        textDraft = nil
        activeCursorKind = nil
        resetUIElementRecognition()
        let initialWindow = spatialIndex.window(atX: Double(mouse.x), y: Double(mouse.y))
        if let initialWindow {
            ScreenshotUIElementDetector.prewarmManualWakeIfNeeded(
                processID: initialWindow.processID,
                sessionContext: axSessionContext,
                generation: ScreenshotUIElementDetector.currentWakeGeneration()
            )
        }
        currentHoverWindowID = initialWindow?.windowID
        hoverWindow = initialWindow?.rect
        hoverSnapHierarchy = ScreenshotSnapHierarchy.build(
            candidates: [],
            preferredRect: nil,
            windowRect: hoverWindow,
            screenBounds: screenBoundsRect
        )
        hoverSnapTarget = hoverSnapHierarchy.current ?? ScreenshotHoverPolicy.resolve(
            element: nil,
            window: hoverWindow,
            screenBounds: screenBoundsRect
        )
        if hoverTarget != .none {
            hoverTarget = .none
        }
        isDraggingMove = false
        dragSession = nil
        isPickingColor = false
        pickedPreview = nil
        pickLoupePixels = []
        pickedFormat = appState?.settings.pickedColorFormat ?? .hex
        regionHistoryIndex = -1
        activeRegionEntryID = nil
        snapshotRestoreID = UUID()
        statusMessage = nil
        isLongImageSession = false
        scrollStripCount = 0
        scrollEstimatedHeight = 0
        scrollStatusHint = nil
        clearPreScrollSnapshot()

        let panel = ScreenshotOverlayPanel(screen: screen)
        self.panel = panel
        panel.setContent(
            ScreenshotOverlayView(
                controller: self,
                previewImage: screenPreviewImage ?? nsImage(from: cgImage, screenFrame: screen.frame)
            )
        )
        panel.show()
        installMonitors()
        // Always start initial element detection at t=0 with zero dwell.
        scheduleUIElementDetection(
            at: mouse,
            movementGeneration: pointerMovementGeneration,
            delayNanoseconds: 0
        )
        // Prefer key focus without a full app-activation flash when possible.
        if NSApp.isActive {
            panel.makeKey()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func cancel() {
        // 取消仍在等待 SCK 返回的截图，避免旧任务稍后重新打开覆盖层。
        captureStartID = UUID()
        captureSessionID = UUID()
        imageRenderTask?.cancel()
        imageRenderTask = nil
        recordingSessionID = UUID()
        scrollingSessionID = UUID()
        recordExportTask?.cancel()
        recordExportTask = nil
        if phase == .countdown || phase == .recording || phase == .exporting {
            recordPrepareTask?.cancel()
            recordPrepareTask = nil
            recordSession?.cancel()
            recordSession = nil
        }
        if phase == .scrollingCapture || scrollingSession != nil {
            scrollingSession?.cancel()
            scrollingSession = nil
            leaveClickThroughScrollingChrome(restoreAnnotating: false)
        }
        dismissRecordPopover()
        discardRecordingResult(pendingRecordingResult)
        pendingRecordingResult = nil
        leaveClickThroughRecordingChrome(restoreAnnotating: false)
        tearDownSession()
    }

    func confirmSelectionFromDrag() {
        guard phase == .selecting else { return }
        let candidate = draftSelection ?? selection
        guard let candidate, ScreenshotSelectionPolicy.isValidSelection(candidate) else {
            draftSelection = nil
            dragSession = nil
            return
        }
        invalidateUIElementCandidate(suppress: true)
        invalidateOCRCache()
        selection = ScreenshotSelectionPolicy.clamp(candidate, to: screenBoundsRect)
        draftSelection = nil
        dragSession = nil
        enterAnnotating()
    }

    func selectWindow(_ window: ScreenshotRect) {
        guard phase == .selecting else { return }
        guard let clipped = window.intersection(with: screenBoundsRect),
              ScreenshotSelectionPolicy.isValidSelection(clipped) else {
            return
        }
        resetUIElementRecognition()
        invalidateOCRCache()
        selection = clipped
        draftSelection = nil
        dragSession = nil
        enterAnnotating()
    }

    func copyAndClose() {
        guard commitTextDraft() else { return }
        guard let snapshot = currentRenderSnapshot() else {
            statusMessage = L("导出图片失败。", "Failed to export image.")
            return
        }
        let sessionID = captureSessionID
        phase = .exporting
        statusMessage = L("正在生成图片…", "Rendering image…")
        imageRenderTask?.cancel()
        imageRenderTask = Task { @MainActor [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    ScreenshotRenderer.renderPNG(
                        source: snapshot.source,
                        screenFrame: snapshot.screenFrame,
                        selection: snapshot.selection,
                        annotations: snapshot.annotations,
                        style: snapshot.style
                    )
                }
            }
            let data = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self,
                  !Task.isCancelled,
                  self.captureSessionID == sessionID else { return }
            self.imageRenderTask = nil
            guard let data else {
                self.phase = .annotating
                self.statusMessage = L("导出图片失败。", "Failed to export image.")
                return
            }
            guard self.writePNGToPasteboard(data) else {
                self.phase = .annotating
                self.statusMessage = L("无法写入系统剪贴板。", "Could not write to system clipboard.")
                return
            }
            SoundFeedbackManager.shared.play(.screenshotComplete)
            self.persistSessionStyle()
            self.tearDownSession()
        }
    }

    /// 双击已有文字进入编辑；空白双击完成截图，组词和已有草稿优先。
    func handleAnnotatingDoubleClick(at location: NSPoint) -> Bool {
        guard phase == .annotating else { return false }
        guard !isPickingColor, !isOCRPresented,
              textDraft?.annotationID == nil,
              textDraft?.text.isEmpty != false,
              !PanelEventRouting.hasMarkedText(in: panel) else { return false }
        let x = Double(location.x)
        let y = Double(location.y)
        if isPointerOverAnnotationChrome(x: x, y: y) { return false }
        guard let selection, selection.contains(x: x, y: y) else { return false }
        if let hit = hitAnnotation(atScreenX: x, y: y, selection: selection), hit.kind == .text {
            beginTextEdit(hit)
            return true
        }
        dragSession = nil
        draftAnnotation = nil
        textDraft = nil
        isDraggingMove = false
        copyAndClose()
        return true
    }

    /// Pin the rendered screenshot above other windows (including fullscreen apps).
    func pinToScreen() {
        guard commitTextDraft() else { return }
        guard let selection else {
            statusMessage = L("导出图片失败。", "Failed to export image.")
            return
        }
        // Pin uses crop size 1:1 (no export padding/shadow) so it is not enlarged.
        var pinStyle = sessionStyle
        pinStyle.contentPadding = 0
        pinStyle.shadowEnabled = false
        guard let snapshot = currentRenderSnapshot(style: pinStyle) else {
            statusMessage = L("导出图片失败。", "Failed to export image.")
            return
        }
        let sessionID = captureSessionID
        phase = .exporting
        statusMessage = L("正在生成贴图…", "Creating pin…")
        imageRenderTask?.cancel()
        imageRenderTask = Task { @MainActor [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    ScreenshotRenderer.renderPNG(
                        source: snapshot.source,
                        screenFrame: snapshot.screenFrame,
                        selection: snapshot.selection,
                        annotations: snapshot.annotations,
                        style: snapshot.style
                    )
                }
            }
            let data = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self,
                  !Task.isCancelled,
                  self.captureSessionID == sessionID else { return }
            self.imageRenderTask = nil
            guard let data, let image = NSImage(data: data) else {
                self.phase = .annotating
                self.statusMessage = L("导出图片失败。", "Failed to export image.")
                return
            }
            self.persistSessionStyle()
            let displaySize = NSSize(width: selection.width, height: selection.height)
            let anchor = NSPoint(x: selection.midX, y: selection.midY)
            let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) })
                ?? NSScreen.screens.first(where: {
                    NSPointInRect(NSEvent.mouseLocation, $0.frame)
                })
            guard ScreenshotPinBoard.shared.canPin(
                image: image,
                displaySize: displaySize,
                anchorCenter: anchor,
                preferredScreen: screen
            ) else {
                self.phase = .annotating
                self.statusMessage = L("贴图数量或内存预算已达上限，请先关闭旧贴图。", "Pin count or memory limit reached. Close an older pin first.")
                return
            }

            // 钉图主动写入历史库，不改写系统剪贴板；超预算或只读状态时降级为未关联钉图，不阻断贴图。
            let persistedRecord: ClipboardRecord?
            if let appState = self.appState {
                persistedRecord = await appState.insertClipboardPayload(
                    .image(data: data, fileExtension: "png"),
                    sourceApplicationName: "PastePlus",
                    sourceApplicationBundleIdentifier: Bundle.main.bundleIdentifier
                )
                if persistedRecord == nil {
                    DiagnosticLogger.warn(.screenshot, "pin history ingest skipped")
                }
            } else {
                persistedRecord = nil
            }
            guard !Task.isCancelled,
                  self.captureSessionID == sessionID else { return }

            guard ScreenshotPinBoard.shared.pin(
                image: image,
                displaySize: displaySize,
                anchorCenter: anchor,
                preferredScreen: screen,
                recordID: persistedRecord?.id,
                isImageContent: true,
                fallbackPNGData: persistedRecord == nil ? data : nil
            ) else {
                self.phase = .annotating
                self.statusMessage = L("贴图数量或内存预算已达上限，请先关闭旧贴图。", "Pin count or memory limit reached. Close an older pin first.")
                return
            }
            SoundFeedbackManager.shared.play(.screenshotComplete)
            self.tearDownSession()
        }
    }

    func download() {
        guard phase == .annotating, activeSavePanel == nil else { return }
        guard commitTextDraft() else { return }
        guard let snapshot = currentRenderSnapshot() else {
            statusMessage = L("导出图片失败。", "Failed to export image.")
            return
        }
        let sessionID = captureSessionID
        let previousLevel = panel?.level
        panel?.level = .normal
        let savePanel = NSSavePanel()
        activeSavePanel = savePanel
        savePanel.allowedContentTypes = [.png]
        savePanel.canCreateDirectories = true
        savePanel.isExtensionHidden = false
        savePanel.nameFieldStringValue = ScreenRecordExporter.exportFileName(
            timestamp: formattedTimestamp(),
            pathExtension: "png"
        )
        savePanel.message = L("将截图保存为 PNG", "Save screenshot as PNG")
        savePanel.directoryURL = ClipboardRecordExport.resolvedDirectory(
            configuredPath: appState?.settings.exportDirectoryPath ?? ""
        )
        savePanel.begin { [weak self] response in
            guard let self, self.activeSavePanel === savePanel else { return }
            self.activeSavePanel = nil
            guard self.captureSessionID == sessionID else { return }
            if let previousLevel {
                self.panel?.level = previousLevel
                self.panel?.orderFrontRegardless()
            }
            guard response == .OK, let url = savePanel.url else { return }
            self.phase = .exporting
            self.statusMessage = L("正在生成图片…", "Rendering image…")
            self.imageRenderTask?.cancel()
            self.imageRenderTask = Task { @MainActor [weak self] in
                do {
                    let work = Task.detached(priority: .userInitiated) {
                        try Task.checkCancellation()
                        guard let data = autoreleasepool(invoking: {
                            ScreenshotRenderer.renderPNG(
                                source: snapshot.source,
                                screenFrame: snapshot.screenFrame,
                                selection: snapshot.selection,
                                annotations: snapshot.annotations,
                                style: snapshot.style
                            )
                        }) else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        try Task.checkCancellation()
                        try data.write(to: url, options: [.atomic])
                    }
                    try await withTaskCancellationHandler {
                        try await work.value
                    } onCancel: {
                        work.cancel()
                    }
                    guard let self,
                          !Task.isCancelled,
                          self.captureSessionID == sessionID else { return }
                    self.imageRenderTask = nil
                    SoundFeedbackManager.shared.play(.screenshotComplete)
                    self.persistSessionStyle()
                    self.tearDownSession()
                } catch is CancellationError {
                    // 原子写入没有半成品；取消时不能删除用户原有的同名文件。
                    return
                } catch {
                    guard let self, self.captureSessionID == sessionID else { return }
                    self.imageRenderTask = nil
                    self.phase = .annotating
                    self.statusMessage = L("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - OCR / translation

    func toggleOCR() {
        guard phase == .annotating, let selection else { return }
        if isOCRPresented {
            closeOCR()
            return
        }

        guard commitTextDraft() else { return }
        if isPickingColor {
            stopColorPicker(copy: false)
        }
        dismissRecordPopover()
        statusMessage = nil

        if ocrSelection != selection {
            invalidateOCRCache()
        }
        isOCRPresented = true

        switch ocrState {
        case .recognizing, .empty, .failed, .ready:
            break
        case .idle:
            startOCRRecognition()
        }
        setCursor(.arrow)
    }

    func closeOCR() {
        isOCRPresented = false
        if case .translating = translationState {
            translationRequest = nil
            translationState = .idle
        }
        restoreTranslationPanelLevel()
        hoverTarget = .none
        dragSession = nil
        applyCursor(for: .none, dragging: false)
    }

    func retryOCR() {
        guard phase == .annotating, selection != nil else { return }
        isOCRPresented = true
        startOCRRecognition()
    }

    // 识别出的文字和译文与截图、拼图、取色值一样记入历史（来源 PastePlus），Windows 版相同。
    func copyOCRTranscript() {
        guard let text = ocrResult?.transcript, !text.isEmpty else { return }
        if ClipboardCoordinator.shared.writeString(text, policy: .ingestOnce(.text(text))) {
            statusMessage = L("已复制 OCR 全文", "Copied full OCR text")
        } else {
            statusMessage = L("无法写入系统剪贴板。", "Could not write to system clipboard.")
        }
    }

    func copyOCRSelection(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if ClipboardCoordinator.shared.writeString(text, policy: .ingestOnce(.text(text))) {
            statusMessage = L("已复制所选文字", "Copied selected text")
        } else {
            statusMessage = L("无法写入系统剪贴板。", "Could not write to system clipboard.")
        }
    }

    func copyTranslation() {
        guard let text = translationResult?.translatedText, !text.isEmpty else { return }
        if ClipboardCoordinator.shared.writeString(text, policy: .ingestOnce(.text(text))) {
            statusMessage = L("已复制译文", "Copied translation")
        } else {
            statusMessage = L("无法写入系统剪贴板。", "Could not write to system clipboard.")
        }
    }

    func requestFullTranslation() {
        guard let text = ocrResult?.transcript, !text.isEmpty else { return }
        requestTranslation(text, scope: .fullTranscript)
    }

    func requestSelectionTranslation(_ text: String) {
        requestTranslation(text, scope: .selection)
    }

    func retryTranslation() {
        guard let request = translationRequest else { return }
        requestTranslation(request.text, scope: request.scope)
    }

    func finishTranslation(
        requestID: UUID,
        result: Result<ScreenshotTranslationResult, Error>
    ) {
        guard translationRequest?.id == requestID else { return }
        restoreTranslationPanelLevel()
        switch result {
        case let .success(output):
            translationResult = output
            translationState = .ready(output.scope)
        case let .failure(error):
            translationResult = nil
            translationState = .failed(L("翻译失败：\(error.localizedDescription)", "Translation failed: \(error.localizedDescription)"))
        }
    }

    func setPreparingTranslationLanguages(_ preparing: Bool) {
        if preparing {
            guard translationPreviousPanelLevel == nil, let panel else { return }
            translationPreviousPanelLevel = panel.level
            panel.level = .normal
        } else {
            restoreTranslationPanelLevel()
        }
    }

    private func requestTranslation(_ rawText: String, scope: ScreenshotTranslationScope) {
        guard isTranslationAvailable else {
            translationState = .failed(L("系统翻译需要 macOS 15 或更高版本。", "System Translation requires macOS 15 or later."))
            return
        }
        guard !isTranslationInProgress else { return }
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let request = ScreenshotTranslationRequest(text: text, scope: scope)
        translationRequest = request
        translationResult = nil
        translationState = .translating(scope)
        statusMessage = nil
    }

    private func startOCRRecognition() {
        ocrTask?.cancel()
        ocrTask = nil
        let requestID = UUID()
        ocrRequestID = requestID
        ocrResult = nil
        translationRequest = nil
        translationResult = nil
        translationState = .idle
        guard let source = screenImage, let selection else {
            ocrState = .failed(L("无法读取当前截图选区。", "Unable to read the current screenshot selection."))
            return
        }
        guard let cropped = ScreenshotRenderer.crop(
            source: source,
            screenFrame: screenFrame,
            selection: selection
        ) else {
            ocrState = .failed(L("无法读取当前截图选区。", "Unable to read the current screenshot selection."))
            return
        }

        ocrSelection = selection
        ocrState = .recognizing
        let sessionID = captureSessionID
        let requestedSelection = selection
        let preferredLocales = preferredOCRLocales

        ocrTask = Task { @MainActor [weak self] in
            do {
                let result = try await ScreenshotOCRService.recognize(
                    cropped,
                    preferredLocales: preferredLocales
                )
                guard let self,
                      !Task.isCancelled,
                      self.captureSessionID == sessionID,
                      self.ocrRequestID == requestID,
                      self.ocrSelection == requestedSelection else { return }
                self.ocrTask = nil
                self.ocrResult = result
                self.ocrState = result.transcript.isEmpty ? .empty : .ready
            } catch is CancellationError {
                return
            } catch {
                guard let self,
                      self.captureSessionID == sessionID,
                      self.ocrRequestID == requestID,
                      self.ocrSelection == requestedSelection else { return }
                self.ocrTask = nil
                self.ocrResult = nil
                self.ocrState = .failed(L("文字识别失败：\(error.localizedDescription)", "Text recognition failed: \(error.localizedDescription)"))
            }
        }
    }

    private var preferredOCRLocales: [String] {
        var values = ["en-US", "zh-Hans"]
        values.append(contentsOf: Locale.preferredLanguages)
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private func invalidateOCRCache() {
        ocrTask?.cancel()
        ocrTask = nil
        ocrRequestID = UUID()
        ocrSelection = nil
        ocrResult = nil
        ocrState = .idle
        isOCRPresented = false
        translationRequest = nil
        translationResult = nil
        translationState = .idle
        restoreTranslationPanelLevel()
    }

    private func restoreTranslationPanelLevel() {
        guard let previousLevel = translationPreviousPanelLevel else { return }
        translationPreviousPanelLevel = nil
        panel?.level = previousLevel
        panel?.orderFrontRegardless()
    }

    func updateSessionCornerRadius(_ value: Double) {
        liveCornerRadius = min(
            max(value, Self.cornerRadiusRange.lowerBound),
            Self.cornerRadiusRange.upperBound
        )
        persistSessionStyle()
    }

    func updateSessionContentPadding(_ value: Double) {
        liveContentPadding = min(
            max(value, Self.contentPaddingRange.lowerBound),
            Self.contentPaddingRange.upperBound
        )
        persistSessionStyle()
    }

    func updateSessionShadowEnabled(_ enabled: Bool) {
        liveShadowEnabled = enabled
        persistSessionStyle()
    }

    func updateStrokeWidth(_ value: Double) {
        strokeWidthNormalized = min(
            max(value, Self.strokeWidthRange.lowerBound),
            Self.strokeWidthRange.upperBound
        )
        rememberToolSizes()
        persistSessionStyle()
    }

    func updateTextFontSize(_ value: Double) {
        textFontNormalized = min(
            max(value, Self.textFontRange.lowerBound),
            Self.textFontRange.upperBound
        )
        textDraft?.fontSizeNormalized = textFontNormalized
        rememberToolSizes()
        persistSessionStyle()
    }

    func updateArrowCurved(_ enabled: Bool) {
        arrowCurved = enabled
        persistSessionStyle()
    }

    func updateLineStyle(_ style: ScreenshotLineStyle) {
        lineStyle = style
        persistSessionStyle()
    }

    func updateRectangleCornerRadius(_ value: Double) {
        rectangleCornerRadius = min(
            max(value, Self.rectangleCornerRadiusRange.lowerBound),
            Self.rectangleCornerRadiusRange.upperBound
        )
        persistSessionStyle()
    }


    private func rememberToolSizes() {
        guard let toolSizeDisplayKey else { return }
        toolSizesByDisplay[toolSizeDisplayKey] = ScreenshotToolSizes(
            strokeWidthNormalized: strokeWidthNormalized,
            textFontNormalized: textFontNormalized
        )
    }

    private func applyToolSizes(for key: String?) {
        let sizes = currentSessionStyle.toolSizes(forDisplay: key)
        strokeWidthNormalized = sizes.strokeWidthNormalized
        textFontNormalized = sizes.textFontNormalized
    }

    /// 同一分辨率与缩放倍率的屏幕共享一组标注尺寸。
    private static func toolSizeDisplayKey(for screen: NSScreen) -> String {
        ScreenshotDisplayProfile.key(
            pointWidth: Double(screen.frame.width),
            pointHeight: Double(screen.frame.height),
            scale: Double(screen.backingScaleFactor)
        )
    }

    func updateMosaicBlockSize(_ value: Double) {
        let clamped = min(
            max(value, Self.mosaicBlockSizeRange.lowerBound),
            Self.mosaicBlockSizeRange.upperBound
        )
        guard let preview = makeMosaicPreview(blockSize: clamped) else {
            statusMessage = L("无法生成马赛克预览。", "Unable to generate mosaic preview.")
            return
        }
        mosaicBlockSize = clamped
        mosaicPreviewImage = preview
        persistSessionStyle()
    }

    func selectAnnotationTool(_ kind: ScreenshotAnnotationKind) {
        guard commitTextDraft() else { return }
        if isOCRPresented {
            closeOCR()
        }
        if kind == .mosaic, mosaicPreviewImage == nil {
            guard let preview = makeMosaicPreview(blockSize: mosaicBlockSize) else {
                statusMessage = L("无法生成马赛克预览。", "Unable to generate mosaic preview.")
                return
            }
            mosaicPreviewImage = preview
        }
        annotationTool = kind
        if rememberedAnnotationTool != kind {
            rememberedAnnotationTool = kind
            persistSessionStyle()
        }
    }

    /// 进入标注时选中工具：按设置沿用上次的工具或用默认工具；马赛克预览生成失败时退回矩形。
    private func restoreAnnotationTool() {
        annotationTool = currentSessionStyle.startingAnnotationTool
        guard annotationTool == .mosaic, mosaicPreviewImage == nil else { return }
        if let preview = makeMosaicPreview(blockSize: mosaicBlockSize) {
            mosaicPreviewImage = preview
        } else {
            annotationTool = .rectangle
        }
    }

    /// 改颜色：正在输入的文字草稿只改草稿；否则立即改点选的标注，没有点选时改最新添加的标注（可撤销），
    /// 同时作为之后新标注的颜色。
    func updateAnnotationColor(_ color: ScreenshotAnnotationColor) {
        if textDraft?.annotationID != nil, !commitTextDraft() { return }
        annotationColor = color
        if !color.isPreset { customAnnotationColor = color }
        // 记住颜色，下次截图时默认还是它。
        persistSessionStyle()
        if textDraft != nil {
            textDraft?.color = color
            return
        }
        guard phase == .annotating,
              let index = ScreenshotAnnotationRecolor.targetIndex(
                  in: annotations,
                  selectedID: selectedAnnotationID,
                  color: color
              ) else { return }
        recordUndoCheckpoint()
        annotations[index].color = color
        persistActiveRegionState()
    }

    /// 色盘里选好的颜色：成为色板最后一格，并像点色板一样立即生效。
    func pickCustomAnnotationColor(_ color: ScreenshotAnnotationColor) {
        updateAnnotationColor(color)
    }

    func toggleColorPicker() {
        guard phase == .annotating else { return }
        if isPickingColor {
            stopColorPicker(copy: false)
        } else {
            beginColorPicker()
        }
    }

    func beginColorPicker() {
        guard phase == .annotating else { return }
        guard commitTextDraft() else { return }
        closeOCR()
        dismissRecordPopover()
        isPickingColor = true
        dragSession = nil
        draftAnnotation = nil
        isDraggingMove = false
        hoverTarget = .none
        pickedFormat = appState?.settings.pickedColorFormat ?? .hex
        let mouse = NSEvent.mouseLocation
        pickPointerLocation = mouse
        updatePickedPreview(at: mouse)
        applyCursor(for: .none, dragging: false)
    }

    func stopColorPicker(copy: Bool) {
        guard isPickingColor else { return }
        if copy, let color = pickedPreview {
            let text = PickedColorFormatting.string(color, format: pickedFormat)
            ClipboardCoordinator.shared.writeString(
                text,
                policy: .ingestOnce(.text(text))
            )
            statusMessage = L("已复制 \(text)", "Copied \(text)")
        }
        isPickingColor = false
        pickedPreview = nil
        pickLoupePixels = []
        applyCursor(for: hoverTarget, dragging: false)
    }

    func cyclePickedColorFormat() {
        guard isPickingColor else { return }
        pickedFormat = pickedFormat.next
        appState?.updateSettings { $0.pickedColorFormat = pickedFormat }
    }

    func undo() {
        guard commitTextDraft() else { return }
        guard phase == .annotating, let previous = undoStack.popLast() else { return }
        redoStack.append(annotations)
        annotations = previous
        draftAnnotation = nil
        textDraft = nil
        persistActiveRegionState()
    }

    func redo() {
        guard commitTextDraft() else { return }
        guard phase == .annotating, let next = redoStack.popLast() else { return }
        undoStack.append(annotations)
        annotations = next
        draftAnnotation = nil
        textDraft = nil
        persistActiveRegionState()
    }

    /// 编辑文字标注时，快速粘贴的文本插入输入框光标处，而不是粘贴到其他应用。
    /// 返回 true 表示已由截图接管（包括非文本记录的提示）。
    func insertQuickPasteIntoTextDraft(_ record: ClipboardRecord) -> Bool {
        guard phase == .annotating, textDraft != nil else { return false }
        guard let raw = record.text ?? record.urlString, !raw.isEmpty else {
            statusMessage = L("文字标注只能粘贴文本", "Text annotations only accept text")
            NSSound.beep()
            return true
        }
        if let editor = panel?.firstResponder as? NSTextView {
            editor.insertText(raw, replacementRange: editor.selectedRange())
        } else {
            updateTextDraft((textDraft?.text ?? "") + raw)
        }
        return true
    }

    func updateTextDraft(_ text: String) {
        guard var draft = textDraft else { return }
        draft.text = text
        textDraft = draft
    }

    /// 组词期间不提交；一次完整编辑仅产生一个撤销节点。
    @discardableResult
    func commitTextDraft() -> Bool {
        guard let draft = textDraft else { return true }
        guard !PanelEventRouting.hasMarkedText(in: panel) else { return false }
        guard phase == .annotating, let selection else {
            textDraft = nil
            return true
        }
        let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            textDraft = nil
            return true
        }
        let frame = ScreenshotTextLayout.frame(
            text: trimmed,
            sequenceNumber: draft.sequenceNumber,
            fontSize: max(10, draft.fontSizeNormalized * min(selection.width, selection.height)),
            anchor: CGPoint(x: draft.anchorX * selection.width, y: draft.anchorY * selection.height),
            selectionSize: CGSize(width: selection.width, height: selection.height)
        )
        guard frame.maxX + ScreenshotTextLayout.horizontalPadding <= selection.width,
              frame.maxY + ScreenshotTextLayout.verticalPadding <= selection.height else {
            statusMessage = L("文字超出截图范围，请缩小字号或减少内容。", "Text exceeds the screenshot bounds. Reduce font size or shorten the text.")
            return false
        }
        statusMessage = nil
        textDraft = nil
        let startX = frame.minX / selection.width
        let startY = frame.minY / selection.height
        let endX = frame.maxX / selection.width
        let endY = frame.maxY / selection.height
        if let annotationID = draft.annotationID {
            guard let index = annotations.firstIndex(where: { $0.id == annotationID }) else { return true }
            let original = annotations[index]
            selectedAnnotationID = annotationID
            guard trimmed != original.text || draft.fontSizeNormalized != original.lineWidthNormalized
                || startX != original.startX || startY != original.startY
                || endX != original.endX || endY != original.endY else {
                return true
            }
            var edited = original.replacingText(
                trimmed,
                endX: endX,
                endY: endY,
                lineWidthNormalized: draft.fontSizeNormalized
            )
            edited.startX = startX
            edited.startY = startY
            recordUndoCheckpoint()
            annotations[index] = edited
        } else {
            recordUndoCheckpoint()
            annotations.append(
                ScreenshotAnnotation(
                    kind: .text,
                    startX: startX,
                    startY: startY,
                    endX: endX,
                    endY: endY,
                    lineWidthNormalized: draft.fontSizeNormalized,
                    text: trimmed,
                    color: draft.color,
                    sequenceNumber: draft.sequenceNumber
                )
            )
            selectedAnnotationID = annotations.last?.id
        }
        persistActiveRegionState()
        return true
    }

    func cancelTextDraft() {
        textDraft = nil
    }

    func toggleNumberedText() {
        guard commitTextDraft() else { return }
        numberedTextEnabled.toggle()
        persistSessionStyle()
    }

    // MARK: - Pointer handling (screen coordinates)

    func pointerMoved(to location: NSPoint) {
        let x = Double(location.x)
        let y = Double(location.y)

        if isPickingColor {
            pickPointerLocation = location
            updatePickedPreview(at: location)
            applyCursor(for: .none, dragging: false)
            return
        }

        if isOCRPresented {
            if hoverTarget != .none {
                hoverTarget = .none
            }
            setCursor(.arrow)
            return
        }

        switch phase {
        case .selecting:
            guard dragSession == nil else { return }
            pointerMovementGeneration += 1
            if hoverTarget != .none {
                hoverTarget = .none
            }
            applyCursor(for: .none, dragging: false)
            if isScrollLevelLocked,
               let candidatePoint = uiElementCandidatePoint,
               hypot(
                   Double(location.x - candidatePoint.x),
                   Double(location.y - candidatePoint.y)
               ) <= Self.uiElementScrollLockedMovementThreshold,
               hoverSnapTarget?.rect.contains(x: x, y: y) == true {
                return
            }
            clearScrollSnapState()
            handleSelectingPointerMove(to: location)

        case .annotating:
            guard dragSession == nil else { return }
            // Keep system pointer over toolbar chrome (approx. band below selection).
            if isPointerOverAnnotationChrome(x: x, y: y) {
                if hoverTarget != .none {
                    hoverTarget = .none
                }
                setCursor(.arrow)
                return
            }
            updateAnnotatingHover(x: x, y: y)
            applyCursor(for: hoverTarget, dragging: false)

        case .idle, .countdown, .recording, .exporting, .scrollingCapture:
            break
        }
    }

    func pointerDown(at location: NSPoint) {
        guard !isRestoringSnapshot else { return }
        let x = Double(location.x)
        let y = Double(location.y)

        if isPickingColor {
            updatePickedPreview(at: location)
            stopColorPicker(copy: true)
            return
        }

        if isOCRPresented {
            return
        }

        switch phase {
        case .selecting:
            // Keep hoverSnapTarget intact until mouse-up or drag start so a click
            // never flashes the dim overlay for one frame.
            dragSession = .selectingRegion(start: (x, y))
            draftSelection = nil
            hoverTarget = .none

        case .annotating:
            // Clicks on the annotation toolbar / popover are handled by SwiftUI — don't start draws.
            if isPointerOverAnnotationChrome(x: x, y: y) {
                return
            }
            // Finish open text editor when clicking elsewhere.
            guard commitTextDraft() else { return }
            guard let selection else { return }
            selectedAnnotationID = nil
            // Long-image fit rect is fixed (not resizable/movable).
            if !isLongImageSession,
               let handle = ScreenshotSelectionResize.handle(atX: x, y: y, in: selection) {
                invalidateOCRCache()
                dragSession = .resizingSelection(
                    origin: selection,
                    annotations: annotations,
                    handle: handle
                )
                hoverTarget = .resize(handle)
                isDraggingMove = true
                applyCursor(for: hoverTarget, dragging: true)
                return
            }
            if let hit = hitAnnotation(atScreenX: x, y: y, selection: selection) {
                selectedAnnotationID = hit.id
                annotationSelectionFeedbackID = UUID()
                dragSession = .movingAnnotation(id: hit.id, origin: hit, start: (x, y))
                hoverTarget = .annotation(hit.id)
                isDraggingMove = true
                applyCursor(for: hoverTarget, dragging: true)
                return
            }
            if !isLongImageSession, isSelectionMoveZone(x: x, y: y, selection: selection) {
                invalidateOCRCache()
                dragSession = .movingSelection(origin: selection, start: (x, y))
                hoverTarget = .selection
                isDraggingMove = true
                applyCursor(for: .selection, dragging: true)
                return
            }
            if selection.contains(x: x, y: y) {
                if annotationTool == .text {
                    beginTextDraft(atScreenX: x, y: y, selection: selection)
                    isDraggingMove = false
                    hoverTarget = .none
                    applyCursor(for: .none, dragging: false)
                    return
                }
                if annotationTool == .pen {
                    dragSession = .drawingPen
                    penStroke = [normalizedPoint(x: x, y: y, in: selection)]
                    lastPenScreenPoint = (x, y)
                    draftAnnotation = penAnnotation(points: penStroke, in: selection)
                    isDraggingMove = false
                    hoverTarget = .none
                    applyCursor(for: .none, dragging: false)
                    return
                }
                dragSession = .drawingAnnotation(start: (x, y))
                draftAnnotation = annotation(
                    kind: annotationTool,
                    from: (x, y),
                    to: (x, y),
                    in: selection
                )
                isDraggingMove = false
                hoverTarget = .none
                applyCursor(for: .none, dragging: false)
            }

        case .idle, .countdown, .recording, .exporting, .scrollingCapture:
            break
        }
    }

    func pointerDragged(to location: NSPoint) {
        guard !isRestoringSnapshot else { return }
        guard !isOCRPresented else { return }
        guard phase == .selecting || phase == .annotating else { return }
        let x = Double(location.x)
        let y = Double(location.y)

        switch dragSession {
        case let .selectingRegion(start):
            // A drag is explicit free selection, even if it began on an
            // automatically recognized element.
            invalidateUIElementCandidate(suppress: true)
            hoverWindow = nil
            hoverSnapTarget = nil
            var rect = ScreenshotSelectionPolicy.rect(
                from: start,
                to: (x, y),
                bounds: screenBoundsRect
            )
            rect = ScreenshotSnapPolicy.snapRect(proposed: rect, windows: windows)
            rect = ScreenshotSelectionPolicy.clamp(rect, to: screenBoundsRect)
            draftSelection = rect

        case let .drawingAnnotation(start):
            guard let selection else { return }
            lastDrawingPoint = location
            var end = (x: x, y: y)
            if annotationTool == .line, NSEvent.modifierFlags.contains(.shift) {
                end = ScreenshotLineGeometry.axisAligned(from: start, to: end)
            }
            let clampedEnd = (
                x: min(max(end.x, selection.minX), selection.maxX),
                y: min(max(end.y, selection.minY), selection.maxY)
            )
            draftAnnotation = annotation(
                kind: annotationTool,
                from: start,
                to: clampedEnd,
                in: selection
            )

        case .drawingPen:
            guard let selection else { return }
            let clamped = (
                x: min(max(x, selection.minX), selection.maxX),
                y: min(max(y, selection.minY), selection.maxY)
            )
            // 过密的采样只会让笔迹更重，不会更顺滑，平滑交给绘制时处理。
            if let last = lastPenScreenPoint, hypot(clamped.x - last.x, clamped.y - last.y) < 1.5 {
                return
            }
            lastPenScreenPoint = clamped
            penStroke.append(normalizedPoint(x: clamped.x, y: clamped.y, in: selection))
            draftAnnotation = penAnnotation(points: penStroke, in: selection)

        case let .movingSelection(origin, start):
            selection = ScreenshotSelectionMove.move(
                origin,
                dx: x - start.x,
                dy: y - start.y,
                bounds: screenBoundsRect
            )
            isDraggingMove = true

        case let .resizingSelection(origin, originAnnotations, handle):
            let resized = ScreenshotSelectionResize.resize(
                origin,
                handle: handle,
                toX: x,
                y: y,
                bounds: screenBoundsRect
            )
            selection = resized
            annotations = ScreenshotAnnotationTransform.rebase(
                originAnnotations,
                from: origin,
                to: resized
            )
            isDraggingMove = true

        case let .movingAnnotation(id, origin, start):
            guard let selection else { return }
            let dxNorm = (x - start.x) / max(selection.width, 1)
            // Screen Y up; normalized Y is top-left (down positive).
            let dyNorm = -((y - start.y) / max(selection.height, 1))
            let moved = origin.moved(dx: dxNorm, dy: dyNorm)
            if let index = annotations.firstIndex(where: { $0.id == id }) {
                annotations[index] = moved
            }
            isDraggingMove = true

        case nil:
            break
        }
    }

    func pointerUp(at location: NSPoint) {
        guard !isRestoringSnapshot else { return }
        guard !isOCRPresented else { return }
        guard phase == .selecting || phase == .annotating else { return }
        let x = Double(location.x)
        let y = Double(location.y)
        let session = dragSession
        dragSession = nil
        isDraggingMove = false
        lastDrawingPoint = nil

        switch session {
        case let .selectingRegion(start):
            let distance = hypot(x - start.x, y - start.y)
            if distance < 4 {
                draftSelection = nil
                if let target = resolveCommitTarget(at: location, fallbackPoint: NSPoint(x: start.x, y: start.y)) {
                    selectWindow(target.rect)
                }
            } else {
                confirmSelectionFromDrag()
            }

        case .drawingAnnotation:
            if let draft = draftAnnotation {
                let w = abs(draft.endX - draft.startX)
                let h = abs(draft.endY - draft.startY)
                // Ignore accidental dots.
                if w > 0.004 || h > 0.004 || draft.kind == .line || draft.kind == .arrow {
                    if draft.kind == .line || draft.kind == .arrow {
                        let dist = hypot(draft.endX - draft.startX, draft.endY - draft.startY)
                        if dist > 0.008 {
                            recordUndoCheckpoint()
                            annotations.append(draft)
                            selectedAnnotationID = draft.id
                        }
                    } else {
                        recordUndoCheckpoint()
                        annotations.append(draft)
                        selectedAnnotationID = draft.id
                    }
                }
            }
            draftAnnotation = nil

        case .drawingPen:
            if let selection, let draft = draftAnnotation, draft.kind == .pen {
                // 换算成屏幕点再量长度，忽略手滑点出的小点。
                let screenPoints = draft.points.map {
                    ScreenshotPoint(x: $0.x * selection.width, y: $0.y * selection.height)
                }
                if ScreenshotPenGeometry.length(of: screenPoints) > 4 {
                    recordUndoCheckpoint()
                    annotations.append(draft)
                    selectedAnnotationID = draft.id
                }
            }
            draftAnnotation = nil
            penStroke = []
            lastPenScreenPoint = nil

        case .movingSelection:
            break

        case let .resizingSelection(origin, _, _):
            if let selection, selection != origin {
                undoStack = undoStack.map {
                    ScreenshotAnnotationTransform.rebase($0, from: origin, to: selection)
                }
                redoStack = redoStack.map {
                    ScreenshotAnnotationTransform.rebase($0, from: origin, to: selection)
                }
            }

        case let .movingAnnotation(id, origin, _):
            // Commit move into undo history only when position changed.
            if let current = annotations.first(where: { $0.id == id }), current != origin {
                // Snapshot was not taken at drag start; rebuild checkpoint from pre-move state.
                var before = annotations
                if let index = before.firstIndex(where: { $0.id == id }) {
                    before[index] = origin
                    undoStack.append(before)
                    redoStack.removeAll()
                    if undoStack.count > 50 {
                        undoStack.removeFirst(undoStack.count - 50)
                    }
                }
            }

        case nil:
            break
        }

        if session != nil {
            persistActiveRegionState()
        }

        updateAnnotatingHover(x: x, y: y)
        applyCursor(for: hoverTarget, dragging: false)
    }

    func handleKey(_ event: NSEvent) -> Bool {
        // 绘制直线时按下或松开 Shift，立即刷新水平 / 竖直吸附。
        if event.type == .flagsChanged,
           case .drawingAnnotation = dragSession,
           annotationTool == .line,
           let lastDrawingPoint {
            pointerDragged(to: lastDrawingPoint)
            return false
        }
        guard event.type == .keyDown || (event.type == .flagsChanged && isPickingColor),
              activeSavePanel == nil,
              let window = keyboardEventWindow,
              window.isKeyWindow,
              PanelEventRouting.accepts(event, in: window),
              !PanelEventRouting.hasMarkedText(in: window) else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // 长按确认或取消键只作用一次，避免关闭输入控件后继续退出截图。
        if event.type == .keyDown, event.isARepeat, [36, 76, 53].contains(event.keyCode) {
            return true
        }

        // 录屏设置窗口优先处理自身输入，不影响后台尚未提交的文字标注。
        if showRecordPopover {
            if event.keyCode == 53 {
                dismissRecordPopover()
                return true
            }
            return false
        }

        // Eyedropper: Esc exits; Shift (left/right) cycles format.
        if isPickingColor {
            if event.keyCode == 53 {
                stopColorPicker(copy: false)
                return true
            }
            if event.type == .flagsChanged,
               (event.keyCode == 56 || event.keyCode == 60),
               flags.contains(.shift) {
                cyclePickedColorFormat()
                return true
            }
            return true
        }

        // 文字标注只接管 Esc 和回车，撤销交给原生文本编辑器。
        if textDraft != nil {
            switch event.keyCode {
            case 53: // Escape
                cancelTextDraft()
                return true
            case 36, 76: // Return
                commitTextDraft()
                return true
            default:
                return false
            }
        }

        // Let VisionKit and selectable OCR text receive copy / selection shortcuts.
        if isOCRPresented {
            if event.keyCode == 53 {
                closeOCR()
                return true
            }
            return false
        }

        // 其余文本输入保留原生快捷键。
        if event.isEditingText { return false }

        if isRestoringSnapshot {
            let settings = appState?.settings
            if let prev = settings?.previousScreenshotRegionHotKey, prev.matches(event) {
                restoreRememberedRegion(delta: -1)
                return true
            }
            if let next = settings?.nextScreenshotRegionHotKey, next.matches(event) {
                restoreRememberedRegion(delta: 1)
                return true
            }
            if event.keyCode == 53 {
                cancel()
            }
            return true
        }

        // ⌘Z / ⇧⌘Z
        if flags.contains(.command), event.keyCode == 6 {
            if phase == .annotating {
                if flags.contains(.shift) {
                    redo()
                } else {
                    undo()
                }
                return true
            }
            return false
        }

        // Restore remembered crop while selecting (or early annotating with empty canvas).
        // Defaults `,` / `.`.
        if canRestoreRememberedRegion {
            let settings = appState?.settings
            if let prev = settings?.previousScreenshotRegionHotKey, prev.matches(event) {
                restoreRememberedRegion(delta: -1)
                return true
            }
            if let next = settings?.nextScreenshotRegionHotKey, next.matches(event) {
                restoreRememberedRegion(delta: 1)
                return true
            }
        }

        // Configurable screenshot panel actions (annotation phase).
        if phase == .annotating, let settings = appState?.settings {
            if settings.copyHotKey.matches(event) {
                guard !event.isARepeat else { return true }
                copyAndClose()
                return true
            }
            if settings.pinHotKey.matches(event) {
                guard !event.isARepeat else { return true }
                pinToScreen()
                return true
            }
            if settings.screenshotSaveHotKey.matches(event) {
                guard !event.isARepeat else { return true }
                download()
                return true
            }
            if settings.screenshotLongCaptureHotKey.matches(event) {
                guard !event.isARepeat else { return true }
                beginScrollingCapture()
                return true
            }
            if settings.screenshotOCRHotKey.matches(event) {
                guard !event.isARepeat else { return true }
                toggleOCR()
                return true
            }
            if settings.screenshotRecordHotKey.matches(event) {
                guard !event.isARepeat else { return true }
                if isLongImageSession {
                    statusMessage = L("当前已是长图，暂不支持区域录屏。", "Region recording is unavailable for long screenshots.")
                    return true
                }
                openRecordPopover()
                return true
            }
            if settings.screenshotColorPickerHotKey.matches(event) {
                guard !event.isARepeat else { return true }
                toggleColorPicker()
                return true
            }
        }

        if phase == .scrollingCapture {
            switch event.keyCode {
            case 53: // Escape — cancel long capture, keep session
                cancelScrollingCapture()
                return true
            case 36, 76: // Return — finish
                finishScrollingCapture()
                return true
            default:
                return true
            }
        }

        if phase == .countdown {
            if event.keyCode == 53 {
                cancelRecording(discard: true)
                return true
            }
            return true
        }

        if phase == .recording {
            switch event.keyCode {
            case 53: // Escape — discard
                cancelRecording(discard: true)
                return true
            case 49: // Space — stop and export
                stopRecordingEarly()
                return true
            default:
                return true
            }
        }

        if phase == .exporting {
            if event.keyCode == 53 {
                if scrollingSession != nil || preScrollScreenImage != nil {
                    cancelScrollingCapture()
                    return true
                }
                cancel()
                return true
            }
            return true
        }

        switch event.keyCode {
        case 53: // Escape
            cancel()
            return true
        case 36, 76: // Return / keypad Enter
            if phase == .annotating {
                copyAndClose()
                return true
            }
            if phase == .selecting,
               let target = resolveCommitTarget(at: NSEvent.mouseLocation) {
                selectWindow(target.rect)
                return true
            }
            return true
        case 51, 117: // Delete / Forward Delete
            if phase == .annotating, let selectedAnnotationID {
                deleteAnnotation(id: selectedAnnotationID)
                return true
            }
            return false
        default:
            return false
        }
    }

    // MARK: - Region recording

    func openRecordPopover() {
        guard phase == .annotating, selection != nil else { return }
        guard !isLongImageSession else {
            statusMessage = L("当前已是长图，暂不支持区域录屏。", "Region recording is unavailable for long screenshots.")
            return
        }
        guard commitTextDraft() else { return }
        closeOCR()
        recordDraft = appState?.settings.screenRecordSettings ?? .default
        showRecordPopover = true
        statusMessage = nil
        presentRecordSettingsPanel()
    }

    func dismissRecordPopover() {
        showRecordPopover = false
        hideRecordSettingsPanel()
    }

    private func presentRecordSettingsPanel() {
        hideRecordSettingsPanel()
        guard let parent = panel, let selection else { return }
        let size = recordSettingsPanelSize
        let frame = Self.recordSettingsPanelFrame(
            selection: selection,
            size: size,
            screenFrame: screenFrame
        )
        let settingsPanel = RecordHUDPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        settingsPanel.isOpaque = false
        settingsPanel.backgroundColor = .clear
        settingsPanel.hasShadow = true
        settingsPanel.level = parent.level
        settingsPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        settingsPanel.isMovableByWindowBackground = true
        settingsPanel.hidesOnDeactivate = false
        settingsPanel.becomesKeyOnlyIfNeeded = false
        settingsPanel.ignoresMouseEvents = false
        settingsPanel.isFloatingPanel = true
        settingsPanel.appearance = PanelTheme.nsAppearance

        let hosting = NSHostingView(rootView: RecordSettingsPanelView(controller: self))
        hosting.appearance = PanelTheme.nsAppearance
        hosting.frame = NSRect(origin: .zero, size: size)
        settingsPanel.contentView = hosting
        recordSettingsPanel = settingsPanel
        parent.addChildWindow(settingsPanel, ordered: .above)
        settingsPanel.orderFrontRegardless()
        settingsPanel.makeKey()
    }

    private static let recordSettingsPanelWidth: CGFloat = 320

    /// Height follows the content (tip, GIF-only rows, …) instead of a hand-tuned constant.
    private var recordSettingsPanelSize: NSSize {
        let probe = NSHostingView(
            rootView: RecordSettingsPanelView(controller: self)
                .frame(width: Self.recordSettingsPanelWidth)
        )
        let fitted = probe.fittingSize.height
        return NSSize(
            width: Self.recordSettingsPanelWidth,
            height: fitted > 100 ? ceil(fitted) : 480
        )
    }

    /// One-line pitch for auto zoom inside the record popover until the user acts on it.
    var showsAutoZoomTip: Bool {
        !recordDraft.autoZoomEnabled && !recordDraft.autoZoomTipDismissed
    }

    /// Auto zoom choices are saved immediately so they stick even if recording is cancelled.
    func setAutoZoomEnabled(_ enabled: Bool) {
        recordDraft.autoZoomEnabled = enabled
        appState?.updateSettings { $0.screenRecordSettings.autoZoomEnabled = enabled }
        if enabled { dismissAutoZoomTip() }
        fitRecordSettingsPanelHeight()
    }

    func setAutoZoomIntensity(_ intensity: ScreenRecordAutoZoomIntensity) {
        recordDraft.autoZoomIntensity = intensity
        appState?.updateSettings { $0.screenRecordSettings.autoZoomIntensity = intensity }
    }

    func setAutoZoomSensitivity(_ sensitivity: ScreenRecordAutoZoomSensitivity) {
        recordDraft.autoZoomSensitivity = sensitivity
        appState?.updateSettings { $0.screenRecordSettings.autoZoomSensitivity = sensitivity }
    }

    /// Sound choices are saved immediately, like auto zoom.
    func setRecordSystemAudio(_ enabled: Bool) {
        recordDraft.recordSystemAudio = enabled
        appState?.updateSettings { $0.screenRecordSettings.recordSystemAudio = enabled }
    }

    /// Turning the microphone on asks for permission first; the switch stays off without it.
    func setRecordMicrophone(_ enabled: Bool) {
        guard enabled else {
            applyRecordMicrophone(false)
            return
        }
        guard ScreenRecordMicrophoneCapture.isSupported else {
            statusMessage = L("当前构建不支持录制麦克风", "Microphone recording is not supported in this build")
            return
        }
        if ScreenRecordMicrophoneCapture.isAuthorized {
            applyRecordMicrophone(true)
            return
        }
        // 权限弹窗的层级低于截图遮罩，询问期间先把遮罩降下来。
        let overlayLevel = panel?.level
        let popoverLevel = recordSettingsPanel?.level
        panel?.level = .normal
        recordSettingsPanel?.level = .normal
        Task { @MainActor [weak self] in
            let granted = await ScreenRecordMicrophoneCapture.requestAccess()
            guard let self else { return }
            if let overlayLevel { self.panel?.level = overlayLevel }
            if let popoverLevel { self.recordSettingsPanel?.level = popoverLevel }
            self.panel?.orderFrontRegardless()
            self.recordSettingsPanel?.orderFrontRegardless()
            self.applyRecordMicrophone(granted)
            if !granted {
                self.statusMessage = L(
                    "没有麦克风权限，请在「系统设置 › 隐私与安全性 › 麦克风」中允许 PastePlus",
                    "Microphone permission required. Allow PastePlus in System Settings › Privacy & Security › Microphone"
                )
            }
        }
    }

    private func applyRecordMicrophone(_ enabled: Bool) {
        recordDraft.recordMicrophone = enabled
        appState?.updateSettings { $0.screenRecordSettings.recordMicrophone = enabled }
    }

    func enableAutoZoomFromTip() {
        recordDraft.autoZoomEnabled = true
        recordDraft.autoZoomTipDismissed = true
        appState?.updateSettings {
            $0.screenRecordSettings.autoZoomEnabled = true
            $0.screenRecordSettings.autoZoomTipDismissed = true
        }
        statusMessage = L("已开启自动运镜，可在面板里调整镜头和灵敏度", "Auto-zoom enabled. Adjust zoom and sensitivity in the panel")
        fitRecordSettingsPanelHeight()
    }

    func dismissAutoZoomTip() {
        recordDraft.autoZoomTipDismissed = true
        appState?.updateSettings { $0.screenRecordSettings.autoZoomTipDismissed = true }
        fitRecordSettingsPanelHeight()
    }

    /// Shrinks the popover after the tip disappears, keeping its top edge in place.
    private func fitRecordSettingsPanelHeight() {
        guard let settingsPanel = recordSettingsPanel else { return }
        let size = recordSettingsPanelSize
        var frame = settingsPanel.frame
        frame.origin.y += frame.height - size.height
        frame.size = size
        settingsPanel.setFrame(frame, display: true)
        settingsPanel.contentView?.frame = NSRect(origin: .zero, size: size)
    }

    private func hideRecordSettingsPanel() {
        if let parent = panel, let child = recordSettingsPanel {
            parent.removeChildWindow(child)
        }
        recordSettingsPanel?.orderOut(nil)
        recordSettingsPanel?.close()
        recordSettingsPanel = nil
    }

    private static func recordSettingsPanelFrame(
        selection: ScreenshotRect,
        size: NSSize,
        screenFrame: CGRect
    ) -> NSRect {
        let screen = NSScreen.screens.first(where: { $0.frame == screenFrame })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(screenFrame) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? screenFrame
        let margin: CGFloat = 12
        let gap: CGFloat = 12
        let sel = NSRect(
            x: selection.minX,
            y: selection.minY,
            width: max(1, selection.width),
            height: max(1, selection.height)
        )
        var origin = NSPoint(
            x: sel.midX - size.width / 2,
            y: sel.maxY + gap
        )
        if origin.y + size.height > visible.maxY - margin {
            origin.y = sel.minY - gap - size.height
        }
        if origin.y < visible.minY + margin {
            origin.y = min(
                max(visible.minY + margin, sel.midY - size.height / 2),
                visible.maxY - margin - size.height
            )
            let rightX = sel.maxX + gap
            let leftX = sel.minX - gap - size.width
            if rightX + size.width <= visible.maxX - margin {
                origin.x = rightX
            } else if leftX >= visible.minX + margin {
                origin.x = leftX
            }
        }
        origin.x = min(
            max(origin.x, visible.minX + margin),
            visible.maxX - margin - size.width
        )
        origin.y = min(
            max(origin.y, visible.minY + margin),
            visible.maxY - margin - size.height
        )
        return NSRect(origin: origin, size: size)
    }

    // MARK: - Scrolling long capture

    func beginScrollingCapture() {
        guard phase == .annotating, let selection else { return }
        guard !isLongImageSession else {
            statusMessage = L("当前已是长图，请完成或取消后再试。", "Already in a long screenshot. Finish or cancel it first.")
            return
        }
        dismissRecordPopover()
        if isOCRPresented { closeOCR() }
        if isPickingColor { stopColorPicker(copy: false) }
        guard commitTextDraft() else { return }
        dragSession = nil
        draftAnnotation = nil
        statusMessage = nil
        scrollStatusHint = L("请向下滚动；若速度过快，检测会暂停并提示回滚恢复重叠", "Scroll down steadily. If too fast, detection pauses and prompts you to scroll back to restore overlap.")
        scrollStripCount = 0
        scrollEstimatedHeight = 0
        scrollComposePreviewImage = nil

        preScrollScreenImage = screenImage
        preScrollScreenFrame = screenFrame
        preScrollSelection = selection
        preScrollAnnotations = annotations
        preScrollPreviewImage = screenPreviewImage
        preScrollIsLongImageSession = isLongImageSession

        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let displayID = (NSScreen.screens.first(where: { $0.frame == screenFrame })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(screenFrame) })
            ?? NSScreen.main)?
            .deviceDescription[key] as? CGDirectDisplayID
            ?? CGMainDisplayID()

        let sessionID = UUID()
        scrollingSessionID = sessionID
        phase = .scrollingCapture
        enterClickThroughScrollingChrome(selection: selection)

        let session = ScrollingCaptureSession()
        scrollingSession = session
        Task { @MainActor in
            do {
                try await session.start(
                    selection: selection,
                    screenFrame: self.screenFrame,
                    displayID: displayID,
                    onStrip: { [weak self] count, height, compose in
                        guard let self, self.scrollingSessionID == sessionID else { return }
                        self.scrollStripCount = count
                        self.scrollEstimatedHeight = height
                        if let compose {
                            self.updateScrollComposePreview(from: compose)
                        }
                        // Clear a recovered coverage warning once trusted progress resumes.
                        let hintLower = self.scrollStatusHint?.lowercased() ?? ""
                        if self.scrollStatusHint?.contains("缺口") == true
                            || self.scrollStatusHint?.contains("已恢复") == true
                            || hintLower.contains("gap")
                            || hintLower.contains("restored") {
                            self.scrollStatusHint = L("请均匀向下滚动，保持选区重叠", "Scroll down steadily to keep overlap")
                        }
                        self.refreshScrollingChrome()
                    },
                    onCoverageGapChanged: { [weak self] hasGap in
                        guard let self, self.scrollingSessionID == sessionID else { return }
                        self.scrollStatusHint = hasGap
                            ? L("检测到内容缺口 — 请向上回滚到刚才位置，重合后再慢一些向下", "Content gap detected — scroll back up to overlap, then continue more slowly")
                            : L("重叠已恢复，可以继续向下滚动", "Overlap restored — continue scrolling down")
                        self.refreshScrollingChrome()
                    },
                    onLimit: { [weak self] in
                        guard let self, self.scrollingSessionID == sessionID else { return }
                        self.finishScrollingCapture(triggeredByLimit: true)
                    },
                    onFailure: { [weak self] error in
                        guard let self, self.scrollingSessionID == sessionID else { return }
                        self.failScrollingCapture(message: error.localizedDescription)
                    }
                )
            } catch {
                guard self.scrollingSessionID == sessionID else { return }
                self.failScrollingCapture(message: error.localizedDescription)
            }
        }
    }

    func finishScrollingCapture(triggeredByLimit: Bool = false) {
        guard phase == .scrollingCapture else { return }
        if !triggeredByLimit, scrollStripCount <= 1 {
            scrollStatusHint = L("还没有捕获到新增内容，请先向下滚动", "No new content captured yet — scroll down first")
            refreshScrollingChrome()
            return
        }
        if !triggeredByLimit, scrollingSession?.hasUnresolvedGap == true {
            scrollStatusHint = L("仍有内容缺口 — 请向上回滚到刚才位置，重合后再完成", "Content gap still unresolved — scroll back up to overlap before finishing")
            refreshScrollingChrome()
            return
        }
        let sessionID = scrollingSessionID
        phase = .exporting
        statusMessage = L("正在拼接长图…", "Stitching long screenshot…")
        refreshScrollingChrome()

        Task { @MainActor in
            let stitchResult = await self.scrollingSession?.stop(export: true)
            guard self.scrollingSessionID == sessionID else { return }
            self.scrollingSession = nil

            guard let result = stitchResult else {
                self.failScrollingCapture(message: L("未捕获到可拼接的画面，请滚动后再试", "No stitchable frames captured. Scroll and try again."))
                return
            }

            guard let rawImage = ScrollingCaptureImageBridge.cgImage(from: result.image) else {
                self.failScrollingCapture(message: L("无法生成长图", "Unable to generate long screenshot"))
                return
            }
            // 长截图桥接的 RGBA 缓冲区没有携带屏幕 ICC；绑定原显示器色彩空间，
            // 让取色时仍能从显示器编码精确转换到 sRGB。
            let sourceScreen = self.screen(matchingDisplayUUID: self.currentDisplayUUID)
                ?? NSScreen.screens.first(where: { $0.frame == self.preScrollScreenFrame })
            let cgImage = sourceScreen.map {
                self.imageWithDisplayColorSpace(rawImage, for: $0)
            } ?? rawImage
            let truncated = result.truncated || triggeredByLimit
            self.applyLongImageResult(cgImage, truncated: truncated)
            SoundFeedbackManager.shared.play(.screenshotComplete)
        }
    }

    func cancelScrollingCapture() {
        guard phase == .scrollingCapture || (phase == .exporting && scrollingSession != nil) else {
            return
        }
        scrollingSessionID = UUID()
        scrollingSession?.cancel()
        scrollingSession = nil
        restorePreScrollSession(message: L("已取消长截图", "Scrolling capture canceled"))
    }

    private func failScrollingCapture(message: String) {
        scrollingSessionID = UUID()
        Task { @MainActor in
            _ = await self.scrollingSession?.stop(export: false)
            self.scrollingSession = nil
            self.restorePreScrollSession(message: message)
        }
    }

    private func restorePreScrollSession(message: String?) {
        leaveClickThroughScrollingChrome(restoreAnnotating: true)
        if let image = preScrollScreenImage {
            screenImage = image
            screenFrame = preScrollScreenFrame
            screenPreviewImage = preScrollPreviewImage ?? nsImage(from: image, screenFrame: preScrollScreenFrame)
        }
        selection = preScrollSelection
        annotations = preScrollAnnotations
        isLongImageSession = preScrollIsLongImageSession
        undoStack = []
        redoStack = []
        draftAnnotation = nil
        textDraft = nil
        mosaicPreviewImage = nil
        scrollStripCount = 0
        scrollEstimatedHeight = 0
        scrollStatusHint = nil
        scrollComposePreviewImage = nil
        clearPreScrollSnapshot()
        phase = .annotating
        statusMessage = message
        refreshOverlayContent()
    }

    private func applyLongImageResult(_ image: CGImage, truncated: Bool) {
        leaveClickThroughScrollingChrome(restoreAnnotating: true)

        let realFrame = preScrollScreenFrame.width > 0 ? preScrollScreenFrame : screenFrame
        let imgW = Double(image.width)
        let imgH = Double(image.height)
        let aspect = imgH / max(imgW, 1)
        let maxW = Double(realFrame.width) * 0.88
        let maxH = Double(realFrame.height) * 0.72
        var dispW = maxW
        var dispH = dispW * aspect
        if dispH > maxH {
            dispH = maxH
            dispW = dispH / max(aspect, 0.0001)
        }
        dispW = max(dispW, 80)
        dispH = max(dispH, 80)
        let originX = Double(realFrame.midX) - dispW / 2
        let originY = Double(realFrame.midY) - dispH / 2

        screenFrame = realFrame
        screenImage = image
        selection = ScreenshotRect(x: originX, y: originY, width: dispW, height: dispH)
        screenPreviewImage = nsImage(
            from: image,
            screenFrame: CGRect(x: 0, y: 0, width: dispW, height: dispH)
        )
        isLongImageSession = true
        annotations = []
        undoStack = []
        redoStack = []
        draftAnnotation = nil
        textDraft = nil
        mosaicPreviewImage = nil
        hoverTarget = .none
        isDraggingMove = false
        dragSession = nil
        scrollStripCount = 0
        scrollEstimatedHeight = 0
        scrollStatusHint = nil
        scrollComposePreviewImage = nil
        clearPreScrollSnapshot()
        phase = .annotating
        statusMessage = truncated ? L("已达最大高度，已截取当前内容", "Maximum height reached; captured content up to this point") : nil
        restoreAnnotationTool()
        refreshOverlayContent()
        // Rebuild mosaic cache lazily when user picks mosaic tool.
    }

    private func clearPreScrollSnapshot() {
        preScrollScreenImage = nil
        preScrollScreenFrame = .zero
        preScrollSelection = nil
        preScrollAnnotations = []
        preScrollPreviewImage = nil
        preScrollIsLongImageSession = false
    }

    private func updateScrollComposePreview(from buffer: ScrollingCapturePixelBuffer) {
        // The session already provides a narrow, complete thumbnail. Preserve its full height so
        // the image itself grows with every accepted strip; the panel viewport follows the bottom.
        if let cg = ScrollingCaptureImageBridge.cgImage(from: buffer) {
            scrollComposePreviewImage = NSImage(
                cgImage: cg,
                size: NSSize(width: buffer.width, height: buffer.height)
            )
        }
    }

    private func enterClickThroughScrollingChrome(selection: ScreenshotRect) {
        panel?.ignoresMouseEvents = true
        panel?.alphaValue = 0
        panel?.orderOut(nil)

        showRecordRegionFrame(selection: selection)
        showScrollingHUDPanel()
        showScrollPreviewPanel(selection: selection)
        refreshScrollingChrome()
    }

    private func leaveClickThroughScrollingChrome(restoreAnnotating: Bool) {
        recordFramePanel?.orderOut(nil)
        recordFramePanel?.close()
        recordFramePanel = nil
        recordHUDPanel?.orderOut(nil)
        recordHUDPanel?.close()
        recordHUDPanel = nil
        recordHUDHostingView = nil
        hideScrollPreviewPanel()

        if restoreAnnotating, let panel {
            panel.alphaValue = 1
            panel.ignoresMouseEvents = false
            panel.orderFrontRegardless()
            if NSApp.isActive {
                panel.makeKey()
            } else {
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func showScrollingHUDPanel() {
        recordHUDPanel?.orderOut(nil)
        recordHUDPanel?.close()

        let hudSize = NSSize(width: 360, height: 84)
        let screen = NSScreen.screens.first(where: { $0.frame == screenFrame })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(screenFrame) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let origin = NSPoint(
            x: visible.midX - hudSize.width / 2,
            y: visible.maxY - hudSize.height - 24
        )
        let panel = RecordHUDPanel(
            contentRect: NSRect(origin: origin, size: hudSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.ignoresMouseEvents = false
        panel.appearance = PanelTheme.nsAppearance

        let root = ScrollingCaptureHUDView(controller: self)
        let hosting = NSHostingView(rootView: root)
        hosting.appearance = PanelTheme.nsAppearance
        hosting.frame = NSRect(origin: .zero, size: hudSize)
        panel.contentView = hosting
        recordHUDHostingView = hosting
        recordHUDPanel = panel
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    private func refreshScrollingChrome() {
        refreshScrollPreviewPanel()
    }

    private func showScrollPreviewPanel(selection: ScreenshotRect) {
        hideScrollPreviewPanel()
        let sel = selection.standardized
        let previewW: CGFloat = 148
        let previewH: CGFloat = 280
        let gap: CGFloat = 12
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: sel.midX, y: sel.midY)) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)

        // Prefer right of selection; fall back to left.
        var originX = CGFloat(sel.maxX) + gap
        if originX + previewW > visible.maxX - 8 {
            originX = CGFloat(sel.minX) - gap - previewW
        }
        originX = min(max(originX, visible.minX + 8), visible.maxX - previewW - 8)
        var originY = CGFloat(sel.midY) - previewH / 2
        originY = min(max(originY, visible.minY + 8), visible.maxY - previewH - 8)

        let panel = NSPanel(
            contentRect: NSRect(x: originX, y: originY, width: previewW, height: previewH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.appearance = PanelTheme.nsAppearance

        let hosting = NSHostingView(rootView: ScrollingCapturePreviewView(controller: self))
        hosting.appearance = PanelTheme.nsAppearance
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: previewW, height: previewH))
        panel.contentView = hosting
        scrollPreviewHostingView = hosting
        scrollPreviewPanel = panel
        panel.orderFrontRegardless()
    }

    private func refreshScrollPreviewPanel() {
        guard let panel = scrollPreviewPanel else { return }
        // Keep the existing SwiftUI tree so ScrollViewReader retains its current position.
        // `@ObservedObject` refreshes the preview when the published stitched image changes.
        guard scrollPreviewHostingView == nil else { return }
        let hosting = NSHostingView(rootView: ScrollingCapturePreviewView(controller: self))
        hosting.frame = panel.contentView?.bounds ?? .zero
        panel.contentView = hosting
        scrollPreviewHostingView = hosting
    }

    private func hideScrollPreviewPanel() {
        scrollPreviewPanel?.orderOut(nil)
        scrollPreviewPanel?.close()
        scrollPreviewPanel = nil
        scrollPreviewHostingView = nil
    }

    private func refreshOverlayContent() {
        guard let panel,
              let preview = screenPreviewImage ?? screenImage.map({ nsImage(from: $0, screenFrame: screenFrame) })
        else { return }
        panel.setContent(
            ScreenshotOverlayView(
                controller: self,
                previewImage: preview
            )
        )
    }

    func beginRecordingFromPopover() {
        guard phase == .annotating, let selection else { return }
        dismissRecordPopover()
        recordDraft.durationSeconds = ScreenRecordSettings.clampDuration(recordDraft.durationSeconds)
        // Persist full draft (including format) as the new defaults.
        let settings = recordDraft
        appState?.updateSettings { $0.screenRecordSettings = settings }

        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let displayID = (NSScreen.screens.first(where: { $0.frame == screenFrame })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(screenFrame) })
            ?? NSScreen.main)?
            .deviceDescription[key] as? CGDirectDisplayID
            ?? CGMainDisplayID()

        recordElapsed = 0
        recordTotalDuration = settings.durationSeconds
        recordRemaining = settings.durationSeconds
        recordCountdownValue = nil
        keyHUDUnavailableHint = false
        statusMessage = nil
        let sessionID = UUID()
        recordingSessionID = sessionID
        dragSession = nil
        draftAnnotation = nil
        textDraft = nil

        // Critical: hide the full-screen freeze/dim overlay so the user can interact
        // with the real desktop. Capture continues via SCStream (excludes PastePlus).
        enterClickThroughRecordingChrome(selection: selection)

        recordPrepareTask?.cancel()
        recordPrepareTask = Task { @MainActor in
            do {
                if settings.countdownEnabled {
                    self.phase = .countdown
                    self.refreshRecordChrome()
                    for n in stride(from: ScreenRecordSettings.countdownSeconds, through: 1, by: -1) {
                        try Task.checkCancellation()
                        self.recordCountdownValue = n
                        self.refreshRecordChrome()
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                        guard self.recordingSessionID == sessionID else {
                            throw CancellationError()
                        }
                    }
                    self.recordCountdownValue = nil
                    self.hideRecordCountdownPanel()
                    self.refreshRecordChrome()
                }

                try Task.checkCancellation()
                guard self.recordingSessionID == sessionID else {
                    throw CancellationError()
                }
                let playedStart = SoundFeedbackManager.shared.play(.recordingStart)
                if playedStart {
                    try await Task.sleep(nanoseconds: 120_000_000)
                    try Task.checkCancellation()
                    guard self.recordingSessionID == sessionID else {
                        throw CancellationError()
                    }
                }
                SoundFeedbackManager.shared.setRecordingSuppressed(true)
                defer { SoundFeedbackManager.shared.setRecordingSuppressed(false) }

                self.phase = .recording
                self.recordElapsed = 0
                self.recordRemaining = settings.durationSeconds
                self.refreshRecordChrome()

                let session = ScreenRecordSession()
                self.recordSession = session
                let result = try await session.start(
                    selection: selection,
                    screenFrame: self.screenFrame,
                    displayID: displayID,
                    excludedWindowIDs: self.recordChromeWindowIDs,
                    settings: settings,
                    overlay: self.recordOverlay,
                    accent: ScreenRecordAccent(PanelDesign.nsAccent),
                    onProgress: { [weak self] elapsed, remaining in
                        guard let self, self.recordingSessionID == sessionID else { return }
                        self.recordElapsed = elapsed
                        self.recordRemaining = remaining
                    }
                )
                guard self.recordingSessionID == sessionID else {
                    self.discardRecordingResult(result)
                    return
                }
                SoundFeedbackManager.shared.setRecordingSuppressed(false)
                SoundFeedbackManager.shared.play(.recordingStop)
                if settings.showKeyHUD, !self.recordOverlay.keyCaptureAvailable {
                    self.keyHUDUnavailableHint = true
                }
                self.pendingRecordingResult = result
                if result.autoZoom == nil {
                    Self.logAutoZoomPlan(result.telemetry, settings: settings)
                } else if let mp4Temp = result.mp4TempURL {
                    self.autoZoomPrerender = Task { @MainActor [weak self] in
                        guard let self else { throw CancellationError() }
                        return try await self.applyAutoZoomIfNeeded(
                            result.autoZoom,
                            to: mp4Temp,
                            sessionID: sessionID
                        )
                    }
                }
                self.recordElapsed = self.recordTotalDuration
                self.recordRemaining = 0
                self.phase = .exporting
                self.refreshRecordChrome()
                self.finishRecordingExport(settings: settings, sessionID: sessionID)
            } catch is CancellationError {
                guard self.recordingSessionID == sessionID else { return }
                self.leaveClickThroughRecordingChrome(restoreAnnotating: true)
                if self.phase == .countdown || self.phase == .recording || self.phase == .exporting {
                    self.phase = .annotating
                    self.statusMessage = L("已取消录屏", "Recording canceled")
                }
            } catch {
                guard self.recordingSessionID == sessionID else { return }
                self.leaveClickThroughRecordingChrome(restoreAnnotating: true)
                self.phase = .annotating
                self.statusMessage = L("录屏失败：\(error.localizedDescription)", "Recording failed: \(error.localizedDescription)")
                self.recordSession = nil
            }
        }
    }

    func stopRecordingEarly() {
        guard phase == .recording else { return }
        recordSession?.stopAndExport()
    }

    func cancelRecording(discard: Bool) {
        SoundFeedbackManager.shared.setRecordingSuppressed(false)
        recordingSessionID = UUID()
        recordExportTask?.cancel()
        recordExportTask = nil
        recordPrepareTask?.cancel()
        recordPrepareTask = nil
        recordCountdownValue = nil
        if discard {
            recordSession?.cancel()
            recordSession = nil
            discardRecordingResult(pendingRecordingResult)
            pendingRecordingResult = nil
            leaveClickThroughRecordingChrome(restoreAnnotating: false)
            phase = .idle
            tearDownSession()
        } else {
            recordSession?.cancel()
            recordSession = nil
            leaveClickThroughRecordingChrome(restoreAnnotating: true)
            phase = .annotating
        }
    }

    /// Hide full-screen overlay; show region frame + HUD (+ countdown digit).
    private func enterClickThroughRecordingChrome(selection: ScreenshotRect) {
        panel?.ignoresMouseEvents = true
        panel?.alphaValue = 0
        panel?.orderOut(nil)

        showRecordRegionFrame(selection: selection)
        showRecordHUDPanel()
        refreshRecordChrome()
    }

    private func showRecordRegionFrame(selection: ScreenshotRect) {
        recordFramePanel?.orderOut(nil)
        recordFramePanel?.close()

        let pad: CGFloat = 3
        let sel = selection.standardized
        let frame = NSRect(
            x: sel.minX - pad,
            y: sel.minY - pad,
            width: max(4, sel.width + pad * 2),
            height: max(4, sel.height + pad * 2)
        )
        let border = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        border.isOpaque = false
        border.backgroundColor = .clear
        border.hasShadow = false
        border.level = .statusBar
        border.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        border.hidesOnDeactivate = false
        border.ignoresMouseEvents = true
        border.becomesKeyOnlyIfNeeded = true

        let hosting = NSHostingView(rootView: RecordRegionFrameView())
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        border.contentView = hosting
        recordFramePanel = border
        border.orderFrontRegardless()
    }

    private func showRecordHUDPanel() {
        recordHUDPanel?.orderOut(nil)
        recordHUDPanel?.close()

        let hudSize = NSSize(width: 400, height: 76)
        let screen = NSScreen.screens.first(where: { $0.frame == screenFrame })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(screenFrame) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let origin = NSPoint(
            x: visible.midX - hudSize.width / 2,
            y: visible.maxY - hudSize.height - 24
        )
        let panel = RecordHUDPanel(
            contentRect: NSRect(origin: origin, size: hudSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.ignoresMouseEvents = false
        panel.appearance = PanelTheme.nsAppearance

        let root = RecordSessionHUDView(controller: self)
        let hosting = NSHostingView(rootView: root)
        hosting.appearance = PanelTheme.nsAppearance
        hosting.frame = NSRect(origin: .zero, size: hudSize)
        panel.contentView = hosting
        recordHUDHostingView = hosting
        recordHUDPanel = panel
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    private func refreshRecordChrome() {
        updateRecordCountdownPanel()
    }

    private func updateRecordCountdownPanel() {
        guard let value = recordCountdownValue, let selection else {
            hideRecordCountdownPanel()
            return
        }
        let sel = selection.standardized
        let size = NSSize(width: 120, height: 120)
        let origin = NSPoint(
            x: sel.midX - size.width / 2,
            y: sel.midY - size.height / 2
        )
        if recordCountdownPanel == nil {
            let panel = NSPanel(
                contentRect: NSRect(origin: origin, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            let hosting = NSHostingView(rootView: RecordCountdownView(value: value))
            hosting.frame = NSRect(origin: .zero, size: size)
            panel.contentView = hosting
            recordCountdownHosting = hosting
            recordCountdownPanel = panel
            panel.orderFrontRegardless()
        } else {
            recordCountdownPanel?.setFrame(NSRect(origin: origin, size: size), display: true)
            recordCountdownHosting?.rootView = RecordCountdownView(value: value)
            recordCountdownPanel?.orderFrontRegardless()
        }
    }

    private func hideRecordCountdownPanel() {
        recordCountdownPanel?.orderOut(nil)
        recordCountdownPanel?.close()
        recordCountdownPanel = nil
        recordCountdownHosting = nil
    }

    private func leaveClickThroughRecordingChrome(restoreAnnotating: Bool) {
        recordCountdownValue = nil
        hideRecordCountdownPanel()
        recordFramePanel?.orderOut(nil)
        recordFramePanel?.close()
        recordFramePanel = nil
        recordHUDPanel?.orderOut(nil)
        recordHUDPanel?.close()
        recordHUDPanel = nil
        recordHUDHostingView = nil

        if restoreAnnotating, let panel {
            panel.alphaValue = 1
            panel.ignoresMouseEvents = false
            panel.orderFrontRegardless()
            if NSApp.isActive {
                panel.makeKey()
            } else {
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// Plans auto zoom off the main thread and logs the shots so the heuristics can be tuned
    /// against real recordings. Does not change the exported file.
    private static func logAutoZoomPlan(_ telemetry: ScreenRecordTelemetry?, settings: ScreenRecordSettings) {
        guard let telemetry else { return }
        let intensity = settings.autoZoomIntensity
        let sensitivity = settings.autoZoomSensitivity
        let fps = settings.framesPerSecond
        Task.detached(priority: .utility) {
            let plan = ScreenRecordAutoZoom.plan(
                telemetry: telemetry,
                intensity: intensity,
                framesPerSecond: fps,
                tuning: sensitivity.tuning
            )
            let clicks = telemetry.events.filter { $0.kind == .mouseDown }.count
            DiagnosticLogger.info(
                .screenshot,
                "record autoZoom duration=\(String(format: "%.1f", telemetry.duration))"
                    + " size=\(Int(telemetry.selectionWidth))x\(Int(telemetry.selectionHeight))"
                    + " cursor=\(telemetry.cursor.count) clicks=\(clicks)"
                    + " intensity=\(intensity.rawValue) sensitivity=\(sensitivity.rawValue)"
                    + " \(plan.summary)"
            )
        }
    }

    /// Shown while the auto-zoom cut renders; one is picked per export to make the wait friendlier.
    private static var autoZoomWaitingLines: [String] {
        [
            L("正在打磨你的大师运镜", "Polishing your camera moves"),
            L("镜头师傅正在赶来，请稍等", "Framing the shot, hang tight"),
            L("正在给每次点击安排特写", "Adding close-ups for every click"),
            L("摄影指导已就位，马上开拍", "Setting up the director's cut"),
            L("运镜正在排练推拉摇移", "Rehearsing pans and zooms"),
            L("正在把重点拍出电影感", "Giving the highlights a cinematic touch"),
            L("导演喊了声“再来一条”，快好了", "One last take — almost ready")
        ]
    }

    /// Renders the auto-zoom cut of `video` and returns its temp URL, or `video` itself when
    /// auto zoom is off, has nothing to do, or fails (the original is exported instead).
    private func applyAutoZoomIfNeeded(
        _ source: ScreenRecordAutoZoomSource?,
        to video: URL,
        sessionID: UUID
    ) async throws -> URL {
        guard let source else { return video }
        let plan = await Task.detached(priority: .userInitiated) {
            ScreenRecordAutoZoom.plan(
                telemetry: source.telemetry,
                intensity: source.intensity,
                framesPerSecond: source.framesPerSecond,
                tuning: source.sensitivity.tuning
            )
        }.value
        let telemetry = source.telemetry
        let clicks = telemetry.events.filter { $0.kind == .mouseDown }.count
        DiagnosticLogger.info(
            .screenshot,
            "record autoZoom duration=\(String(format: "%.1f", telemetry.duration))"
                + " size=\(Int(telemetry.selectionWidth))x\(Int(telemetry.selectionHeight))"
                + " output=\(source.outputWidth)x\(source.outputHeight)"
                + " cursor=\(telemetry.cursor.count) clicks=\(clicks)"
                + " intensity=\(source.intensity.rawValue) sensitivity=\(source.sensitivity.rawValue)"
                + " \(plan.summary)"
        )
        // Without shots or overlays to draw, the capture is already the final video.
        guard !plan.isIdentity || source.hasOverlays else { return video }
        try Task.checkCancellation()

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("PastePlus-AutoZoom-\(UUID().uuidString).mp4")
        let label = plan.isIdentity
            ? L("正在合成画面", "Compositing frames")
            : Self.autoZoomWaitingLines.randomElement() ?? L("正在生成运镜", "Rendering auto-zoom")
        statusMessage = "\(label)…"
        let started = ProcessInfo.processInfo.systemUptime
        do {
            try await ScreenRecordAutoZoomRenderer.render(
                input: video,
                output: output,
                track: plan.track,
                source: source,
                onProgress: { [weak self] progress in
                    Task { @MainActor in
                        guard let self, self.recordingSessionID == sessionID else { return }
                        self.statusMessage = "\(label)… \(Int(progress * 100))%"
                    }
                }
            )
            DiagnosticLogger.info(
                .screenshot,
                "record autoZoom rendered seconds=\(String(format: "%.1f", ProcessInfo.processInfo.systemUptime - started))"
            )
            return output
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            DiagnosticLogger.error(.screenshot, "record autoZoom failed=\(error.localizedDescription)")
            appState?.permissionMessage = L("自动运镜失败，已导出原始录屏。", "Auto-zoom failed; exported the original recording instead.")
            return video
        }
    }

    private func finishRecordingExport(settings: ScreenRecordSettings, sessionID: UUID) {
        let format = settings.exportFormat
        if settings.canAutoSaveWithoutPrompt {
            let directory = ScreenRecordExporter.resolvedOutputDirectory(settings: settings)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                // Fall through to save panel.
                exportRecordedFrames(format: format, preferredURL: nil, sessionID: sessionID)
                return
            }
            let url = ScreenRecordExporter.makeOutputURL(
                directory: directory,
                format: format,
                timestamp: formattedTimestamp()
            )
            exportRecordedFrames(format: format, preferredURL: url, sessionID: sessionID)
        } else {
            exportRecordedFrames(format: format, preferredURL: nil, sessionID: sessionID)
        }
    }

    private func exportRecordedFrames(
        format: ScreenRecordFileFormat,
        preferredURL: URL?,
        sessionID: UUID
    ) {
        guard recordingSessionID == sessionID, let result = pendingRecordingResult else {
            leaveClickThroughRecordingChrome(restoreAnnotating: true)
            phase = .annotating
            statusMessage = L("没有可导出的内容。", "Nothing to export.")
            return
        }
        let fps = recordDraft.framesPerSecond
        let mp4Temp = result.mp4TempURL
        let gifSpool = result.gifSpool

        if format == .mp4, mp4Temp == nil {
            leaveClickThroughRecordingChrome(restoreAnnotating: true)
            phase = .annotating
            statusMessage = L("没有可导出的视频。", "No video to export.")
            return
        }
        if format == .gif, gifSpool == nil {
            leaveClickThroughRecordingChrome(restoreAnnotating: true)
            phase = .annotating
            statusMessage = L("没有可导出的帧。", "No frames to export.")
            discardRecordingResult(result)
            pendingRecordingResult = nil
            return
        }

        let write: (URL) -> Void = { [weak self] url in
            guard let self else { return }
            guard self.recordingSessionID == sessionID else {
                self.discardRecordingResult(result)
                return
            }
            self.statusMessage = L("正在保存…", "Saving…")
            self.recordExportTask = Task { @MainActor in
                // Auto-zoomed temp file, removed if anything after rendering fails.
                var renderedTemp: URL?
                do {
                    switch format {
                    case .mp4:
                        guard let mp4Temp else {
                            throw ScreenRecordSession.SessionError.noFrames
                        }
                        let finishedTemp = try await self.finishAutoZoom(
                            result.autoZoom,
                            to: mp4Temp,
                            sessionID: sessionID
                        )
                        if finishedTemp != mp4Temp {
                            renderedTemp = finishedTemp
                        }
                        try await ScreenRecordExporter.installFinishedFileOffMain(
                            from: finishedTemp,
                            to: url,
                            onProgress: { [weak self] progress in
                                Task { @MainActor in
                                    guard let self, self.recordingSessionID == sessionID else { return }
                                    self.statusMessage = L("正在保存视频… \(Int(progress * 100))%", "Saving video… \(Int(progress * 100))%")
                                }
                            }
                        )
                        if renderedTemp != nil {
                            renderedTemp = nil
                            try? FileManager.default.removeItem(at: mp4Temp)
                        }
                    case .gif:
                        guard let gifSpool else {
                            throw ScreenRecordSession.SessionError.noFrames
                        }
                        try await ScreenRecordExporter.exportGIF(
                            spool: gifSpool,
                            fps: min(fps, ScreenRecordSettings.gifMaxFPS),
                            to: url,
                            onProgress: { [weak self] progress in
                                Task { @MainActor in
                                    guard let self, self.recordingSessionID == sessionID else { return }
                                    self.statusMessage = L("正在保存 GIF… \(Int(progress * 100))%", "Saving GIF… \(Int(progress * 100))%")
                                }
                            }
                        )
                        await ScreenRecordExporter.discardSpool(gifSpool)
                    }
                    guard self.recordingSessionID == sessionID else {
                        try? FileManager.default.removeItem(at: url)
                        self.discardRecordingResult(result)
                        return
                    }
                    self.pendingRecordingResult = nil
                    self.recordExportTask = nil
                    self.recordSession = nil
                    self.leaveClickThroughRecordingChrome(restoreAnnotating: false)
                    self.tearDownSession()
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } catch is CancellationError {
                    self.recordExportTask = nil
                    if let renderedTemp {
                        try? FileManager.default.removeItem(at: renderedTemp)
                    }
                    self.discardRecordingResult(result)
                    guard self.recordingSessionID == sessionID else { return }
                    self.pendingRecordingResult = nil
                    self.leaveClickThroughRecordingChrome(restoreAnnotating: true)
                    self.phase = .annotating
                    self.statusMessage = L("已取消导出", "Export canceled")
                    self.recordSession = nil
                } catch {
                    self.recordExportTask = nil
                    if let renderedTemp {
                        try? FileManager.default.removeItem(at: renderedTemp)
                    }
                    guard self.recordingSessionID == sessionID else { return }
                    self.pendingRecordingResult = nil
                    self.leaveClickThroughRecordingChrome(restoreAnnotating: true)
                    self.phase = .annotating
                    let recoveryPath = result.mp4TempURL?.path ?? result.gifSpool?.directory.path
                    self.statusMessage = recoveryPath.map {
                        L("导出失败：\(error.localizedDescription)。临时文件保留在 \($0)", "Export failed: \(error.localizedDescription). Temporary file kept at \($0)")
                    } ?? L("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)")
                    self.recordSession = nil
                }
            }
        }

        if let preferredURL {
            write(preferredURL)
            return
        }

        // 保存面板出现前保持高层截图面板隐藏，避免应用激活时重新盖住异步展示的保存面板。
        leaveClickThroughRecordingChrome(restoreAnnotating: false)
        phase = .exporting

        let savePanel = NSSavePanel()
        activeSavePanel = savePanel
        savePanel.allowedContentTypes = [ScreenRecordExporter.contentType(for: format)]
        savePanel.canCreateDirectories = true
        savePanel.isExtensionHidden = false
        savePanel.nameFieldStringValue = ScreenRecordExporter.exportFileName(
            timestamp: formattedTimestamp(),
            pathExtension: format.pathExtension
        )
        savePanel.message = L("将录屏保存为 \(format.displayName)", "Save recording as \(format.displayName)")
        if let dir = appState?.settings.screenRecordSettings.outputDirectoryPath,
           !dir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            savePanel.directoryURL = URL(fileURLWithPath: dir, isDirectory: true)
        }

        NSApp.activate(ignoringOtherApps: true)
        savePanel.begin { [weak self] response in
            guard let self, self.activeSavePanel === savePanel else { return }
            self.activeSavePanel = nil
            guard self.recordingSessionID == sessionID else {
                self.discardRecordingResult(result)
                return
            }
            guard response == .OK, let url = savePanel.url else {
                self.discardRecordingResult(result)
                self.pendingRecordingResult = nil
                self.recordSession = nil
                self.tearDownSession()
                return
            }
            write(url)
        }
    }

    /// Awaits the render started when recording stopped, or renders now if there is none.
    private func finishAutoZoom(
        _ source: ScreenRecordAutoZoomSource?,
        to video: URL,
        sessionID: UUID
    ) async throws -> URL {
        guard let task = autoZoomPrerender else {
            return try await applyAutoZoomIfNeeded(source, to: video, sessionID: sessionID)
        }
        autoZoomPrerender = nil
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Stops a pending auto-zoom render and deletes its output if it already finished.
    private func cancelAutoZoomPrerender() {
        guard let task = autoZoomPrerender else { return }
        autoZoomPrerender = nil
        task.cancel()
        let original = pendingRecordingResult?.mp4TempURL
        Task.detached(priority: .utility) {
            if let rendered = try? await task.value, rendered != original {
                try? FileManager.default.removeItem(at: rendered)
            }
        }
    }

    private func discardRecordingResult(_ result: ScreenRecordSession.Result?) {
        cancelAutoZoomPrerender()
        guard let result else { return }
        let mp4URL = result.mp4TempURL
        let spoolDirectory = result.gifSpool?.directory
        Task.detached(priority: .utility) {
            if let mp4URL {
                try? FileManager.default.removeItem(at: mp4URL)
            }
            if let spoolDirectory {
                try? FileManager.default.removeItem(at: spoolDirectory)
            }
        }
    }

    // MARK: - Private

    private func clearScrollSnapState() {
        isScrollLevelLocked = false
        scrollAccumulator.reset()
        scrollHintHideTask?.cancel()
        scrollHintHideTask = nil
        hoverSnapLevelHint = nil
    }

    private func cancelInFlightElementDetection(clearWakeRetry: Bool = false) {
        uiElementCancellation?.cancel()
        uiElementCancellation = nil
        uiElementDetectionTask?.cancel()
        uiElementDetectionTask = nil
        inFlightProbeWindowID = nil
        pendingCoalescedLocation = nil
        coalescedFlushTask?.cancel()
        coalescedFlushTask = nil
        uiElementDetectionRequestID = UUID()
        if clearWakeRetry {
            uiElementWakeRetryTask?.cancel()
            uiElementWakeRetryTask = nil
        }
    }

    private func handleSelectingPointerMove(to location: NSPoint) {
        let x = Double(location.x)
        let y = Double(location.y)

        guard let query = spatialIndex.query(atX: x, y: y) else {
            // Empty desktop: update synchronously to fullScreen with zero AX IPC.
            cancelInFlightElementDetection(clearWakeRetry: true)
            currentHoverWindowID = nil
            hoverWindow = nil
            hoverUIElement = nil
            hoverSnapHierarchy = ScreenshotSnapHierarchy.build(
                candidates: [],
                preferredRect: nil,
                windowRect: nil,
                screenBounds: screenBoundsRect
            )
            hasDetectedElementsForCurrentPoint = true
            uiElementCandidatePoint = location
            hoverSnapTarget = hoverSnapHierarchy.current ?? ScreenshotHoverPolicy.resolve(
                element: nil,
                window: nil,
                screenBounds: screenBoundsRect
            )
            return
        }

        let window = query.window
        let windowChanged = currentHoverWindowID != window.windowID
        let delayMs = configuredElementSnapDelayMilliseconds

        if delayMs == 0 {
            if query.hitExploredLeaf {
                cancelInFlightElementDetection(clearWakeRetry: true)
                commitSpatialQuery(query, at: location)
                return
            }

            if windowChanged {
                // Window boundary transitions always update synchronously (<1 ms).
                uiElementWakeRetryTask?.cancel()
                uiElementWakeRetryTask = nil
                if inFlightProbeWindowID != window.windowID {
                    cancelInFlightElementDetection(clearWakeRetry: false)
                }
                currentHoverWindowID = window.windowID
                hoverWindow = window.rect
                hoverUIElement = query.preferred
                hoverSnapHierarchy = ScreenshotSnapHierarchy.build(
                    candidates: query.candidates,
                    preferredRect: query.preferred,
                    windowRect: window.rect,
                    screenBounds: screenBoundsRect
                )
                hoverSnapTarget = hoverSnapHierarchy.current ?? ScreenshotHoverPolicy.resolve(
                    element: query.preferred,
                    window: window.rect,
                    screenBounds: screenBoundsRect
                )
            }

            hasDetectedElementsForCurrentPoint = false
            uiElementCandidatePoint = nil
            scheduleCoalescedElementDetection(at: location, window: window)
            return
        }

        // Configured dwell delay > 0 ms:
        // Window boundary transitions still update immediately so the highlight
        // is never stuck on an old window, while fine-element switching honors
        // the trailing-edge delay (hitting spatial cache in <0.1 ms when firing).
        if windowChanged {
            cancelInFlightElementDetection(clearWakeRetry: true)
            currentHoverWindowID = window.windowID
            hoverWindow = window.rect
            hoverUIElement = nil
            hoverSnapHierarchy = ScreenshotSnapHierarchy.build(
                candidates: [],
                preferredRect: nil,
                windowRect: window.rect,
                screenBounds: screenBoundsRect
            )
            hoverSnapTarget = hoverSnapHierarchy.current ?? ScreenshotHoverPolicy.resolve(
                element: nil,
                window: window.rect,
                screenBounds: screenBoundsRect
            )
        } else if query.hitExploredLeaf,
                  hoverSnapTarget?.rect.contains(x: x, y: y) == true,
                  query.preferred == hoverUIElement {
            // Staying inside the exact same explored element — zero churn.
            uiElementCandidatePoint = location
            return
        }

        hasDetectedElementsForCurrentPoint = false
        hoverSnapHierarchy = .empty
        invalidateUIElementCandidate(suppress: false, preserveSuggestion: true)
        scheduleUIElementDetection(
            at: location,
            movementGeneration: pointerMovementGeneration,
            delayNanoseconds: UInt64(delayMs) * 1_000_000
        )
    }

    private func commitSpatialQuery(
        _ query: ScreenshotSpatialIndex.QueryResult,
        at location: NSPoint
    ) {
        currentHoverWindowID = query.window.windowID
        hoverWindow = query.window.rect
        hoverUIElement = query.preferred
        hoverSnapHierarchy = ScreenshotSnapHierarchy.build(
            candidates: query.candidates,
            preferredRect: query.preferred,
            windowRect: query.window.rect,
            screenBounds: screenBoundsRect
        )
        hasDetectedElementsForCurrentPoint = true
        uiElementCandidatePoint = location
        hoverSnapTarget = hoverSnapHierarchy.current ?? ScreenshotHoverPolicy.resolve(
            element: query.preferred,
            window: query.window.rect,
            screenBounds: screenBoundsRect
        )
    }

    private func scheduleCoalescedElementDetection(
        at location: NSPoint,
        window: ScreenshotSpatialIndex.WindowEntry
    ) {
        guard phase == .selecting,
              dragSession == nil,
              !uiElementAutoSelectionSuppressed else {
            return
        }

        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = now &- lastProbeDispatchUptime
        if uiElementDetectionTask == nil && elapsed >= Self.uiElementCoalesceIntervalNanoseconds {
            pendingCoalescedLocation = nil
            coalescedFlushTask?.cancel()
            coalescedFlushTask = nil
            lastProbeDispatchUptime = now
            launchElementProbe(
                at: location,
                window: window,
                movementGeneration: pointerMovementGeneration,
                pendingScrollStep: 0,
                coalescingMode: true
            )
            return
        }

        // Latest-wins: keep only the newest pointer location.
        pendingCoalescedLocation = location
        guard uiElementDetectionTask == nil, coalescedFlushTask == nil else {
            return
        }
        let remaining = Self.uiElementCoalesceIntervalNanoseconds > elapsed
            ? (Self.uiElementCoalesceIntervalNanoseconds &- elapsed)
            : 0
        let sessionID = captureSessionID
        coalescedFlushTask = Task { @MainActor [weak self] in
            if remaining > 0 {
                do {
                    try await Task.sleep(nanoseconds: remaining)
                } catch {
                    return
                }
            }
            guard let self,
                  !Task.isCancelled,
                  self.phase == .selecting,
                  self.dragSession == nil,
                  self.captureSessionID == sessionID,
                  !self.isScrollLevelLocked,
                  !self.uiElementAutoSelectionSuppressed else {
                return
            }
            self.coalescedFlushTask = nil
            self.flushPendingCoalescedLocation()
        }
    }

    private func flushPendingCoalescedLocation() {
        guard uiElementDetectionTask == nil,
              let location = pendingCoalescedLocation else {
            return
        }
        pendingCoalescedLocation = nil
        let x = Double(location.x)
        let y = Double(location.y)
        guard let query = spatialIndex.query(atX: x, y: y) else {
            currentHoverWindowID = nil
            hoverWindow = nil
            hoverUIElement = nil
            hoverSnapHierarchy = ScreenshotSnapHierarchy.build(
                candidates: [],
                preferredRect: nil,
                windowRect: nil,
                screenBounds: screenBoundsRect
            )
            hasDetectedElementsForCurrentPoint = true
            uiElementCandidatePoint = location
            hoverSnapTarget = hoverSnapHierarchy.current ?? ScreenshotHoverPolicy.resolve(
                element: nil,
                window: nil,
                screenBounds: screenBoundsRect
            )
            return
        }
        if query.hitExploredLeaf {
            commitSpatialQuery(query, at: location)
            return
        }
        lastProbeDispatchUptime = DispatchTime.now().uptimeNanoseconds
        launchElementProbe(
            at: location,
            window: query.window,
            movementGeneration: pointerMovementGeneration,
            pendingScrollStep: 0,
            coalescingMode: true
        )
    }

    private func resolveCommitTarget(
        at location: NSPoint,
        fallbackPoint: NSPoint? = nil
    ) -> ScreenshotHoverTarget? {
        let point = fallbackPoint ?? location
        if let target = hoverSnapTarget {
            if isScrollLevelLocked {
                return target
            }
            if isStableUIElementCandidate(target.rect, at: location) {
                return target
            }
            if target.kind == .fullScreen,
               spatialIndex.window(atX: Double(point.x), y: Double(point.y)) == nil {
                return target
            }
        }
        if let query = spatialIndex.query(atX: Double(point.x), y: Double(point.y)) {
            return ScreenshotHoverPolicy.resolve(
                element: query.hitExploredLeaf ? query.preferred : nil,
                window: query.window.rect,
                screenBounds: screenBoundsRect
            )
        }
        return ScreenshotHoverPolicy.resolve(
            element: nil,
            window: ScreenshotWindowHitTest.windowUnderPoint(
                x: Double(point.x),
                y: Double(point.y),
                windows: windows
            ),
            screenBounds: screenBoundsRect
        )
    }

    private func commitCurrentHierarchyTarget(showHint: Bool) {
        guard let target = hoverSnapHierarchy.current else { return }
        hoverSnapTarget = target
        switch target.kind {
        case .element:
            hoverUIElement = target.rect
        case .window:
            hoverUIElement = nil
            hoverWindow = target.rect
        case .fullScreen:
            hoverUIElement = nil
            hoverWindow = nil
        }
        guard showHint, hoverSnapHierarchy.count > 0 else { return }
        let width = Int(target.rect.width.rounded())
        let height = Int(target.rect.height.rounded())
        hoverSnapLevelHint = "\(width) × \(height) · \(target.kind.displayName) \(hoverSnapHierarchy.selectedIndex + 1)/\(hoverSnapHierarchy.count)"
        scrollHintHideTask?.cancel()
        let sessionID = captureSessionID
        scrollHintHideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.scrollHintHideDelayNanoseconds)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.captureSessionID == sessionID else { return }
            self.scrollHintHideTask = nil
            self.hoverSnapLevelHint = nil
        }
    }

    private func handleSelectingScrollWheel(_ event: NSEvent, at location: NSPoint) {
        if event.phase == .began || event.phase == .ended || event.phase == .cancelled {
            scrollAccumulator.reset()
        }
        let steps = scrollAccumulator.consume(
            deltaY: Double(event.scrollingDeltaY),
            isDirectionInverted: event.isDirectionInvertedFromDevice,
            isPrecise: event.hasPreciseScrollingDeltas,
            isMomentum: event.momentumPhase != [],
            now: ProcessInfo.processInfo.systemUptime
        )
        guard steps != 0 else { return }

        // Cancel pending dwell, coalesced flush & wake-retry so auto-detection
        // cannot overwrite the user's manual scroll scope.
        cancelInFlightElementDetection(clearWakeRetry: true)

        let x = Double(location.x)
        let y = Double(location.y)
        let cachedQuery = spatialIndex.query(atX: x, y: y)

        if hoverSnapHierarchy.levels.isEmpty {
            hoverSnapHierarchy = ScreenshotSnapHierarchy.build(
                candidates: cachedQuery?.candidates ?? [],
                preferredRect: cachedQuery?.preferred ?? hoverUIElement,
                windowRect: cachedQuery?.window.rect,
                screenBounds: screenBoundsRect
            )
            if cachedQuery?.hitExploredLeaf == true {
                hasDetectedElementsForCurrentPoint = true
            }
        }

        let stepped = hoverSnapHierarchy.step(by: steps)
        // Only trigger an immediate cold element probe when stepping deeper
        // could not advance (`!stepped`) and elements have not yet been probed.
        // If stepping down from fullScreen -> window already succeeded, keep
        // the user's chosen window level instead of overwriting it with an element.
        let needsImmediateDetection = steps < 0
            && !stepped
            && !hasDetectedElementsForCurrentPoint
            && cachedQuery != nil

        isScrollLevelLocked = true
        uiElementCandidatePoint = location

        if stepped || !needsImmediateDetection {
            commitCurrentHierarchyTarget(showHint: true)
        }

        if needsImmediateDetection {
            uiElementCandidatePoint = nil
            scheduleUIElementDetection(
                at: location,
                movementGeneration: pointerMovementGeneration,
                delayNanoseconds: 0,
                pendingScrollStep: steps
            )
        }
    }

    private func resetUIElementRecognition() {
        cancelInFlightElementDetection(clearWakeRetry: true)
        uiElementCandidatePoint = nil
        currentHoverWindowID = nil
        hoverUIElement = nil
        hoverState.reset()
        hoverSnapHierarchy = .empty
        hasDetectedElementsForCurrentPoint = false
        clearScrollSnapState()
        lastProbeDispatchUptime = 0
        pointerMovementGeneration = 0
        uiElementAutoSelectionSuppressed = false
    }

    private func invalidateUIElementCandidate(
        suppress: Bool,
        preserveSuggestion: Bool = false
    ) {
        cancelInFlightElementDetection(clearWakeRetry: suppress)
        uiElementCandidatePoint = nil
        if !preserveSuggestion {
            hoverUIElement = nil
            hoverSnapTarget = nil
            hoverSnapHierarchy = .empty
            hasDetectedElementsForCurrentPoint = false
            clearScrollSnapState()
        }
        if suppress {
            clearScrollSnapState()
            uiElementAutoSelectionSuppressed = true
        }
    }

    private func isStableUIElementCandidate(
        _ candidate: ScreenshotRect,
        at location: NSPoint
    ) -> Bool {
        guard let candidatePoint = uiElementCandidatePoint,
              !uiElementAutoSelectionSuppressed,
              candidate.contains(x: Double(location.x), y: Double(location.y)) else {
            return false
        }
        let threshold = isScrollLevelLocked
            ? Self.uiElementScrollLockedMovementThreshold
            : Self.uiElementMovementThreshold
        return hypot(
            Double(location.x - candidatePoint.x),
            Double(location.y - candidatePoint.y)
        ) <= threshold
    }

    private func scheduleUIElementDetection(
        at location: NSPoint,
        movementGeneration: Int,
        delayNanoseconds overrideDelay: UInt64? = nil,
        pendingScrollStep: Int = 0
    ) {
        cancelInFlightElementDetection(clearWakeRetry: false)
        guard phase == .selecting,
              dragSession == nil,
              uiElementCandidatePoint == nil,
              !uiElementAutoSelectionSuppressed else {
            return
        }

        let delayNanoseconds = overrideDelay ?? elementSnapDelayNanoseconds
        if delayNanoseconds == 0 {
            let x = Double(location.x)
            let y = Double(location.y)
            guard let query = spatialIndex.query(atX: x, y: y) else {
                currentHoverWindowID = nil
                hoverUIElement = nil
                hoverWindow = nil
                hoverSnapHierarchy = ScreenshotSnapHierarchy.build(
                    candidates: [],
                    preferredRect: nil,
                    windowRect: nil,
                    screenBounds: screenBoundsRect
                )
                hasDetectedElementsForCurrentPoint = true
                hoverSnapTarget = hoverSnapHierarchy.current ?? ScreenshotHoverPolicy.resolve(
                    element: nil,
                    window: nil,
                    screenBounds: screenBoundsRect
                )
                uiElementCandidatePoint = location
                return
            }
            if query.hitExploredLeaf && pendingScrollStep == 0 {
                commitSpatialQuery(query, at: location)
                return
            }
            lastProbeDispatchUptime = DispatchTime.now().uptimeNanoseconds
            launchElementProbe(
                at: location,
                window: query.window,
                movementGeneration: movementGeneration,
                pendingScrollStep: pendingScrollStep,
                coalescingMode: pendingScrollStep == 0 && configuredElementSnapDelayMilliseconds == 0
            )
            return
        }

        let requestID = UUID()
        uiElementDetectionRequestID = requestID
        let sessionID = captureSessionID
        let bounds = screenBoundsRect

        uiElementDetectionTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.phase == .selecting,
                  self.dragSession == nil,
                  self.captureSessionID == sessionID,
                  self.uiElementDetectionRequestID == requestID,
                  self.pointerMovementGeneration == movementGeneration,
                  !self.uiElementAutoSelectionSuppressed else {
                return
            }

            let x = Double(location.x)
            let y = Double(location.y)
            guard let query = self.spatialIndex.query(atX: x, y: y) else {
                self.uiElementDetectionTask = nil
                self.currentHoverWindowID = nil
                self.hoverUIElement = nil
                self.hoverWindow = nil
                self.hoverSnapHierarchy = ScreenshotSnapHierarchy.build(
                    candidates: [],
                    preferredRect: nil,
                    windowRect: nil,
                    screenBounds: bounds
                )
                self.hasDetectedElementsForCurrentPoint = true
                self.hoverSnapTarget = self.hoverSnapHierarchy.current ?? ScreenshotHoverPolicy.resolve(
                    element: nil,
                    window: nil,
                    screenBounds: bounds
                )
                self.uiElementCandidatePoint = location
                return
            }

            // Tier-0 spatial cache hit after dwell (<0.1 ms, 0 AX IPCs).
            if query.hitExploredLeaf && pendingScrollStep == 0 {
                self.uiElementDetectionTask = nil
                self.commitSpatialQuery(query, at: location)
                return
            }

            self.uiElementDetectionTask = nil
            self.lastProbeDispatchUptime = DispatchTime.now().uptimeNanoseconds
            self.launchElementProbe(
                at: location,
                window: query.window,
                movementGeneration: movementGeneration,
                pendingScrollStep: pendingScrollStep,
                coalescingMode: false
            )
        }
    }

    private func launchElementProbe(
        at location: NSPoint,
        window: ScreenshotSpatialIndex.WindowEntry,
        movementGeneration: Int,
        pendingScrollStep: Int,
        coalescingMode: Bool
    ) {
        let requestID = UUID()
        uiElementDetectionRequestID = requestID
        let sessionID = captureSessionID
        let screenTop = Double(
            NSScreen.screens.first?.frame.maxY ?? screenFrame.maxY
        )
        let bounds = screenBoundsRect
        let point = CGPoint(x: location.x, y: location.y)
        let context = axSessionContext
        let cancellation = ScreenshotUIElementDetector.CancellationFlag()
        uiElementCancellation = cancellation
        inFlightProbeWindowID = window.windowID

        // Sample before background dispatch. Restore (Esc / confirm / snapshot)
        // can bump generation while AX work is in flight; detect must not
        // re-sample the new generation and re-arm Chromium AX.
        let generation = ScreenshotUIElementDetector.currentWakeGeneration()

        uiElementDetectionTask = Task { @MainActor [weak self] in
            let detection = await ScreenshotUIElementDetector.detectCandidatesAsync(
                at: point,
                processID: window.processID,
                accessibilityScreenTop: screenTop,
                windowRect: window.rect,
                screenBounds: bounds,
                generation: generation,
                sessionContext: context,
                cancellation: cancellation
            )

            guard let self,
                  self.captureSessionID == sessionID,
                  self.phase == .selecting else {
                return
            }

            // Opportunistically retain all discovered rects (ancestors + siblings)
            // even if the pointer moved while the probe was in flight. Only record
            // an `exploredPoint` when the probe completed cleanly without hitting
            // budget/cap/timeout.
            if !detection.timedOut && !cancellation.isCancelled {
                let recordExploredPoint: (x: Double, y: Double)? = {
                    if detection.isIncomplete {
                        return nil
                    }
                    if detection.didTriggerWake && detection.preferred == nil {
                        return nil
                    }
                    if detection.exploredLeafRect != nil {
                        return nil
                    }
                    return (x: Double(location.x), y: Double(location.y))
                }()
                self.spatialIndex.insert(
                    elements: detection.discoveredElements,
                    forWindowID: window.windowID,
                    exploredPoint: recordExploredPoint
                )
            }

            let isCurrentRequest = self.uiElementDetectionRequestID == requestID
            if isCurrentRequest {
                self.uiElementDetectionTask = nil
                self.uiElementCancellation = nil
                self.inFlightProbeWindowID = nil
            }

            guard !Task.isCancelled,
                  isCurrentRequest,
                  self.dragSession == nil,
                  !self.uiElementAutoSelectionSuppressed else {
                return
            }

            // Always drain any queued latest-wins move that arrived while this
            // probe was in flight (regardless of `coalescingMode`), so a move
            // overlapping `beginCapture` or a scroll-triggered probe is never orphaned.
            if self.pendingCoalescedLocation != nil,
               !self.isScrollLevelLocked,
               pendingScrollStep == 0 {
                let now = DispatchTime.now().uptimeNanoseconds
                let elapsed = now &- self.lastProbeDispatchUptime
                if let latest = self.pendingCoalescedLocation,
                   let latestQuery = self.spatialIndex.query(atX: Double(latest.x), y: Double(latest.y)),
                   latestQuery.hitExploredLeaf {
                    self.pendingCoalescedLocation = nil
                    self.commitSpatialQuery(latestQuery, at: latest)
                    return
                }
                if elapsed >= Self.uiElementCoalesceIntervalNanoseconds {
                    self.flushPendingCoalescedLocation()
                } else if self.coalescedFlushTask == nil {
                    let remaining = Self.uiElementCoalesceIntervalNanoseconds &- elapsed
                    self.coalescedFlushTask = Task { @MainActor [weak self] in
                        do {
                            try await Task.sleep(nanoseconds: remaining)
                        } catch {
                            return
                        }
                        guard let self,
                              !Task.isCancelled,
                              self.phase == .selecting,
                              self.dragSession == nil,
                              self.captureSessionID == sessionID,
                              !self.isScrollLevelLocked,
                              !self.uiElementAutoSelectionSuppressed else {
                            return
                        }
                        self.coalescedFlushTask = nil
                        self.flushPendingCoalescedLocation()
                    }
                }
                return
            }

            // Respect pointer movement generation in non-coalescing mode, and
            // never overwrite an active scroll-lock unless servicing a scroll step.
            if !coalescingMode && self.pointerMovementGeneration != movementGeneration {
                return
            }
            if self.isScrollLevelLocked && pendingScrollStep == 0 {
                return
            }

            let mergedQuery = self.spatialIndex.query(atX: Double(location.x), y: Double(location.y))
            let finalCandidates = (mergedQuery?.candidates.isEmpty == false)
                ? mergedQuery!.candidates
                : detection.candidates
            let finalPreferred = detection.preferred ?? mergedQuery?.preferred

            self.currentHoverWindowID = window.windowID
            self.hoverWindow = window.rect
            self.hoverUIElement = finalPreferred
            self.hoverSnapHierarchy = ScreenshotSnapHierarchy.build(
                candidates: finalCandidates,
                preferredRect: finalPreferred,
                windowRect: window.rect,
                screenBounds: bounds
            )
            self.hasDetectedElementsForCurrentPoint = true
            self.uiElementCandidatePoint = location

            if pendingScrollStep != 0 {
                if self.hoverSnapHierarchy.current?.kind == .element {
                    if pendingScrollStep < -1 {
                        _ = self.hoverSnapHierarchy.step(by: pendingScrollStep + 1)
                    }
                } else {
                    _ = self.hoverSnapHierarchy.step(by: pendingScrollStep)
                }
                self.isScrollLevelLocked = true
                self.commitCurrentHierarchyTarget(showHint: true)
            } else {
                self.hoverSnapTarget = self.hoverSnapHierarchy.current ?? ScreenshotHoverPolicy.resolve(
                    element: finalPreferred,
                    window: window.rect,
                    screenBounds: bounds
                )
            }

            if finalPreferred == nil && detection.didTriggerWake && pendingScrollStep == 0 {
                self.scheduleProgressiveWakeRetry(forWindowID: window.windowID)
            }
        }
    }

    private func scheduleProgressiveWakeRetry(forWindowID windowID: CGWindowID) {
        guard uiElementWakeRetryTask == nil,
              phase == .selecting,
              !uiElementAutoSelectionSuppressed else {
            return
        }
        let sessionID = captureSessionID
        uiElementWakeRetryTask = Task { @MainActor [weak self] in
            for stepDelay in Self.uiElementWakeRetryDelaysNanoseconds {
                do {
                    try await Task.sleep(nanoseconds: stepDelay)
                } catch {
                    return
                }
                guard let self,
                      !Task.isCancelled,
                      self.phase == .selecting,
                      self.dragSession == nil,
                      self.captureSessionID == sessionID,
                      !self.isScrollLevelLocked,
                      !self.uiElementAutoSelectionSuppressed else {
                    return
                }
                let location = NSEvent.mouseLocation
                guard let window = self.spatialIndex.window(
                    atX: Double(location.x),
                    y: Double(location.y)
                ), window.windowID == windowID else {
                    self.uiElementWakeRetryTask = nil
                    return
                }
                if self.hoverUIElement != nil {
                    self.uiElementWakeRetryTask = nil
                    return
                }

                let probeMovementGeneration = self.pointerMovementGeneration
                let generation = ScreenshotUIElementDetector.currentWakeGeneration()
                let cancellation = ScreenshotUIElementDetector.CancellationFlag()
                let screenTop = Double(NSScreen.screens.first?.frame.maxY ?? self.screenFrame.maxY)
                let bounds = self.screenBoundsRect
                let detection = await ScreenshotUIElementDetector.detectCandidatesAsync(
                    at: CGPoint(x: location.x, y: location.y),
                    processID: window.processID,
                    accessibilityScreenTop: screenTop,
                    windowRect: window.rect,
                    screenBounds: bounds,
                    generation: generation,
                    sessionContext: self.axSessionContext,
                    cancellation: cancellation
                )
                guard !Task.isCancelled,
                      self.phase == .selecting,
                      self.dragSession == nil,
                      self.captureSessionID == sessionID,
                      !self.isScrollLevelLocked,
                      !self.uiElementAutoSelectionSuppressed else {
                    return
                }
                if !detection.timedOut && !detection.discoveredElements.isEmpty {
                    self.spatialIndex.insert(
                        elements: detection.discoveredElements,
                        forWindowID: window.windowID,
                        exploredPoint: nil
                    )
                }
                if let preferred = detection.preferred {
                    let currentMouse = NSEvent.mouseLocation
                    let mouseX = Double(currentMouse.x)
                    let mouseY = Double(currentMouse.y)
                    let stillSameCursor = self.pointerMovementGeneration == probeMovementGeneration
                        || preferred.contains(x: mouseX, y: mouseY)
                    if stillSameCursor,
                       self.hoverUIElement == nil,
                       preferred.contains(x: mouseX, y: mouseY),
                       let currentWindow = self.spatialIndex.window(atX: mouseX, y: mouseY),
                       currentWindow.windowID == window.windowID {
                        let merged = self.spatialIndex.query(atX: mouseX, y: mouseY)
                        let candidates = (merged?.candidates.isEmpty == false)
                            ? merged!.candidates
                            : detection.candidates
                        self.currentHoverWindowID = window.windowID
                        self.hoverWindow = window.rect
                        self.hoverUIElement = preferred
                        self.hoverSnapHierarchy = ScreenshotSnapHierarchy.build(
                            candidates: candidates,
                            preferredRect: preferred,
                            windowRect: window.rect,
                            screenBounds: bounds
                        )
                        self.hasDetectedElementsForCurrentPoint = true
                        self.uiElementCandidatePoint = currentMouse
                        self.hoverSnapTarget = self.hoverSnapHierarchy.current ?? ScreenshotHoverPolicy.resolve(
                            element: preferred,
                            window: window.rect,
                            screenBounds: bounds
                        )
                    }
                    self.uiElementWakeRetryTask = nil
                    return
                }
            }
            self?.uiElementWakeRetryTask = nil
        }
    }

    private var screenBoundsRect: ScreenshotRect {
        ScreenshotRect(
            x: Double(screenFrame.minX),
            y: Double(screenFrame.minY),
            width: Double(screenFrame.width),
            height: Double(screenFrame.height)
        )
    }

    private func enterAnnotating() {
        ScreenshotUIElementDetector.restoreAwakenedProcesses()
        resetUIElementRecognition()
        spatialIndex.reset()
        axSessionContext = .empty
        phase = .annotating
        restoreAnnotationTool()
        annotations = []
        undoStack = []
        redoStack = []
        draftAnnotation = nil
        textDraft = nil
        hoverWindow = nil
        hoverUIElement = nil
        hoverSnapTarget = nil
        hoverSnapHierarchy = .empty
        hasDetectedElementsForCurrentPoint = false
        clearScrollSnapState()
        if hoverTarget != .none {
            hoverTarget = .none
        }
        isDraggingMove = false
        dragSession = nil
        isPickingColor = false
        pickedPreview = nil
        if let selection {
            rememberSelection(selection)
        }
        applyCursor(for: .none, dragging: false)
        openOCRIfRequested()
    }

    private func openOCRIfRequested() {
        guard shouldOpenOCRAfterSelection else { return }
        shouldOpenOCRAfterSelection = false
        toggleOCR()
    }

    private func rememberSelection(_ rect: ScreenshotRect) {
        guard let appState else { return }
        var removedFiles: [String] = []
        var entryID: String?
        appState.updateSettings { settings in
            removedFiles = settings.recentScreenshotRegions.remember(rect)
            entryID = settings.recentScreenshotRegions.entries.first?.id
        }
        appState.screenshotSnapshotStore.remove(fileNames: removedFiles)
        activeRegionEntryID = entryID
        if appState.settings.rememberScreenshotScreen, let entryID {
            attachCurrentScreenSnapshot(toEntryID: entryID)
        }
    }

    private func attachCurrentScreenSnapshot(toEntryID entryID: String) {
        guard let appState, appState.settings.rememberScreenshotScreen,
              let image = screenImage, screenFrame.width > 0, screenFrame.height > 0 else { return }
        let fileName = "\(UUID().uuidString).png"
        let snapshot = ScreenshotScreenSnapshot(
            imageFileName: fileName,
            screenFrame: ScreenshotRect(
                x: Double(screenFrame.minX),
                y: Double(screenFrame.minY),
                width: Double(screenFrame.width),
                height: Double(screenFrame.height)
            ),
            displayUUID: currentDisplayUUID,
            annotations: annotations
        )
        var replacedFile: String?
        appState.updateSettings { settings in
            replacedFile = settings.recentScreenshotRegions.setSnapshot(snapshot, forEntryID: entryID)
        }
        if let replacedFile {
            appState.screenshotSnapshotStore.remove(fileNames: [replacedFile])
        }

        pendingSnapshotImages[fileName] = image
        let storedImage = ScreenshotStoredImage(image: image)
        let store = appState.screenshotSnapshotStore
        Task { @MainActor [weak self, weak appState] in
            let failure = await Task.detached(priority: .utility) {
                do {
                    guard let image = storedImage.image else {
                        throw ScreenshotSnapshotStoreError.encodeFailed
                    }
                    try store.write(image, fileName: fileName)
                    return nil as String?
                } catch {
                    return error.localizedDescription
                }
            }.value
            guard let self, let appState else { return }
            self.pendingSnapshotImages.removeValue(forKey: fileName)
            let currentSnapshot = appState.settings.recentScreenshotRegions
                .entry(id: entryID)?.snapshot
            guard currentSnapshot?.imageFileName == fileName,
                  appState.settings.rememberScreenshotScreen else {
                store.remove(fileNames: [fileName])
                return
            }
            guard let failure else { return }
            appState.updateSettings { settings in
                if settings.recentScreenshotRegions.entry(id: entryID)?
                    .snapshot?.imageFileName == fileName {
                    settings.recentScreenshotRegions.removeSnapshot(forEntryID: entryID)
                }
            }
            store.remove(fileNames: [fileName])
            if self.phase != .idle {
                self.statusMessage = L("屏幕快照保存失败：\(failure)", "Failed to save screen snapshot: \(failure)")
            }
        }
    }

    private func persistActiveRegionState() {
        guard let appState, let activeRegionEntryID, let selection else { return }
        let currentFrame = ScreenshotRect(
            x: Double(screenFrame.minX),
            y: Double(screenFrame.minY),
            width: Double(screenFrame.width),
            height: Double(screenFrame.height)
        )
        let storedSelection: ScreenshotRect
        if let snapshot = appState.settings.recentScreenshotRegions
            .entry(id: activeRegionEntryID)?.snapshot {
            storedSelection = ScreenshotScreenMapping.map(
                selection,
                from: currentFrame,
                to: snapshot.screenFrame
            )
        } else {
            storedSelection = selection
        }
        var removedFiles: [String] = []
        appState.updateSettings { settings in
            removedFiles = settings.recentScreenshotRegions.updateEntry(
                id: activeRegionEntryID,
                selection: storedSelection,
                annotations: annotations
            )
        }
        appState.screenshotSnapshotStore.remove(fileNames: removedFiles)
    }

    private var canRestoreRememberedRegion: Bool {
        guard dragSession == nil, !isPickingColor, !isOCRPresented, !showRecordPopover else { return false }
        switch phase {
        case .selecting:
            return true
        case .annotating:
            return draftAnnotation == nil && textDraft == nil
        default:
            return false
        }
    }

    private func restoreRememberedRegion(delta: Int) {
        guard canRestoreRememberedRegion else { return }
        persistActiveRegionState()
        guard let appState else { return }
        let memory = appState.settings.recentScreenshotRegions
        guard !memory.entries.isEmpty else {
            statusMessage = L("暂无历史截图区域", "No recent screenshot regions")
            return
        }
        guard let entry = memory.cycleEntry(from: &regionHistoryIndex, delta: delta) else { return }
        snapshotRestoreID = UUID()
        let restoreID = snapshotRestoreID

        if appState.settings.rememberScreenshotScreen, let snapshot = entry.snapshot {
            statusMessage = L("正在还原屏幕…", "Restoring screen…")
            if let image = pendingSnapshotImages[snapshot.imageFileName] {
                applyRememberedScreen(image: image, entry: entry)
                return
            }
            let store = appState.screenshotSnapshotStore
            isRestoringSnapshot = true
            Task { @MainActor [weak self] in
                let stored = await Task.detached(priority: .userInitiated) {
                    ScreenshotStoredImage(image: store.load(fileName: snapshot.imageFileName))
                }.value
                guard let self, self.snapshotRestoreID == restoreID else { return }
                guard let image = stored.image else {
                    self.removeBrokenSnapshotAndRestoreRegion(entry)
                    return
                }
                self.applyRememberedScreen(image: image, entry: entry)
            }
            return
        }

        restorePlainRegion(entry)
    }

    private func applyRememberedScreen(image: CGImage, entry: ScreenshotRegionMemoryEntry) {
        guard let snapshot = entry.snapshot else {
            restorePlainRegion(entry)
            return
        }
        applyScreenContext(
            image: image,
            sourceFrame: snapshot.screenFrame,
            displayUUID: snapshot.displayUUID,
            selection: entry.selection,
            annotations: snapshot.annotations,
            entryID: entry.id
        )
    }

    private func restorePlainRegion(_ entry: ScreenshotRegionMemoryEntry) {
        guard let image = baselineScreenImage, baselineScreenFrame.width > 0, baselineScreenFrame.height > 0 else {
            statusMessage = L("无法恢复本次截图画面", "Unable to restore this screenshot frame")
            return
        }
        applyScreenContext(
            image: image,
            sourceFrame: ScreenshotRect(
                x: Double(baselineScreenFrame.minX),
                y: Double(baselineScreenFrame.minY),
                width: Double(baselineScreenFrame.width),
                height: Double(baselineScreenFrame.height)
            ),
            displayUUID: baselineDisplayUUID,
            selection: entry.selection,
            annotations: [],
            entryID: entry.id
        )
    }

    private func removeBrokenSnapshotAndRestoreRegion(_ entry: ScreenshotRegionMemoryEntry) {
        guard let appState, let fileName = entry.snapshot?.imageFileName else {
            restorePlainRegion(entry)
            return
        }
        appState.updateSettings { settings in
            if settings.recentScreenshotRegions.entry(id: entry.id)?
                .snapshot?.imageFileName == fileName {
                settings.recentScreenshotRegions.removeSnapshot(forEntryID: entry.id)
            }
        }
        appState.screenshotSnapshotStore.remove(fileNames: [fileName])
        var plainEntry = entry
        plainEntry.snapshot = nil
        restorePlainRegion(plainEntry)
        statusMessage = L("屏幕快照不可用，已恢复选区", "Screen snapshot unavailable; restored selection only")
    }

    private func applyScreenContext(
        image: CGImage,
        sourceFrame: ScreenshotRect,
        displayUUID: String?,
        selection rawSelection: ScreenshotRect,
        annotations restoredAnnotations: [ScreenshotAnnotation],
        entryID: String
    ) {
        isRestoringSnapshot = false
        let targetScreen = screen(matchingDisplayUUID: displayUUID)
            ?? panel?.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let targetScreen else {
            statusMessage = L("无法确定历史截图所在屏幕", "Unable to determine the display for this recent screenshot")
            return
        }
        let targetFrame = ScreenshotRect(
            x: Double(targetScreen.frame.minX),
            y: Double(targetScreen.frame.minY),
            width: Double(targetScreen.frame.width),
            height: Double(targetScreen.frame.height)
        )
        let mapped = ScreenshotScreenMapping.map(rawSelection, from: sourceFrame, to: targetFrame)
        let clamped = ScreenshotSelectionPolicy.clamp(mapped, to: targetFrame)
        guard ScreenshotSelectionPolicy.isValidSelection(clamped) else {
            statusMessage = L("历史区域已超出当前屏幕", "Recent region is outside the current display")
            return
        }

        invalidateOCRCache()
        panel?.setFrame(targetScreen.frame, display: true)
        screenImage = image
        screenFrame = targetScreen.frame
        currentDisplayUUID = self.displayUUID(for: targetScreen)
        toolSizeDisplayKey = Self.toolSizeDisplayKey(for: targetScreen)
        applyToolSizes(for: toolSizeDisplayKey)
        screenPreviewImage = nsImage(from: image, screenFrame: targetScreen.frame)
        mosaicPreviewImage = nil
        windowCandidates = []
        windows = []
        spatialIndex.reset()
        axSessionContext = .empty
        selection = clamped
        draftSelection = nil
        hoverWindow = nil
        ScreenshotUIElementDetector.restoreAwakenedProcesses()
        resetUIElementRecognition()
        phase = .annotating
        restoreAnnotationTool()
        annotations = restoredAnnotations
        undoStack = []
        redoStack = []
        draftAnnotation = nil
        textDraft = nil
        hoverTarget = .none
        isDraggingMove = false
        dragSession = nil
        isPickingColor = false
        pickedPreview = nil
        pickLoupePixels = []
        activeRegionEntryID = entryID
        applyCursor(for: .none, dragging: false)
        statusMessage = nil
        openOCRIfRequested()
    }

    private func updatePickedPreview(at location: NSPoint) {
        guard let image = screenImage else {
            pickedPreview = nil
            pickLoupePixels = []
            return
        }
        // 长截图在屏幕上按 selection 的适配矩形显示，不能拿整屏 frame
        // 映射，否则会把指针位置换算到错误的源像素。
        let sampleFrame = isLongImageSession
            ? (selection.map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) } ?? screenFrame)
            : screenFrame
        guard let pixel = PickedColorSampling.pixelCoordinate(
            imageWidth: image.width,
            imageHeight: image.height,
            screenFrame: sampleFrame,
            point: location
        ) else {
            pickedPreview = nil
            pickLoupePixels = []
            return
        }
        // 只读取冻结帧；SwiftUI 的变暗遮罩不在这块像素缓冲区内。
        pickedPreview = PickedColorSampling.samplePixel(from: image, x: pixel.x, y: pixel.y)
        let radius = Self.pickLoupeRadius
        let side = radius * 2 + 1
        var cells: [PickedColor] = []
        cells.reserveCapacity(side * side)
        for row in (pixel.y - radius)...(pixel.y + radius) {
            for col in (pixel.x - radius)...(pixel.x + radius) {
                cells.append(
                    PickedColorSampling.samplePixel(from: image, x: col, y: row)
                        ?? PickedColor(r: 0, g: 0, b: 0)
                )
            }
        }
        pickLoupePixels = cells
    }

    /// 使用工具栏实际布局，包含贴近屏幕底部时移入选区的部分。
    private func isPointerOverAnnotationChrome(x: Double, y: Double) -> Bool {
        phase == .annotating && annotationToolbarFrame.contains(CGPoint(x: x, y: y))
    }

    private func recordUndoCheckpoint() {
        undoStack.append(annotations)
        if undoStack.count > 50 {
            undoStack.removeFirst(undoStack.count - 50)
        }
        redoStack.removeAll()
    }

    /// 删除入口共用同一撤销和编号重排逻辑。
    func deleteAnnotation(id: UUID) {
        guard phase == .annotating, commitTextDraft(),
              let index = annotations.firstIndex(where: { $0.id == id }) else { return }
        recordUndoCheckpoint()
        let removed = annotations.remove(at: index)
        if removed.sequenceNumber != nil,
           currentSessionStyle.renumberNumberedTextOnDelete {
            annotations = ScreenshotAnnotationNumbering.renumber(annotations)
            if let selection {
                for index in annotations.indices
                where annotations[index].kind == .text && annotations[index].sequenceNumber != nil {
                    let annotation = annotations[index]
                    let frame = ScreenshotTextLayout.frame(
                        text: annotation.text, sequenceNumber: annotation.sequenceNumber,
                        fontSize: max(10, annotation.lineWidthNormalized * min(selection.width, selection.height)),
                        anchor: CGPoint(x: annotation.startX * selection.width, y: annotation.startY * selection.height),
                        selectionSize: CGSize(width: selection.width, height: selection.height)
                    )
                    annotations[index].startX = frame.minX / selection.width
                    annotations[index].startY = frame.minY / selection.height
                    annotations[index].endX = frame.maxX / selection.width
                    annotations[index].endY = frame.maxY / selection.height
                }
            }
        }
        persistActiveRegionState()
    }

    /// 从现有最大编号计算草稿前缀，空草稿不会消耗编号。
    private func beginTextDraft(atScreenX x: Double, y: Double, selection: ScreenshotRect) {
        let w = max(selection.width, 1)
        let h = max(selection.height, 1)
        let nx = min(max((x - selection.minX) / w, 0), 1)
        // Normalized top-left Y (down positive).
        let ny = min(max(1 - (y - selection.minY) / h, 0), 1)
        textDraft = TextDraft(
            annotationID: nil,
            anchorX: nx,
            anchorY: ny,
            text: "",
            color: annotationColor,
            sequenceNumber: numberedTextEnabled
                ? ScreenshotAnnotationNumbering.nextNumber(in: annotations)
                : nil,
            fontSizeNormalized: textFontNormalized
        )
    }

    /// 二次编辑沿用原标注的样式与位置。
    private func beginTextEdit(_ annotation: ScreenshotAnnotation) {
        guard annotation.kind == .text else { return }
        closeOCR()
        annotationTool = .text
        dragSession = nil
        draftAnnotation = nil
        isDraggingMove = false
        selectedAnnotationID = annotation.id
        textDraft = TextDraft(
            annotationID: annotation.id,
            anchorX: annotation.startX,
            anchorY: annotation.startY,
            text: annotation.text,
            color: annotation.color,
            sequenceNumber: annotation.sequenceNumber,
            fontSizeNormalized: annotation.lineWidthNormalized
        )
    }

    private func updateAnnotatingHover(x: Double, y: Double) {
        guard phase == .annotating, let selection else {
            hoverTarget = .none
            return
        }
        if !isLongImageSession,
           let handle = ScreenshotSelectionResize.handle(atX: x, y: y, in: selection) {
            hoverTarget = .resize(handle)
            return
        }
        if let hit = hitAnnotation(atScreenX: x, y: y, selection: selection) {
            hoverTarget = .annotation(hit.id)
            return
        }
        if !isLongImageSession, isSelectionMoveZone(x: x, y: y, selection: selection) {
            hoverTarget = .selection
            return
        }
        hoverTarget = .none
    }

    private func hitAnnotation(
        atScreenX x: Double,
        y: Double,
        selection: ScreenshotRect
    ) -> ScreenshotAnnotation? {
        let nx = (x - selection.minX) / max(selection.width, 1)
        let ny = 1 - (y - selection.minY) / max(selection.height, 1)
        guard nx >= -0.05, nx <= 1.05, ny >= -0.05, ny <= 1.05 else {
            return nil
        }
        return ScreenshotAnnotationHitTest.annotation(
            atX: nx,
            y: ny,
            in: annotations,
            selectionAspect: selection.width / max(selection.height, 1)
        )
    }

    /// Center move handle — crop borders are reserved for directional resizing.
    private func isSelectionMoveZone(x: Double, y: Double, selection: ScreenshotRect) -> Bool {
        guard selection.contains(x: x, y: y) else { return false }
        let handle = 18.0
        return abs(x - selection.midX) <= handle && abs(y - selection.midY) <= handle
    }

    private func setCursor(_ kind: CursorKind) {
        guard activeCursorKind != kind else { return }
        activeCursorKind = kind
        switch kind {
        case .arrow:
            NSCursor.arrow.set()
        case .crosshair:
            NSCursor.crosshair.set()
        case .eyedropper:
            Self.eyedropperCursor.set()
        case .openHand:
            NSCursor.openHand.set()
        case .closedHand:
            NSCursor.closedHand.set()
        case .resizeLeftRight:
            NSCursor.resizeLeftRight.set()
        case .resizeUpDown:
            NSCursor.resizeUpDown.set()
        case .resizeNWSE:
            Self.northwestSoutheastResizeCursor.set()
        case .resizeNESW:
            Self.northeastSouthwestResizeCursor.set()
        }
    }

    private func applyCursor(for target: HoverTarget, dragging: Bool) {
        if isPickingColor {
            setCursor(.eyedropper)
            return
        }
        switch phase {
        case .selecting:
            // Plus/crosshair only while choosing a region.
            setCursor(.crosshair)
        case .annotating:
            switch target {
            case .selection, .annotation:
                setCursor(dragging ? .closedHand : .openHand)
            case let .resize(handle):
                switch handle {
                case .left, .right:
                    setCursor(.resizeLeftRight)
                case .top, .bottom:
                    setCursor(.resizeUpDown)
                case .topLeft, .bottomRight:
                    setCursor(.resizeNWSE)
                case .topRight, .bottomLeft:
                    setCursor(.resizeNESW)
                }
            case .none:
                setCursor(.arrow)
            }
        case .idle, .countdown, .recording, .exporting, .scrollingCapture:
            setCursor(.arrow)
        }
    }

    private func currentRenderSnapshot(style: ScreenshotStyle? = nil) -> ScreenshotRenderSnapshot? {
        guard let source = screenImage, let selection else {
            return nil
        }
        let allAnnotations = annotations + (draftAnnotation.map { [$0] } ?? [])
        // Long-image sessions display a fitted rect on screen, but export must use the full bitmap.
        if isLongImageSession {
            let w = Double(source.width)
            let h = Double(source.height)
            return ScreenshotRenderSnapshot(
                source: source,
                screenFrame: CGRect(x: 0, y: 0, width: w, height: h),
                selection: ScreenshotRect(x: 0, y: 0, width: w, height: h),
                annotations: allAnnotations,
                style: style ?? currentSessionStyle
            )
        }
        // Rebuild style from live fields so export canvas margin matches the「间距」slider exactly.
        return ScreenshotRenderSnapshot(
            source: source,
            screenFrame: screenFrame,
            selection: selection,
            annotations: allAnnotations,
            style: style ?? currentSessionStyle
        )
    }

    private var currentSessionStyle: ScreenshotStyle {
        ScreenshotStyle(
            cornerRadius: liveCornerRadius,
            shadowEnabled: liveShadowEnabled,
            shadowBlur: liveShadowBlur,
            contentPadding: liveContentPadding,
            strokeWidthNormalized: strokeWidthNormalized,
            textFontNormalized: textFontNormalized,
            mosaicBlockSize: mosaicBlockSize,
            numberedTextEnabled: numberedTextEnabled,
            renumberNumberedTextOnDelete: appState?.settings.screenshotStyle.renumberNumberedTextOnDelete ?? true,
            arrowCurved: arrowCurved,
            lineStyle: lineStyle,
            rectangleCornerRadius: rectangleCornerRadius,
            lastAnnotationTool: rememberedAnnotationTool,
            // 这两项只在设置里改，截图过程中保存样式时不能用会话里的旧值覆盖。
            rememberLastAnnotationTool: appState?.settings.screenshotStyle.rememberLastAnnotationTool ?? true,
            defaultAnnotationTool: appState?.settings.screenshotStyle.defaultAnnotationTool ?? .rectangle,
            toolSizesByDisplay: toolSizesByDisplay,
            annotationColor: annotationColor,
            customAnnotationColor: customAnnotationColor,
            elementSnapDelayMilliseconds: appState?.settings.screenshotStyle.elementSnapDelayMilliseconds
                ?? ScreenshotStyle.defaultElementSnapDelayMilliseconds
        )
    }

    private func applySessionStyle(_ style: ScreenshotStyle) {
        liveCornerRadius = style.cornerRadius
        liveShadowEnabled = style.shadowEnabled
        liveShadowBlur = style.shadowBlur
        liveContentPadding = style.contentPadding
        mosaicBlockSize = style.mosaicBlockSize
        numberedTextEnabled = style.numberedTextEnabled
        arrowCurved = style.arrowCurved
        lineStyle = style.lineStyle
        rectangleCornerRadius = style.rectangleCornerRadius
        rememberedAnnotationTool = style.lastAnnotationTool
        toolSizesByDisplay = style.toolSizesByDisplay
        annotationColor = style.annotationColor
        customAnnotationColor = style.customAnnotationColor
        let sizes = style.toolSizes(forDisplay: toolSizeDisplayKey)
        strokeWidthNormalized = sizes.strokeWidthNormalized
        textFontNormalized = sizes.textFontNormalized
    }

    private func makeMosaicPreview(blockSize: Double) -> NSImage? {
        guard let screenImage, screenFrame.width > 0, screenFrame.height > 0 else { return nil }
        if isLongImageSession, let selection {
            // Mosaic of the long image scaled into the on-screen fit rect, composited onto the panel.
            let logical = CGRect(x: 0, y: 0, width: selection.width, height: selection.height)
            guard let tile = ScreenshotRenderer.mosaicPreviewImage(
                source: screenImage,
                screenFrame: logical,
                blockSizePoints: blockSize
            ) else { return nil }
            let panelSize = screenFrame.size
            let canvas = NSImage(size: panelSize)
            canvas.lockFocus()
            NSColor.clear.setFill()
            NSRect(origin: .zero, size: panelSize).fill()
            let origin = CGPoint(x: screenFrame.minX, y: screenFrame.minY)
            let local = NSRect(
                x: selection.minX - Double(origin.x),
                y: Double(panelSize.height) - (selection.maxY - Double(origin.y)),
                width: selection.width,
                height: selection.height
            )
            // AppKit image coords: y up from bottom of image.
            let drawRect = NSRect(
                x: local.minX,
                y: Double(panelSize.height) - local.maxY,
                width: local.width,
                height: local.height
            )
            tile.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
            canvas.unlockFocus()
            return canvas
        }
        return ScreenshotRenderer.mosaicPreviewImage(
            source: screenImage,
            screenFrame: screenFrame,
            blockSizePoints: blockSize
        )
    }

    @discardableResult
    private func writePNGToPasteboard(_ data: Data) -> Bool {
        ClipboardCoordinator.shared.writePNG(
            data,
            policy: .ingestOnce(.image(data: data, fileExtension: "png"))
        )
    }

    private func annotation(
        kind: ScreenshotAnnotationKind,
        from start: (x: Double, y: Double),
        to end: (x: Double, y: Double),
        in selection: ScreenshotRect
    ) -> ScreenshotAnnotation {
        let w = max(selection.width, 1)
        let h = max(selection.height, 1)
        // Normalized with top-left origin for consistent drawing in overlay & renderer.
        let startX = (start.x - selection.minX) / w
        let startY = 1 - (start.y - selection.minY) / h
        let endX = (end.x - selection.minX) / w
        let endY = 1 - (end.y - selection.minY) / h
        let curvature = kind == .arrow && arrowCurved
            ? ScreenshotCurvedArrowGeometry.curvature(
                startX: startX * w,
                startY: startY * h,
                endX: endX * w,
                endY: endY * h
            )
            : 0
        return ScreenshotAnnotation(
            kind: kind,
            startX: startX,
            startY: startY,
            endX: endX,
            endY: endY,
            lineWidthNormalized: kind == .mosaic
                ? ScreenshotStyle.defaultStrokeWidthNormalized
                : ScreenshotStyle.annotationLineWidth(
                    strokeWidth: strokeWidthNormalized,
                    selectionShortSide: min(w, h)
                ),
            color: annotationColor,
            // 拖动中的草稿还没进 annotations，所以每次算出来都是同一个序号。
            sequenceNumber: numberedTextEnabled && kind.drawsSequenceBadge
                ? ScreenshotAnnotationNumbering.nextNumber(in: annotations)
                : nil,
            lineStyle: kind == .line ? lineStyle : .solid,
            curvature: curvature,
            cornerRadiusNormalized: kind == .rectangle
                ? ScreenshotStyle.annotationCornerRadius(
                    radius: rectangleCornerRadius,
                    selectionShortSide: min(w, h)
                )
                : 0
        )
    }

    /// 屏幕点换算到选区内的归一化坐标（左上为原点）。
    private func normalizedPoint(x: Double, y: Double, in selection: ScreenshotRect) -> ScreenshotPoint {
        ScreenshotPoint(
            x: (x - selection.minX) / max(selection.width, 1),
            y: 1 - (y - selection.minY) / max(selection.height, 1)
        )
    }

    private func penAnnotation(points: [ScreenshotPoint], in selection: ScreenshotRect) -> ScreenshotAnnotation {
        ScreenshotAnnotation(
            kind: .pen,
            startX: 0,
            startY: 0,
            endX: 0,
            endY: 0,
            lineWidthNormalized: ScreenshotStyle.annotationLineWidth(
                strokeWidth: strokeWidthNormalized,
                selectionShortSide: min(selection.width, selection.height)
            ),
            color: annotationColor,
            lineStyle: lineStyle,
            points: points
        )
    }

    private func persistSessionStyle() {
        appState?.updateSettings { $0.screenshotStyle = currentSessionStyle }
    }

    private func captureDisplay(screen: NSScreen) async -> CGImage? {
        // 静态截图优先使用 Quartz 原生显示缓冲区，确保 Retina 输出保持真实像素尺寸。
        if let image = captureDisplayLegacy(screen: screen) {
            DiagnosticLogger.info(
                .screenshot,
                "capture quartz size=\(image.width)x\(image.height) scale=\(screen.backingScaleFactor)"
            )
            return imageWithDisplayColorSpace(image, for: screen)
        }
        // Quartz 不可用时再退回 SCK；它在部分缩放模式下可能只返回逻辑尺寸。
        if let image = await captureDisplayWithScreenCaptureKit(screen: screen) {
            return imageWithDisplayColorSpace(image, for: screen)
        }
        return nil
    }

    /// SCK 或长截图桥接可能省略 ICC；只替换元数据，不改动原始像素。
    private func imageWithDisplayColorSpace(_ image: CGImage, for screen: NSScreen) -> CGImage {
        let imageHasICC = image.colorSpace.map {
            $0.copyICCData() != nil
        } ?? false
        guard !imageHasICC,
              let colorSpace = screen.colorSpace?.cgColorSpace
                ?? screen.colorSpace?.iccProfileData.flatMap({ CGColorSpace(iccData: $0 as CFData) }),
              colorSpace.model == .rgb,
              let provider = image.dataProvider else {
            return image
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
        ) ?? image
    }

    /// 原生像素、以显示器为参考的静态截图；取样器读取原始像素后再转 sRGB。
    private func captureDisplayWithScreenCaptureKit(screen: NSScreen) async -> CGImage? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let displayID = screen.deviceDescription[key] as? CGDirectDisplayID else {
            return nil
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                return nil
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let scale = Double(screen.backingScaleFactor)
            // CGDisplayPixelsWide/High 在缩放后的 Retina 屏幕上可能返回逻辑尺寸；
            // 用 backing scale 推导输出像素，避免 SCK 生成半分辨率截图。
            let pixels = ScreenCaptureGeometry.nativePixelSize(
                pointWidth: Double(screen.frame.width),
                pointHeight: Double(screen.frame.height),
                backingScale: scale
            )
            let config = SCStreamConfiguration()
            config.width = pixels.width
            config.height = pixels.height
            config.showsCursor = false
            config.pixelFormat = kCVPixelFormatType_32BGRA
            // 不强制 colorSpaceName=sRGB，避免 GPU LUT 把编码 (0,0,0) 抬成 (1,1,1)。
            // 取样器会在读取原始通道后完成色彩转换。
            if #available(macOS 14.0, *) {
                config.captureResolution = .best
            }
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
            DiagnosticLogger.info(
                .screenshot,
                "capture sck size=\(image.width)x\(image.height) scale=\(scale) points=\(display.width)x\(display.height)"
            )
            return image
        } catch {
            DiagnosticLogger.warn(
                .screenshot,
                "sck capture failed=\(error.localizedDescription)"
            )
            return nil
        }
    }

    private func captureDisplayLegacy(screen: NSScreen) -> CGImage? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let displayID = screen.deviceDescription[key] as? CGDirectDisplayID else {
            return nil
        }
        return CGDisplayCreateImage(displayID)
    }

    private func displayUUID(for screen: NSScreen) -> String? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let displayID = screen.deviceDescription[key] as? CGDirectDisplayID,
              let unmanagedUUID = CGDisplayCreateUUIDFromDisplayID(displayID),
              let value = CFUUIDCreateString(kCFAllocatorDefault, unmanagedUUID.takeRetainedValue()) else {
            return nil
        }
        return value as NSString as String
    }

    private func screen(matchingDisplayUUID displayUUID: String?) -> NSScreen? {
        guard let displayUUID else { return nil }
        return NSScreen.screens.first { self.displayUUID(for: $0) == displayUUID }
    }

    private func collectWindowCandidates(on screen: NSScreen) -> [ScreenshotWindowCandidate] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]],
              let primaryTop = NSScreen.screens.first?.frame.maxY else {
            return []
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let screenRect = ScreenshotRect(
            x: Double(screen.frame.minX),
            y: Double(screen.frame.minY),
            width: Double(screen.frame.width),
            height: Double(screen.frame.height)
        )

        var result: [ScreenshotWindowCandidate] = []
        for window in info {
            guard (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let windowNumber = window[kCGWindowNumber as String] as? Int,
                  windowNumber > 0,
                  let ownerPID = window[kCGWindowOwnerPID as String] as? Int,
                  (allowSelfSnap || ownerPID != Int(ownPID)),
                  let layer = window[kCGWindowLayer as String] as? Int,
                  (layer == 0 || (allowSelfSnap && ownerPID == Int(ownPID) && layer <= Int(CGWindowLevelForKey(.popUpMenuWindow)))),
                  let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let quartzFrame = CGRect(dictionaryRepresentation: boundsDictionary),
                  quartzFrame.width >= 40,
                  quartzFrame.height >= 40 else {
                continue
            }
            // Skip menu bar / full desktop-sized desktop windows lightly.
            let appKitFrame = ScreenshotRect(
                x: Double(quartzFrame.minX),
                y: Double(primaryTop - quartzFrame.maxY),
                width: Double(quartzFrame.width),
                height: Double(quartzFrame.height)
            )
            guard let clipped = appKitFrame.intersection(with: screenRect),
                  clipped.area >= 40 * 40 else {
                continue
            }
            // Skip nearly full-screen wallpaper-like layers that match the screen exactly when tiny title.
            result.append(
                ScreenshotWindowCandidate(
                    windowID: CGWindowID(windowNumber),
                    rect: clipped,
                    processID: pid_t(ownerPID)
                )
            )
        }
        return result
    }

    private func nsImage(from cgImage: CGImage, screenFrame: CGRect) -> NSImage {
        NSImage(cgImage: cgImage, size: screenFrame.size)
    }

    /// 每个阶段只接受当前交互窗口的按键，所有监听入口共用这一归属判断。
    private var keyboardEventWindow: NSWindow? {
        if showRecordPopover { return recordSettingsPanel }
        switch phase {
        case .idle:
            return nil
        case .countdown, .recording, .scrollingCapture:
            return recordHUDPanel
        case .exporting where scrollingSession != nil || preScrollScreenImage != nil:
            return recordHUDPanel
        case .selecting, .annotating, .exporting:
            return panel
        }
    }

    private func installMonitors() {
        removeMonitors()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            self?.handleKey(event) == true ? nil : event
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved, .scrollWheel]) { [weak self] event in
            guard let self else { return event }
            return self.handleMouse(event)
        }
    }

    /// 在转换坐标前校验事件归属，避免其他窗口的点击落入截图选区。
    private func handleMouse(_ event: NSEvent) -> NSEvent? {
        guard let panel,
              activeSavePanel == nil,
              !showRecordPopover,
              !panel.ignoresMouseEvents,
              PanelEventRouting.accepts(event, in: panel) else { return event }
        let location = event.locationInWindow
        // Convert to screen coordinates.
        let screenPoint = panel.convertToScreen(NSRect(origin: location, size: .zero)).origin
        // No text inputs exist during `.selecting`; skip full view-tree hitTest on 120 Hz mouse moves.
        let isOverTextInput = phase == .selecting ? false : PanelEventRouting.isOverTextInput(event)
        // 空的文字标注框允许双击完成，其余文本操作仍交给原生控件。
        if event.type == .leftMouseDown, event.clickCount >= 2,
           !isOverTextInput || textDraft != nil,
           handleAnnotatingDoubleClick(at: screenPoint) {
            return nil
        }
        guard !isOverTextInput else { return event }
        switch event.type {
        case .mouseMoved:
            pointerMoved(to: screenPoint)
        case .leftMouseDown:
            if isPickingColor {
                pointerDown(at: screenPoint)
                // Swallow so toolbar buttons don't also toggle the picker.
                return nil
            }
            pointerDown(at: screenPoint)
        case .leftMouseDragged:
            if isPickingColor { return nil }
            pointerDragged(to: screenPoint)
        case .leftMouseUp:
            if isPickingColor { return nil }
            pointerUp(at: screenPoint)
        case .scrollWheel:
            if phase == .selecting,
               dragSession == nil,
               !isPickingColor,
               !isOCRPresented,
               !isRestoringSnapshot {
                handleSelectingScrollWheel(event, at: screenPoint)
                return nil
            }
            return event
        default:
            break
        }
        return event
    }

    private func removeMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
    }

    private func tearDownSession() {
        SoundFeedbackManager.shared.setRecordingSuppressed(false)
        captureSessionID = UUID()
        let savePanel = activeSavePanel
        activeSavePanel = nil
        savePanel?.cancel(nil)
        imageRenderTask?.cancel()
        imageRenderTask = nil
        invalidateOCRCache()
        removeMonitors()
        recordOverlay.stop()
        recordOverlay.discardHistory()
        recordSession = nil
        cancelAutoZoomPrerender()
        pendingRecordingResult = nil
        dismissRecordPopover()
        keyHUDUnavailableHint = false
        recordPrepareTask?.cancel()
        recordPrepareTask = nil
        recordExportTask?.cancel()
        recordExportTask = nil
        hideRecordCountdownPanel()
        recordFramePanel?.orderOut(nil)
        recordFramePanel?.close()
        recordFramePanel = nil
        recordHUDPanel?.orderOut(nil)
        recordHUDPanel?.close()
        recordHUDPanel = nil
        recordHUDHostingView = nil
        recordCountdownValue = nil
        scrollingSession?.cancel()
        scrollingSession = nil
        clearPreScrollSnapshot()
        isLongImageSession = false
        scrollStripCount = 0
        scrollEstimatedHeight = 0
        scrollStatusHint = nil
        scrollComposePreviewImage = nil
        hideScrollPreviewPanel()
        panel?.close()
        panel = nil
        annotationToolbarFrame = .zero
        shouldOpenOCRAfterSelection = false
        snapshotRestoreID = UUID()
        isRestoringSnapshot = false
        screenImage = nil
        screenPreviewImage = nil
        baselineScreenImage = nil
        baselineScreenFrame = .zero
        baselineDisplayUUID = nil
        currentDisplayUUID = nil
        mosaicPreviewImage = nil
        windowCandidates = []
        windows = []
        spatialIndex.reset()
        axSessionContext = .empty
        selection = nil
        draftSelection = nil
        draftAnnotation = nil
        textDraft = nil
        hoverWindow = nil
        ScreenshotUIElementDetector.restoreAwakenedProcesses()
        resetUIElementRecognition()
        if hoverTarget != .none {
            hoverTarget = .none
        }
        isDraggingMove = false
        annotations = []
        undoStack = []
        redoStack = []
        isPickingColor = false
        pickedPreview = nil
        pickLoupePixels = []
        regionHistoryIndex = -1
        activeRegionEntryID = nil
        phase = .idle
        dragSession = nil
        activeCursorKind = nil
        NSCursor.arrow.set()
    }

    private func formattedTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

// MARK: - Recording chrome (separate windows; border/countdown are click-through)

struct RecordRegionFrameView: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .strokeBorder(
                PanelDesign.accent,
                lineWidth: 2.5
            )
            .background(Color.clear)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RecordCountdownView: View {
    let value: Int

    var body: some View {
        Text("\(value)")
            .font(.system(size: 72, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.55), radius: 8, x: 0, y: 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.clear)
    }
}

struct RecordSessionHUDView: View {
    @ObservedObject var controller: ScreenshotCaptureController
    @ObservedObject private var themeController = PanelThemeController.shared

    var body: some View {
        let _ = themeController.revision
        let total = max(controller.recordTotalDuration, 0.1)
        let elapsed = min(max(controller.recordElapsed, 0), total)
        let progress: CGFloat = {
            switch controller.phase {
            case .exporting:
                return 1
            case .recording:
                return CGFloat(min(max(elapsed / total, 0), 1))
            default:
                return 0
            }
        }()
        let label: String = {
            switch controller.phase {
            case .countdown:
                if let n = controller.recordCountdownValue {
                    return L("准备中 · \(n)", "Starting · \(n)")
                }
                return L("准备中…", "Starting…")
            case .exporting:
                // Export steps (auto zoom render, saving) report their progress here.
                if let message = controller.statusMessage, !message.isEmpty {
                    return message
                }
                return L("导出中…", "Exporting…")
            case .recording:
                let current = ScreenRecordSettings.formatClock(elapsed)
                let limit = ScreenRecordSettings.formatClock(total)
                return "\(current) / \(limit)"
            default:
                return L("录屏", "Record")
            }
        }()

        HStack(spacing: 10) {
            if controller.phase == .recording || controller.phase == .exporting {
                RecordProgressRing(progress: progress, tint: PanelDesign.danger)
            } else {
                Circle()
                    .fill(controller.phase == .countdown ? PanelDesign.warning : PanelDesign.danger)
                    .frame(width: 16, height: 16)
                    .opacity(controller.phase == .countdown ? 1 : 0.4)
            }
            Text(label)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(ScreenshotToolbarChrome.label)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if controller.phase == .recording {
                Button(L("停止", "Stop")) {
                    controller.stopRecordingEarly()
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PanelDesign.accentForeground)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(PanelDesign.accent))
                .buttonStyle(.plain)
                .help(L("提前结束并导出（空格）", "Stop and export early (Space)"))
            }
            Button {
                controller.cancelRecording(discard: true)
            } label: {
                Image(appSymbol: "xmark", pointSize: 10)
                    .foregroundStyle(ScreenshotToolbarChrome.labelMuted)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .help(L("取消（Esc）", "Cancel (Esc)"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            ZStack {
                RecordHUDWindowDragView()
                Capsule()
                    .fill(ScreenshotToolbarChrome.panelFill)
                    .allowsHitTesting(false)
            }
            .clipShape(Capsule())
        )
        .overlay(Capsule().strokeBorder(ScreenshotToolbarChrome.panelStroke, lineWidth: 1))
        .colorScheme(PanelTheme.preferredColorScheme)
        .tint(PanelDesign.accent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .background(KeyboardHandlingView(onKeyDown: controller.handleKey))
    }
}

private struct RecordProgressRing: View {
    var progress: CGFloat
    var tint: Color
    @ObservedObject private var themeController = PanelThemeController.shared

    var body: some View {
        let _ = themeController.revision
        ZStack {
            Circle()
                .stroke(ScreenshotToolbarChrome.trackIdle, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle()
                .fill(tint)
                .frame(width: 5, height: 5)
        }
        .frame(width: 16, height: 16)
        .accessibilityLabel(L("录制进度", "Recording progress"))
        .accessibilityValue("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
    }
}

struct ScrollingCaptureHUDView: View {
    @ObservedObject var controller: ScreenshotCaptureController
    @ObservedObject private var themeController = PanelThemeController.shared

    var body: some View {
        let _ = themeController.revision
        let isExporting = controller.phase == .exporting
        let heightPt = max(controller.scrollEstimatedHeight, 0)
        let label: String = {
            if isExporting {
                return L("正在拼接…", "Stitching…")
            }
            if controller.scrollStripCount <= 1 {
                return L("长截图 · 滚动内容", "Scroll Capture · Scroll")
            }
            return L("已捕获 \(controller.scrollStripCount) 段 · 约 \(heightPt)px", "\(controller.scrollStripCount) strips · ~\(heightPt)px")
        }()

        VStack(spacing: 4) {
            HStack(spacing: 10) {
                Image(appSymbol: "arrow.up.and.down", pointSize: 12)
                    .foregroundStyle(PanelDesign.accent)
                Text(label)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ScreenshotToolbarChrome.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if !isExporting {
                    Button(L("完成", "Done")) {
                        controller.finishScrollingCapture()
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PanelDesign.accentForeground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(PanelDesign.accent))
                    .buttonStyle(.plain)
                    .help(L("完成拼接（回车）", "Finish stitching (Return)"))
                }
                Button {
                    controller.cancelScrollingCapture()
                } label: {
                    Image(appSymbol: "xmark", pointSize: 10)
                        .foregroundStyle(ScreenshotToolbarChrome.labelMuted)
                        .padding(6)
                }
                .buttonStyle(.plain)
                .help(L("取消（Esc）", "Cancel (Esc)"))
            }
            if let hint = controller.scrollStatusHint, !isExporting {
                Text(hint)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(ScreenshotToolbarChrome.labelMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            Capsule().fill(ScreenshotToolbarChrome.panelFill)
        )
        .overlay(Capsule().strokeBorder(ScreenshotToolbarChrome.panelStroke, lineWidth: 1))
        .colorScheme(PanelTheme.preferredColorScheme)
        .tint(PanelDesign.accent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .background(KeyboardHandlingView(onKeyDown: controller.handleKey))
    }
}

/// Side panel: complete stitched thumbnail that grows and follows the newest bottom edge.
struct ScrollingCapturePreviewView: View {
    @ObservedObject var controller: ScreenshotCaptureController
    @ObservedObject private var themeController = PanelThemeController.shared
    private static let bottomAnchor = "scrolling-capture-preview-bottom"

    var body: some View {
        let _ = themeController.revision
        VStack(alignment: .leading, spacing: 8) {
            Text(L("拼接预览", "Stitch Preview"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(ScreenshotToolbarChrome.labelMuted)

            Group {
                if let compose = controller.scrollComposePreviewImage {
                    GeometryReader { geometry in
                        ScrollViewReader { proxy in
                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(spacing: 0) {
                                    Image(nsImage: compose)
                                        .resizable()
                                        .interpolation(.medium)
                                        .frame(
                                            width: geometry.size.width,
                                            height: previewHeight(
                                                image: compose,
                                                width: geometry.size.width
                                            )
                                        )

                                    Color.clear
                                        .frame(height: 1)
                                        .id(Self.bottomAnchor)
                                }
                            }
                            .onAppear {
                                proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                            }
                            .onChange(of: controller.scrollStripCount) {
                                proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ScreenshotToolbarChrome.isLight ? PanelDesign.bgHighlight : Color.black.opacity(0.35))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(ScreenshotToolbarChrome.chipFill)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(
                            Text(L("向下滚动以延伸", "Scroll down to extend"))
                                .font(.system(size: 10))
                                .foregroundStyle(ScreenshotToolbarChrome.labelMuted)
                                .multilineTextAlignment(.center)
                                .padding(8)
                        )
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ScreenshotToolbarChrome.panelFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ScreenshotToolbarChrome.panelStroke, lineWidth: 1)
        )
        .colorScheme(PanelTheme.preferredColorScheme)
    }

    private func previewHeight(image: NSImage, width: CGFloat) -> CGFloat {
        guard image.size.width > 0 else { return 1 }
        return max(1, width * image.size.height / image.size.width)
    }
}

struct RecordHUDDragHandle: View {
    @ObservedObject private var themeController = PanelThemeController.shared

    var body: some View {
        let _ = themeController.revision
        RecordHUDWindowDragView()
            .frame(width: 18, height: 28)
            .overlay(
                Image(appSymbol: "line.3.horizontal", pointSize: 11)
                    .foregroundStyle(ScreenshotToolbarChrome.labelMuted)
                    .allowsHitTesting(false)
            )
            .help(L("拖动面板", "Drag panel"))
            .accessibilityLabel(L("拖动录屏面板", "Drag recording panel"))
    }
}

struct RecordHUDWindowDragView: NSViewRepresentable {
    func makeNSView(context: Context) -> RecordHUDWindowDragNSView {
        RecordHUDWindowDragNSView()
    }

    func updateNSView(_ nsView: RecordHUDWindowDragNSView, context: Context) {}
}

@MainActor
final class RecordHUDWindowDragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { self }

    /// Explicit window drag so moving works even when background-drag is not honoured.
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

@MainActor
private final class RecordHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Overlay panel

@MainActor
final class ScreenshotOverlayPanel: NSPanel {
    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        setFrame(screen.frame, display: true)
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        alphaValue = 1
        appearance = PanelTheme.nsAppearance
        // Avoid system window animations that read as a flash/jitter on appear.
        disableSnapshotRestoration()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 文字标注输入框需要 ⌘X/C/V/A；截图面板与抽屉面板共用同一套编辑快捷键分发。
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) {
            return true
        }
        return performStandardEditKeyEquivalent(event)
    }

    override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval { 0 }

    func setContent<Content: View>(_ content: Content) {
        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        contentView = hosting
    }

    func show() {
        // Instant present — no fade.
        alphaValue = 1
        orderFrontRegardless()
        makeKey()
    }
}

#if PASTEPLUS_DEBUG_TOOLS
// MARK: - Self-Debug & Real L2 Self-Capture Demo Session

extension ScreenshotCaptureController {
    func debugWindowSnapshots() -> [(key: String, windowNumber: Int, level: Int, frame: NSRect)] {
        var list: [(key: String, windowNumber: Int, level: Int, frame: NSRect)] = []
        if let p = panel, p.isVisible {
            list.append(("screenshot-overlay", p.windowNumber, p.level.rawValue, p.frame))
        }
        if let p = recordSettingsPanel, p.isVisible {
            list.append(("record-settings", p.windowNumber, p.level.rawValue, p.frame))
        }
        if let p = recordHUDPanel, p.isVisible {
            list.append(("record-hud", p.windowNumber, p.level.rawValue, p.frame))
        }
        if let p = scrollPreviewPanel, p.isVisible {
            list.append(("scroll-preview", p.windowNumber, p.level.rawValue, p.frame))
        }
        return list
    }

    /// Launches the REAL `ScreenshotOverlayPanel` + `ScreenshotOverlayView` on `screen`
    /// over a clean deterministic Retina canvas so L2 `SCScreenshotManager` captures genuine
    /// PastePlus screenshot/annotation/record/OCR/long-capture UI without leaking user desktop windows.
    func startDemoSession(on screen: NSScreen, mode: String) async -> Bool {
        cancel()

        let scale = screen.backingScaleFactor
        let pixelW = Int((screen.frame.width * scale).rounded())
        let pixelH = Int((screen.frame.height * scale).rounded())
        guard let cgImage = Self.makeDemoCanvasCGImage(
            pixelWidth: pixelW,
            pixelHeight: pixelH,
            scale: scale,
            mode: mode
        ) else {
            return false
        }

        screenImage = cgImage
        baselineScreenImage = cgImage
        mosaicPreviewImage = nil
        captureSessionID = UUID()
        demoCaptureSessionID = captureSessionID
        screenFrame = screen.frame
        baselineScreenFrame = screen.frame
        baselineDisplayUUID = displayUUID(for: screen)
        currentDisplayUUID = baselineDisplayUUID
        toolSizeDisplayKey = Self.toolSizeDisplayKey(for: screen)
        screenPreviewImage = nsImage(from: cgImage, screenFrame: screen.frame)
        windowCandidates = []
        windows = []
        spatialIndex.reset()
        axSessionContext = .empty
        applySessionStyle(appState?.settings.screenshotStyle ?? .default)

        // Centered selection matching the demo document card drawn on the canvas.
        let selW = min(920.0, screen.frame.width - 260.0)
        let selH = min(540.0, screen.frame.height - 220.0)
        let selX = Double(screen.frame.minX) + (Double(screen.frame.width) - selW) / 2.0
        let selY = Double(screen.frame.minY) + (Double(screen.frame.height) - selH) / 2.0 + 26.0
        let demoSelection: ScreenshotRect
        if mode == "recordPopover" {
            let rw = min(740.0, screen.frame.width - 420.0)
            let rh = min(480.0, screen.frame.height - 240.0)
            demoSelection = ScreenshotRect(
                x: Double(screen.frame.minX) + 90.0,
                y: Double(screen.frame.minY) + (Double(screen.frame.height) - rh) / 2.0 + 20.0,
                width: rw,
                height: rh
            )
        } else if mode == "ocr" {
            let ow = min(660.0, screen.frame.width - 440.0)
            let oh = min(440.0, screen.frame.height - 240.0)
            demoSelection = ScreenshotRect(
                x: Double(screen.frame.minX) + 96.0,
                y: Double(screen.frame.minY) + (Double(screen.frame.height) - oh) / 2.0 + 24.0,
                width: ow,
                height: oh
            )
        } else if mode == "longCapture" {
            let lw = min(760.0, screen.frame.width - 360.0)
            let lh = min(580.0, screen.frame.height - 200.0)
            demoSelection = ScreenshotRect(
                x: Double(screen.frame.minX) + 110.0,
                y: Double(screen.frame.minY) + (Double(screen.frame.height) - lh) / 2.0 + 24.0,
                width: lw,
                height: lh
            )
        } else {
            demoSelection = ScreenshotRect(x: selX, y: selY, width: selW, height: selH)
        }

        selection = demoSelection
        phase = .annotating
        annotations = []
        selectedAnnotationID = nil
        isPickingColor = false
        pickedPreview = nil
        pickLoupePixels = []
        isOCRPresented = false
        ocrState = .idle
        ocrResult = nil
        translationState = .idle
        translationResult = nil

        let overlay = ScreenshotOverlayPanel(screen: screen)
        self.panel = overlay
        overlay.setContent(
            ScreenshotOverlayView(
                controller: self,
                previewImage: screenPreviewImage ?? nsImage(from: cgImage, screenFrame: screen.frame)
            )
        )
        overlay.show()

        switch mode {
        case "annotate":
            liveCornerRadius = 14
            liveShadowEnabled = true
            liveContentPadding = 20
            annotationTool = .arrow
            arrowCurved = true
            numberedTextEnabled = true
            annotations = [
                ScreenshotAnnotation(
                    kind: .rectangle,
                    startX: 0.06, startY: 0.21, endX: 0.35, endY: 0.44,
                    lineWidthNormalized: 0.009,
                    color: ScreenshotAnnotationColor.presets[0],
                    sequenceNumber: 1,
                    cornerRadiusNormalized: 0.025
                ),
                ScreenshotAnnotation(
                    kind: .arrow,
                    startX: 0.37, startY: 0.32, endX: 0.54, endY: 0.45,
                    lineWidthNormalized: 0.011,
                    color: ScreenshotAnnotationColor.presets[1],
                    sequenceNumber: 2,
                    curvature: -0.22
                ),
                ScreenshotAnnotation(
                    kind: .text,
                    startX: 0.56, startY: 0.43, endX: 0.56, endY: 0.43,
                    lineWidthNormalized: 0.042,
                    text: L("弧度箭头与共享序号", "Curved arrow & step numbering"),
                    color: ScreenshotAnnotationColor.presets[0],
                    sequenceNumber: 3
                ),
                ScreenshotAnnotation(
                    kind: .line,
                    startX: 0.08, startY: 0.72, endX: 0.44, endY: 0.72,
                    lineWidthNormalized: 0.009,
                    color: ScreenshotAnnotationColor.presets[1],
                    lineStyle: .dashed
                ),
                ScreenshotAnnotation(
                    kind: .line,
                    startX: 0.53, startY: 0.78, endX: 0.87, endY: 0.78,
                    lineWidthNormalized: 0.009,
                    color: ScreenshotAnnotationColor.presets[3],
                    lineStyle: .wavy
                )
            ]

        case "recordPopover":
            openRecordPopover()

        case "ocr":
            toggleOCR()
            // Wait up to 2.5s for real Apple VisionKit OCR to finish on the English demo card.
            for _ in 0..<25 {
                if ocrState == .ready || ocrState == .empty { break }
                if case .failed = ocrState { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if ocrResult != nil {
                let reqID = UUID()
                let isEnglish = AppLocalization.isEnglish
                let enText = "PastePlus for macOS\nInstant clipboard history, pixel-accurate annotation, and smart screen recording built natively with SwiftUI.\nZero cloud sync required — all history stays locally on your Mac."
                let zhText = "PastePlus macOS 版\n使用 SwiftUI 原生打造的即时剪贴板历史、像素级截图标注与智能区域录屏工具。\n无需云端同步——所有历史记录均安全保存在你的 Mac 本地。"
                let pair: ScreenshotTranslationPair = isEnglish
                    ? .simplifiedChineseToEnglish
                    : .englishToSimplifiedChinese
                translationResult = ScreenshotTranslationResult(
                    requestID: reqID,
                    sourceText: isEnglish ? zhText : enText,
                    translatedText: isEnglish ? enText : zhText,
                    scope: .fullTranscript,
                    pair: pair,
                    segments: []
                )
                translationState = .ready(.fullTranscript)
            }

        case "colorPicker":
            isPickingColor = true
            let samplePoint = CGPoint(
                x: demoSelection.x + demoSelection.width * 0.24,
                y: demoSelection.y + demoSelection.height * 0.22
            )
            pickPointerLocation = samplePoint
            let sampled = PickedColor(r: 99, g: 102, b: 241)
            pickedPreview = sampled
            pickedFormat = .hex
            let count = pickLoupeSide * pickLoupeSide
            pickLoupePixels = Array(repeating: sampled, count: count)

        case "longCapture":
            phase = .scrollingCapture
            scrollStripCount = 5
            scrollEstimatedHeight = 3240
            scrollStatusHint = L("向下缓慢滚动内容，完成后按回车或点「完成」", "Scroll down slowly; press Enter or click Done when finished")
            scrollComposePreviewImage = Self.makeDemoLongStitchedPreview()
            showScrollingHUDPanel()
            showScrollPreviewPanel(selection: demoSelection)
            let aboveOverlay = NSWindow.Level(rawValue: overlay.level.rawValue + 2)
            recordHUDPanel?.level = aboveOverlay
            recordHUDPanel?.orderFrontRegardless()
            scrollPreviewPanel?.level = aboveOverlay
            scrollPreviewPanel?.orderFrontRegardless()

        default:
            break
        }

        return true
    }

    private static func makeDemoCanvasCGImage(
        pixelWidth: Int,
        pixelHeight: Int,
        scale: CGFloat,
        mode: String
    ) -> CGImage? {
        let ptW = CGFloat(pixelWidth) / max(1, scale)
        let ptH = CGFloat(pixelHeight) / max(1, scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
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
        rep.size = NSSize(width: ptW, height: ptH)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = ctx

        // Soft desktop wallpaper backdrop (no fake macOS menu bar).
        let bg = NSGradient(colors: [
            NSColor(red: 0.89, green: 0.93, blue: 0.99, alpha: 1),
            NSColor(red: 0.95, green: 0.93, blue: 0.98, alpha: 1),
            NSColor(red: 0.97, green: 0.95, blue: 0.95, alpha: 1)
        ])
        bg?.draw(in: NSRect(x: 0, y: 0, width: ptW, height: ptH), angle: -25)

        // Centered clean document card inside the selection area.
        let cardW: CGFloat = mode == "ocr" ? min(640, ptW - 460) : (mode == "recordPopover" ? min(720, ptW - 440) : min(900, ptW - 280))
        let cardH: CGFloat = mode == "ocr" ? min(420, ptH - 260) : (mode == "longCapture" ? min(560, ptH - 220) : min(520, ptH - 240))
        let cardX: CGFloat = (mode == "ocr" || mode == "recordPopover" || mode == "longCapture") ? 104 : (ptW - cardW) / 2
        let cardY: CGFloat = (ptH - cardH) / 2 + 24
        let cardRect = NSRect(x: cardX, y: cardY, width: cardW, height: cardH)

        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 16, yRadius: 16)
        NSColor.white.setFill()
        cardPath.fill()
        NSColor(white: 0.88, alpha: 1).setStroke()
        cardPath.lineWidth = 1
        cardPath.stroke()

        let isEnglish = AppLocalization.isEnglish
        if mode == "ocr" {
            let banner = NSRect(x: cardRect.minX + 36, y: cardRect.maxY - 104, width: cardRect.width - 72, height: 64)
            NSColor(red: 0.39, green: 0.40, blue: 0.95, alpha: 1).setFill()
            NSBezierPath(roundedRect: banner, xRadius: 12, yRadius: 12).fill()
            let bannerTitle = isEnglish ? "PastePlus macOS 版" : "PastePlus for macOS"
            (bannerTitle as NSString).draw(
                at: NSPoint(x: banner.minX + 24, y: banner.minY + 18),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 24, weight: .bold),
                    .foregroundColor: NSColor.white
                ]
            )
            let body = isEnglish
                ? "使用 SwiftUI 原生打造的即时剪贴板历史、像素级截图标注与智能区域录屏工具。\n\n无需云端同步——所有历史记录均安全保存在你的 Mac 本地。"
                : "Instant clipboard history, pixel-accurate annotation, and smart screen recording built natively with SwiftUI.\n\nZero cloud sync required — all history stays locally on your Mac."
            (body as NSString).draw(
                in: NSRect(x: cardRect.minX + 36, y: cardRect.minY + 110, width: cardRect.width - 72, height: 180),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 18, weight: .medium),
                    .foregroundColor: NSColor(white: 0.16, alpha: 1)
                ]
            )
            // Color swatch pills for eyedropper demonstration.
            let pill1 = NSRect(x: cardRect.minX + 36, y: cardRect.minY + 42, width: 156, height: 42)
            NSColor(red: 0.39, green: 0.40, blue: 0.95, alpha: 1).setFill()
            NSBezierPath(roundedRect: pill1, xRadius: 10, yRadius: 10).fill()
            ("#6366F1" as NSString).draw(at: NSPoint(x: pill1.minX + 34, y: pill1.minY + 11), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white])

            let pill2 = NSRect(x: pill1.maxX + 18, y: cardRect.minY + 42, width: 156, height: 42)
            NSColor(red: 0.06, green: 0.72, blue: 0.51, alpha: 1).setFill()
            NSBezierPath(roundedRect: pill2, xRadius: 10, yRadius: 10).fill()
            ("#10B981" as NSString).draw(at: NSPoint(x: pill2.minX + 34, y: pill2.minY + 11), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white])
        } else {
            // Clean product dashboard / release note card for annotate, recordPopover, and longCapture.
            let heading = isEnglish ? "Release Dashboard · PastePlus" : "产品发布看板 · PastePlus"
            (heading as NSString).draw(
                at: NSPoint(x: cardRect.minX + 36, y: cardRect.maxY - 64),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 22, weight: .bold),
                    .foregroundColor: NSColor(white: 0.12, alpha: 1)
                ]
            )
            let kpis = isEnglish
                ? [("Record Types", "Text / Img / File"), ("Built-in Themes", "6 Themes"), ("Storage", "100% Local")]
                : [("剪贴板类型", "文本 / 图 / 文件"), ("本地主题", "6 套可选"), ("数据存储", "100% 本地")]
            let boxW = (cardRect.width - 72 - 32) / 3
            for (i, kpi) in kpis.enumerated() {
                let bx = cardRect.minX + 36 + CGFloat(i) * (boxW + 16)
                let box = NSRect(x: bx, y: cardRect.maxY - 178, width: boxW, height: 92)
                NSColor(white: 0.97, alpha: 1).setFill()
                NSBezierPath(roundedRect: box, xRadius: 12, yRadius: 12).fill()
                (kpi.0 as NSString).draw(at: NSPoint(x: box.minX + 16, y: box.maxY - 30), withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor(white: 0.46, alpha: 1)])
                (kpi.1 as NSString).draw(at: NSPoint(x: box.minX + 16, y: box.minY + 18), withAttributes: [.font: NSFont.systemFont(ofSize: 19, weight: .bold), .foregroundColor: NSColor(red: 0.39, green: 0.40, blue: 0.95, alpha: 1)])
            }
            // Bar chart on bottom-left.
            let bars: [CGFloat] = [70, 110, 92, 136, 154, 120, 170]
            for (i, h) in bars.enumerated() {
                let bx = cardRect.minX + 44 + CGFloat(i) * 44
                let r = NSRect(x: bx, y: cardRect.minY + 46, width: 30, height: h)
                NSColor(red: 0.45, green: 0.47, blue: 0.95, alpha: 0.85).setFill()
                NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            }
            // Checklist on bottom-right.
            let items = isEnglish
                ? [
                    "Check rounded corners, padding & shadow",
                    "Verify curved arrows & step numbering",
                    "Inspect dashed & wavy strokes on Retina",
                    "Confirm all exports & history stay local"
                ]
                : [
                    "核对截图圆角与外边距阴影效果",
                    "验证弧度箭头与共享序号顺延",
                    "检查虚线与波浪线在 Retina 屏清晰度",
                    "确认所有导出与历史均保留在本地"
                ]
            for (i, item) in items.enumerated() {
                let iy = cardRect.minY + 188 - CGFloat(i) * 40
                ("• \(item)" as NSString).draw(
                    at: NSPoint(x: cardRect.midX + 16, y: iy),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .regular), .foregroundColor: NSColor(white: 0.25, alpha: 1)]
                )
            }
        }

        return rep.cgImage
    }

    private static func makeDemoLongStitchedPreview() -> NSImage {
        let size = NSSize(width: 320, height: 960)
        let img = NSImage(size: size)
        img.lockFocus()
        defer { img.unlockFocus() }
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let sections = AppLocalization.isEnglish
            ? ["01 Setup & Permissions", "02 Clipboard History", "03 Folders & Collecting", "04 Annotate & Styles", "05 Long Capture Stitch"]
            : ["01 安装与授权", "02 剪贴板历史", "03 收藏夹与收集", "04 截图与标注", "05 长截图拼接"]
        for (i, title) in sections.enumerated() {
            let y = size.height - CGFloat(i + 1) * 182
            let card = NSRect(x: 16, y: y + 12, width: size.width - 32, height: 158)
            NSColor(white: 0.96, alpha: 1).setFill()
            NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10).fill()
            (title as NSString).draw(
                at: NSPoint(x: 28, y: card.maxY - 34),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor(white: 0.15, alpha: 1)]
            )
            for row in 0..<3 {
                let line = NSRect(x: 28, y: card.maxY - CGFloat(66 + row * 24), width: card.width - 36 - CGFloat(row * 24), height: 10)
                NSColor(white: 0.86, alpha: 1).setFill()
                NSBezierPath(roundedRect: line, xRadius: 4, yRadius: 4).fill()
            }
        }
        return img
    }
}
#endif
