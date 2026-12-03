import AppKit
import PastePlusCore
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Live region capture for long screenshots: SCStream frames → trusted non-overlapping strips.
@MainActor
final class ScrollingCaptureSession: NSObject, SCStreamOutput, SCStreamDelegate {
    enum SessionError: LocalizedError {
        case noDisplay
        case streamStartFailed(String)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .noDisplay: return L("无法定位用于长截图的显示器。", "Could not locate display for scrolling capture.")
            case let .streamStartFailed(message): return message
            case .cancelled: return L("长截图已取消", "Scrolling capture cancelled")
            }
        }
    }

    private(set) var isRunning = false
    private(set) var stripCount = 0
    /// Estimated stitched height in pixels (viewport + appended deltas, approximate).
    private(set) var estimatedOutputHeight = 0
    var hasUnresolvedGap: Bool {
        buffer.lock.lock()
        defer { buffer.lock.unlock() }
        return buffer.coverageGapActive
    }

    private var stream: SCStream?
    private var selection: ScreenshotRect = ScreenshotRect(x: 0, y: 0, width: 1, height: 1)
    private var screenFrame: CGRect = .zero
    private var captureWidth = 2
    private var captureHeight = 2

    private let sampleQueue = DispatchQueue(label: "local.pasteplus.scrollingcapture.sample")

    private final class FrameBuffer: @unchecked Sendable {
        let lock = NSLock()
        var running = false
        var streamID: ObjectIdentifier?
        var captureWidth = 2
        var captureHeight = 2
        var minInterval: TimeInterval = 0.1
        var lastSampleTime: TimeInterval = -1
        /// Registration image for the last frame that extended the output without a gap.
        var trustedRegistration: ScrollingCapturePixelBuffer?
        var stripCount = 0
        var estimatedHeight = 0
        var maxStrips = ScrollingCapturePolicy.maxStrips
        var maxHeight = ScrollingCapturePolicy.maxOutputHeight
        /// First viewport followed by trusted, non-overlapping content strips.
        var trustedParts: [ScrollingCapturePixelBuffer] = []
        var didEvaluateFixedFooter = false
        var fixedBottomRows = 0
        var footerPart: ScrollingCapturePixelBuffer?
        /// Small running body used only by the side preview; fixed footer is held separately.
        var previewCanvas: ScrollingCapturePixelBuffer?
        var previewFooter: ScrollingCapturePixelBuffer?
        var reachedLimit = false
        var truncated = false
        var coverageGapActive = false
    }

    private let buffer = FrameBuffer()
    private var onStrip: ((Int, Int, ScrollingCapturePixelBuffer?) -> Void)?
    private var onCoverageGapChanged: ((_ hasGap: Bool) -> Void)?
    private var onLimit: (() -> Void)?
    private var onFailure: ((Error) -> Void)?
    private var sessionID = UUID()

    /// Start capturing the selection. Progress callbacks hop to MainActor.
    func start(
        selection: ScreenshotRect,
        screenFrame: CGRect,
        displayID: CGDirectDisplayID,
        onStrip: @escaping (
            _ stripCount: Int,
            _ estimatedHeight: Int,
            _ composeCanvas: ScrollingCapturePixelBuffer?
        ) -> Void,
        onCoverageGapChanged: @escaping (_ hasGap: Bool) -> Void,
        onLimit: @escaping () -> Void,
        onFailure: @escaping (Error) -> Void
    ) async throws {
        if isRunning {
            _ = await stop(export: false)
        }

        self.selection = selection.standardized
        self.screenFrame = screenFrame
        self.onStrip = onStrip
        self.onCoverageGapChanged = onCoverageGapChanged
        self.onLimit = onLimit
        self.onFailure = onFailure
        sessionID = UUID()
        isRunning = true
        stripCount = 0
        estimatedOutputHeight = 0

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
        } catch {
            isRunning = false
            throw SessionError.streamStartFailed(error.localizedDescription)
        }

        guard let display = content.displays.first(where: { $0.displayID == displayID })
                ?? content.displays.first else {
            isRunning = false
            throw SessionError.noDisplay
        }

        let selfBID = Bundle.main.bundleIdentifier
        let excluded = content.applications.filter { $0.bundleIdentifier == selfBID }
        let filter = SCContentFilter(
            display: display,
            excludingApplications: excluded,
            exceptingWindows: []
        )

        let src = ScreenCaptureGeometry.sourceRect(
            selection: self.selection,
            screenFrame: (
                minX: Double(screenFrame.minX),
                minY: Double(screenFrame.minY),
                width: Double(screenFrame.width),
                height: Double(screenFrame.height)
            )
        )
        let scale = displayDisplayScale(displayID: displayID)
        let pixelW = max(2, Int((src.width * scale).rounded()) & ~1)
        let pixelH = max(2, Int((src.height * scale).rounded()) & ~1)
        captureWidth = pixelW
        captureHeight = pixelH

        armBuffer(captureWidth: pixelW, captureHeight: pixelH)

        let config = SCStreamConfiguration()
        config.width = pixelW
        config.height = pixelH
        config.minimumFrameInterval = CMTime(
            value: 1,
            timescale: CMTimeScale(max(ScrollingCapturePolicy.targetFPS, 1))
        )
        config.queueDepth = 6
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.sourceRect = CGRect(x: src.x, y: src.y, width: max(1, src.width), height: max(1, src.height))
        if #available(macOS 14.0, *) {
            config.captureResolution = .best
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            self.stream = stream
            setStreamID(ObjectIdentifier(stream))
            try await stream.startCapture()
        } catch {
            self.stream = nil
            isRunning = false
            disarmBuffer()
            throw SessionError.streamStartFailed(error.localizedDescription)
        }
    }

    /// Stop the stream and assemble the trusted, already-aligned strips exactly once.
    func stop(export: Bool) async -> ScrollingCaptureStitchResult? {
        let snapshot = snapshotAndStop(export: export)

        if let stream {
            self.stream = nil
            try? await stream.stopCapture()
        }
        disarmBuffer()
        isRunning = false
        onStrip = nil
        onCoverageGapChanged = nil
        onLimit = nil
        onFailure = nil
        guard export, !snapshot.parts.isEmpty else { return nil }

        let assembled = await Task.detached(priority: .userInitiated) {
            try? ScrollingCaptureStitcher.assembleTrustedParts(snapshot.parts)
        }.value
        guard var assembled else { return nil }
        assembled.truncated = assembled.truncated || snapshot.truncated
        assembled.stripCountUsed = snapshot.stripCount
        return assembled
    }

    func cancel() {
        Task { @MainActor in
            _ = await stop(export: false)
        }
    }

    // MARK: - SCStreamOutput

    nonisolated func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen,
              CMSampleBufferIsValid(sampleBuffer),
              let imageBuffer = sampleBuffer.imageBuffer else {
            return
        }
        acceptPixelBuffer(imageBuffer, streamID: ObjectIdentifier(stream))
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let stoppedID = ObjectIdentifier(stream)
        Task { @MainActor in
            guard self.stream.map(ObjectIdentifier.init) == stoppedID, self.isRunning else { return }
            self.stream = nil
            self.onFailure?(SessionError.streamStartFailed(error.localizedDescription))
        }
    }

    // MARK: - Private

    nonisolated private func acceptPixelBuffer(_ pixelBuffer: CVPixelBuffer, streamID: ObjectIdentifier) {
        let now = ProcessInfo.processInfo.systemUptime
        buffer.lock.lock()
        let running = buffer.running
        let expected = buffer.streamID
        let minInterval = buffer.minInterval
        let lastSample = buffer.lastSampleTime
        let captureW = buffer.captureWidth
        let captureH = buffer.captureHeight
        buffer.lock.unlock()

        guard running, expected == streamID else { return }
        if lastSample >= 0, now - lastSample < minInterval * 0.75 {
            return
        }

        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetWidth(pixelBuffer) == captureW,
              CVPixelBufferGetHeight(pixelBuffer) == captureH,
              let registration = Self.makeRegistrationBuffer(from: pixelBuffer) else {
            return
        }

        var fullCandidate: ScrollingCapturePixelBuffer?
        func loadFullCandidate() -> ScrollingCapturePixelBuffer? {
            if let fullCandidate { return fullCandidate }
            guard let rgba = Self.makeRGBA(from: pixelBuffer) else { return nil }
            let candidate = ScrollingCapturePixelBuffer(width: captureW, height: captureH, rgba: rgba)
            fullCandidate = candidate
            return candidate
        }

        buffer.lock.lock()
        guard buffer.running, buffer.streamID == streamID else {
            buffer.lock.unlock()
            return
        }
        buffer.lastSampleTime = now

        var progress: (
            count: Int,
            height: Int,
            preview: ScrollingCapturePixelBuffer?
        )?
        var coverageGapChange: Bool?
        var shouldLimit = false

        // First strip: accept immediately.
        if buffer.trustedRegistration == nil {
            guard let candidate = loadFullCandidate() else {
                buffer.lock.unlock()
                return
            }
            buffer.trustedRegistration = registration
            buffer.trustedParts = [candidate]
            buffer.previewCanvas = ScrollingCaptureOverlap.downsample(
                candidate,
                targetWidth: ScrollingCapturePolicy.featureDownsampleWidth
            )
            buffer.stripCount = 1
            buffer.estimatedHeight = captureH
            progress = (1, captureH, buffer.previewCanvas)
        } else if let trusted = buffer.trustedRegistration {
            let alignment = ScrollingCaptureVisionAligner.alignment(
                previous: trusted,
                next: registration
            ) ?? ScrollingCaptureOverlap.pairwiseAlignment(previous: trusted, next: registration)

            switch alignment {
            case let .extendDown(novelRows):
                guard let candidate = loadFullCandidate() else {
                    buffer.lock.unlock()
                    return
                }
                let applied = commitDown(
                    candidate: candidate,
                    previousRegistration: trusted,
                    registration: registration,
                    novelRows: novelRows
                )
                shouldLimit = applied.shouldLimit
                if applied.kept {
                    progress = (
                        buffer.stripCount,
                        buffer.estimatedHeight,
                        composePreview()
                    )
                }
                if applied.hasCoverageGap, !buffer.coverageGapActive {
                    buffer.coverageGapActive = true
                    coverageGapChange = true
                } else if !applied.hasCoverageGap, buffer.coverageGapActive {
                    buffer.coverageGapActive = false
                    coverageGapChange = false
                }

            case .identical, .contained:
                // Keep the trusted anchor. Small per-frame movement then accumulates until it is
                // large enough to append, instead of silently dropping a few rows every frame.
                if buffer.coverageGapActive {
                    buffer.coverageGapActive = false
                    coverageGapChange = false
                }

            case .extendUp:
                // Downward capture only. Rewinding is allowed for gap recovery, but it must never
                // prepend content or move the trusted anchor away from the output tail.
                break

            case .unmatched:
                // Never advance the trusted anchor across an unobserved gap. Once the user rewinds
                // into the trusted overlap, a contained/identical match clears this state.
                if !buffer.coverageGapActive {
                    buffer.coverageGapActive = true
                    coverageGapChange = true
                }
            }
        }

        let count = buffer.stripCount
        let height = buffer.estimatedHeight
        buffer.lock.unlock()

        Task { @MainActor in
            self.stripCount = count
            self.estimatedOutputHeight = height
            if let progress {
                self.onStrip?(progress.count, progress.height, progress.preview)
            }
            if let coverageGapChange {
                self.onCoverageGapChanged?(coverageGapChange)
            }
            if shouldLimit {
                self.onLimit?()
            }
        }
    }

    private struct CommitResult {
        var kept: Bool
        var shouldLimit: Bool
        var hasCoverageGap: Bool
    }

    /// Must be called with `buffer.lock` held.
    nonisolated private func commitDown(
        candidate: ScrollingCapturePixelBuffer,
        previousRegistration: ScrollingCapturePixelBuffer,
        registration: ScrollingCapturePixelBuffer,
        novelRows: Int
    ) -> CommitResult {
        let remaining = buffer.maxHeight - buffer.estimatedHeight
        guard remaining > 0 else {
            buffer.reachedLimit = true
            buffer.truncated = true
            return CommitResult(
                kept: false,
                shouldLimit: true,
                hasCoverageGap: false
            )
        }

        if !buffer.didEvaluateFixedFooter {
            buffer.didEvaluateFixedFooter = true
            let fixedRows = ScrollingCaptureDiff.stationaryBottomRowCount(
                previousRegistration,
                registration
            )
            if fixedRows > 0,
               fixedRows < candidate.height,
               let first = buffer.trustedParts.first {
                buffer.fixedBottomRows = fixedRows
                buffer.trustedParts[0] = ScrollingCaptureStitcher.extractTopRows(
                    first,
                    rowCount: first.height - fixedRows
                )
                buffer.footerPart = ScrollingCaptureStitcher.extractBottomRows(
                    candidate,
                    rowCount: fixedRows
                )
                buffer.previewCanvas = ScrollingCaptureOverlap.downsample(
                    buffer.trustedParts[0],
                    targetWidth: ScrollingCapturePolicy.featureDownsampleWidth
                )
                if let footerPart = buffer.footerPart {
                    buffer.previewFooter = ScrollingCaptureOverlap.downsample(
                        footerPart,
                        targetWidth: ScrollingCapturePolicy.featureDownsampleWidth
                    )
                }
            }
        } else if buffer.fixedBottomRows > 0 {
            buffer.footerPart = ScrollingCaptureStitcher.extractBottomRows(
                candidate,
                rowCount: buffer.fixedBottomRows
            )
            if let footerPart = buffer.footerPart {
                buffer.previewFooter = ScrollingCaptureOverlap.downsample(
                    footerPart,
                    targetWidth: ScrollingCapturePolicy.featureDownsampleWidth
                )
            }
        }

        let contentEnd = candidate.height - buffer.fixedBottomRows
        guard novelRows <= contentEnd else {
            return CommitResult(
                kept: false,
                shouldLimit: false,
                hasCoverageGap: true
            )
        }
        let rows = min(novelRows, contentEnd, remaining)
        guard rows > 0 else {
            return CommitResult(
                kept: false,
                shouldLimit: false,
                hasCoverageGap: false
            )
        }

        let piece = ScrollingCaptureStitcher.extractRows(
            candidate,
            startRow: contentEnd - rows,
            rowCount: rows
        )
        buffer.trustedRegistration = registration
        buffer.trustedParts.append(piece)
        buffer.stripCount += 1
        buffer.estimatedHeight += rows

        let previewPiece = ScrollingCaptureOverlap.downsample(
            piece,
            targetWidth: ScrollingCapturePolicy.featureDownsampleWidth
        )
        if let previewCanvas = buffer.previewCanvas {
            buffer.previewCanvas = ScrollingCaptureStitcher.concatenateVertical(
                previewCanvas,
                previewPiece,
                feather: false
            )
        } else {
            buffer.previewCanvas = previewPiece
        }

        let hitStrip = buffer.stripCount >= buffer.maxStrips
        let hitHeight = buffer.estimatedHeight >= buffer.maxHeight
        let shouldLimit = !buffer.reachedLimit && (hitStrip || hitHeight)
        if shouldLimit {
            buffer.reachedLimit = true
            buffer.truncated = novelRows > rows || hitStrip
        }
        return CommitResult(
            kept: true,
            shouldLimit: shouldLimit,
            hasCoverageGap: false
        )
    }

    nonisolated private func armBuffer(captureWidth: Int, captureHeight: Int) {
        buffer.lock.lock()
        buffer.running = true
        buffer.captureWidth = captureWidth
        buffer.captureHeight = captureHeight
        buffer.minInterval = 1.0 / Double(max(ScrollingCapturePolicy.targetFPS, 1))
        buffer.lastSampleTime = -1
        buffer.trustedRegistration = nil
        buffer.stripCount = 0
        buffer.estimatedHeight = 0
        buffer.trustedParts = []
        buffer.didEvaluateFixedFooter = false
        buffer.fixedBottomRows = 0
        buffer.footerPart = nil
        buffer.previewCanvas = nil
        buffer.previewFooter = nil
        buffer.reachedLimit = false
        buffer.truncated = false
        buffer.coverageGapActive = false
        buffer.maxStrips = ScrollingCapturePolicy.maxStrips
        buffer.maxHeight = ScrollingCapturePolicy.maxOutputHeight
        buffer.streamID = nil
        buffer.lock.unlock()
    }

    nonisolated private func setStreamID(_ id: ObjectIdentifier) {
        buffer.lock.lock()
        buffer.streamID = id
        buffer.lock.unlock()
    }

    private struct CaptureSnapshot: Sendable {
        var parts: [ScrollingCapturePixelBuffer]
        var stripCount: Int
        var truncated: Bool
    }

    nonisolated private func snapshotAndStop(export: Bool) -> CaptureSnapshot {
        buffer.lock.lock()
        var parts = export ? buffer.trustedParts : []
        if export, let footerPart = buffer.footerPart {
            parts.append(footerPart)
        }
        let snapshot = CaptureSnapshot(
            parts: parts,
            stripCount: buffer.stripCount,
            truncated: buffer.truncated
        )
        buffer.running = false
        buffer.lock.unlock()
        return snapshot
    }

    /// Must be called with `buffer.lock` held.
    nonisolated private func composePreview() -> ScrollingCapturePixelBuffer? {
        guard let previewCanvas = buffer.previewCanvas else { return buffer.previewFooter }
        guard let previewFooter = buffer.previewFooter else { return previewCanvas }
        return ScrollingCaptureStitcher.concatenateVertical(
            previewCanvas,
            previewFooter,
            feather: false
        )
    }

    nonisolated private func disarmBuffer() {
        buffer.lock.lock()
        buffer.running = false
        buffer.streamID = nil
        buffer.lock.unlock()
    }

    private func displayDisplayScale(displayID: CGDirectDisplayID) -> Double {
        if let screen = NSScreen.screens.first(where: {
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            return ($0.deviceDescription[key] as? CGDirectDisplayID) == displayID
        }) {
            return Double(screen.backingScaleFactor)
        }
        return 2
    }

    /// Build a narrow registration image while preserving every vertical row. This keeps motion
    /// estimates pixel-accurate without converting a full-resolution frame unless it is accepted.
    nonisolated private static func makeRegistrationBuffer(
        from pixelBuffer: CVPixelBuffer
    ) -> ScrollingCapturePixelBuffer? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let sourceWidth = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let sourceBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let width = min(sourceWidth, ScrollingCapturePolicy.featureDownsampleWidth)
        guard width > 0,
              height > 0,
              let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let row = base.advanced(by: y * sourceBytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let sourceX = min(sourceWidth - 1, x * sourceWidth / width)
                let source = sourceX * 4
                let destination = (y * width + x) * 4
                rgba[destination] = row[source + 2]
                rgba[destination + 1] = row[source + 1]
                rgba[destination + 2] = row[source]
                rgba[destination + 3] = row[source + 3]
            }
        }
        return ScrollingCapturePixelBuffer(width: width, height: height, rgba: rgba)
    }

    nonisolated private static func makeRGBA(from pixelBuffer: CVPixelBuffer) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }

        // BGRA (little-endian 32PremultipliedFirst) → RGBA
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let s = x * 4
                let d = (y * width + x) * 4
                let b = row[s]
                let g = row[s + 1]
                let r = row[s + 2]
                let a = row[s + 3]
                rgba[d] = r
                rgba[d + 1] = g
                rgba[d + 2] = b
                rgba[d + 3] = a
            }
        }
        return rgba
    }
}

// MARK: - CGImage bridge

enum ScrollingCaptureImageBridge {
    static func cgImage(from buffer: ScrollingCapturePixelBuffer) -> CGImage? {
        let bytesPerRow = buffer.width * 4
        let data = buffer.rgba
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(
            width: buffer.width,
            height: buffer.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    static func pixelBuffer(from image: CGImage) -> ScrollingCapturePixelBuffer? {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var data = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ScrollingCapturePixelBuffer(width: width, height: height, rgba: data)
    }
}
