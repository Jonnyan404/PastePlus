import AppKit
import AVFoundation
import PastePlusCore
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

enum ScreenRecordSessionState: Sendable {
    case idle
    case preparing
    case countdown
    case recording
    case stopping
    case exporting
    case finished
    case failed
    case cancelled
}

/// Captures a screen region via ScreenCaptureKit for a fixed duration.
/// MP4 is encoded live and GIF source frames are spooled to disk with bounded backpressure.
@MainActor
final class ScreenRecordSession: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Result: Sendable {
        /// Finished temp MP4 written by the live encoder (may be nil if no frames).
        var mp4TempURL: URL?
        /// Disk-backed source frames for GIF only.
        var gifSpool: ScreenRecordFrameSpoolResult?
        /// Cursor / input timing (same clock as the video).
        var telemetry: ScreenRecordTelemetry?
        /// Present when auto zoom should post-process this MP4 (overlays were not burned in).
        var autoZoom: ScreenRecordAutoZoomSource?
    }

    enum SessionError: LocalizedError {
        case noDisplay
        case streamStartFailed(String)
        case noFrames
        case streamEndedEarly(String, recoveryPath: String)

        var errorDescription: String? {
            switch self {
            case .noDisplay: return L("无法定位用于录制的显示器。", "Could not locate display for recording.")
            case let .streamStartFailed(message): return message
            case .noFrames: return L("录制未捕获到画面。", "No frames were captured during recording.")
            case let .streamEndedEarly(message, recoveryPath):
                return L("录屏流提前中断：\(message)。临时文件已保留在 \(recoveryPath)", "Recording stream ended early: \(message). Temporary file kept at \(recoveryPath)")
            }
        }
    }

    private(set) var elapsed: TimeInterval = 0
    private(set) var remaining: TimeInterval = 0
    private(set) var isRunning = false
    private(set) var state: ScreenRecordSessionState = .idle

    private var stream: SCStream?
    private var settings: ScreenRecordSettings = .default
    private var selection: ScreenshotRect = ScreenshotRect(x: 0, y: 0, width: 1, height: 1)
    private var overlay: ScreenRecordInputOverlay?
    private var startedAt: TimeInterval = 0
    private var minFrameInterval: TimeInterval = 1.0 / 15.0
    private var exportFormat: ScreenRecordFileFormat = .mp4
    private var autoZoomActive = false
    private var autoZoomOutputSize = (width: 2, height: 2)
    private var autoZoomCaptureFPS = 15
    private var accent = ScreenRecordAccent(.white)

    private let sampleQueue = DispatchQueue(label: "local.pasteplus.screenrecord.sample")
    private let audioQueue = DispatchQueue(label: "local.pasteplus.screenrecord.audio")
    private let microphone = ScreenRecordMicrophoneCapture()
    /// Sound sources written into this session's MP4.
    private var audioSources: Set<ScreenRecordLiveEncoder.AudioSource> = []
    private let liveEncoder = ScreenRecordLiveEncoder()
    private let telemetryRecorder = ScreenRecordTelemetryRecorder()

    private final class FrameBuffer: @unchecked Sendable {
        let lock = NSLock()
        var lastAcceptedTime: TimeInterval = -1
        var startedAt: TimeInterval = 0
        var minInterval: TimeInterval = 1.0 / 15.0
        var selectionWidth: Double = 1
        var selectionHeight: Double = 1
        var captureWidth = 2
        var captureHeight = 2
        var accent = ScreenRecordAccent(.white)
        var running = false
        var gifMaxEdge: Double = 800
        var streamID: ObjectIdentifier?
        weak var overlay: ScreenRecordInputOverlay?
        weak var encoder: ScreenRecordLiveEncoder?
        weak var gifSpool: ScreenRecordFrameSpool?
    }

    private let buffer = FrameBuffer()

    private var continuation: CheckedContinuation<Result, Error>?
    private var onProgress: ((TimeInterval, TimeInterval) -> Void)?
    private var durationTask: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private var finished = false
    private var isStopping = false
    private var pendingStopExport: Bool?
    private var sessionID = UUID()
    private var tempMP4URL: URL?
    private var gifSpool: ScreenRecordFrameSpool?
    /// Absolute deadline for this session (wall clock). Duration task is the only normal stop reason.
    private var sessionDeadline: ContinuousClock.Instant?
    /// Stream may die early; we still wait out the deadline so UI duration stays honest.
    private var streamFailedMessage: String?

    func start(
        selection: ScreenshotRect,
        screenFrame: CGRect,
        displayID: CGDirectDisplayID,
        excludedWindowIDs: [CGWindowID],
        settings: ScreenRecordSettings,
        overlay: ScreenRecordInputOverlay,
        accent: ScreenRecordAccent,
        onProgress: @escaping (TimeInterval, TimeInterval) -> Void
    ) async throws -> Result {
        guard !isStopping else {
            throw SessionError.streamStartFailed(L("上一段录屏仍在结束，请稍后重试。", "Previous recording is still finishing. Try again shortly."))
        }
        if isRunning || continuation != nil {
            await stopInternal(export: false)
        }
        guard !isStopping, continuation == nil else {
            throw SessionError.streamStartFailed(L("上一段录屏仍未结束，请稍后重试。", "Previous recording has not finished yet. Try again shortly."))
        }

        self.selection = selection.standardized
        self.settings = settings
        self.overlay = overlay
        self.onProgress = onProgress
        self.exportFormat = settings.exportFormat
        minFrameInterval = 1.0 / Double(max(settings.framesPerSecond, 1))
        remaining = settings.durationSeconds
        elapsed = 0
        finished = false
        isStopping = false
        pendingStopExport = nil
        sessionID = UUID()
        isRunning = true
        state = .preparing
        tempMP4URL = nil
        gifSpool = nil
        streamFailedMessage = nil
        sessionDeadline = nil
        clearBuffer()
        self.accent = accent
        autoZoomActive = settings.autoZoomEnabled && settings.exportFormat == .mp4
        buffer.lock.withLock {
            buffer.accent = accent
        }
        try cancelPreparationIfNeeded()

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
        } catch is CancellationError {
            isRunning = false
            state = .cancelled
            throw CancellationError()
        } catch {
            isRunning = false
            state = .failed
            throw SessionError.streamStartFailed(error.localizedDescription)
        }
        try cancelPreparationIfNeeded()
        guard let display = content.displays.first(where: { $0.displayID == displayID })
                ?? content.displays.first else {
            isRunning = false
            state = .failed
            throw SessionError.noDisplay
        }

        // Hide only the recording chrome so open PastePlus panels can be recorded. If any chrome
        // window is missing from the shareable content, hide the whole app instead.
        let selfBID = Bundle.main.bundleIdentifier
        let chromeIDs = Set(excludedWindowIDs)
        let chromeWindows = content.windows.filter { chromeIDs.contains($0.windowID) }
        let filter: SCContentFilter
        if chromeWindows.count == chromeIDs.count {
            filter = SCContentFilter(display: display, excludingWindows: chromeWindows)
        } else {
            DiagnosticLogger.warn(
                .screenshot,
                "record chrome windows missing expected=\(chromeIDs.count) found=\(chromeWindows.count); excluding app"
            )
            filter = SCContentFilter(
                display: display,
                excludingApplications: content.applications.filter { $0.bundleIdentifier == selfBID },
                exceptingWindows: []
            )
        }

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
        // GIF: capture already at GIF size (one scale). Downscaling 4K→800 twice caused moiré/水纹.
        let isGIF = settings.exportFormat == .gif
        let maxEdge = isGIF ? ScreenRecordSettings.gifMaxEdge : settings.quality.mp4MaxEdge
        let outputFit = ScreenRecordExportScale.fit(
            width: Double(pixelW),
            height: Double(pixelH),
            maxEdge: maxEdge
        )
        // Auto zoom captures extra pixels (up to native, within H.264 limits) so zoomed
        // shots stay sharp; the renderer scales back to the normal output size.
        let captureMaxEdge = autoZoomActive
            ? min(ScreenRecordQuality.high.mp4MaxEdge, maxEdge * settings.autoZoomIntensity.maxScale)
            : maxEdge
        let fit = ScreenRecordExportScale.fit(
            width: Double(pixelW),
            height: Double(pixelH),
            maxEdge: captureMaxEdge
        )
        let captureW = max(2, fit.width)
        let captureH = max(2, fit.height)
        autoZoomOutputSize = (max(2, outputFit.width), max(2, outputFit.height))
        let captureFPS = isGIF
            ? min(settings.framesPerSecond, ScreenRecordSettings.gifMaxFPS)
            : settings.framesPerSecond
        minFrameInterval = 1.0 / Double(max(captureFPS, 1))
        autoZoomCaptureFPS = captureFPS

        audioSources = []
        if settings.capturesSystemAudio {
            audioSources.insert(.system)
        }
        if settings.capturesMicrophone {
            if microphone.prepare() {
                audioSources.insert(.microphone)
            } else {
                DiagnosticLogger.warn(.screenshot, "record microphone unavailable; recording without it")
            }
        }

        if !isGIF {
            let bitrate = settings.quality.averageBitrate(
                width: captureW,
                height: captureH,
                framesPerSecond: captureFPS
            )
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("PastePlus-Record-\(UUID().uuidString).mp4")
            tempMP4URL = tempURL
            do {
                try liveEncoder.start(
                    width: captureW,
                    height: captureH,
                    fps: captureFPS,
                    bitrate: bitrate,
                    fileURL: tempURL,
                    audioSources: audioSources
                )
            } catch {
                isRunning = false
                state = .failed
                tempMP4URL = nil
                throw error
            }
        } else {
            tempMP4URL = nil
            do {
                gifSpool = try ScreenRecordFrameSpool()
            } catch {
                isRunning = false
                state = .failed
                throw error
            }
        }
        try cancelPreparationIfNeeded()

        let config = SCStreamConfiguration()
        config.width = captureW
        config.height = captureH
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(captureFPS, 1)))
        config.queueDepth = 3
        config.showsCursor = settings.showsCursor
        config.pixelFormat = kCVPixelFormatType_32BGRA
        // Deliver sRGB pixels regardless of the display profile; the MP4 is tagged to match.
        config.colorSpaceName = CGColorSpace.sRGB
        config.sourceRect = CGRect(x: src.x, y: src.y, width: max(1, src.width), height: max(1, src.height))
        if #available(macOS 14.0, *) {
            // Prefer stable automatic for GIF (less noisy quantize); best for high MP4.
            config.captureResolution = (!isGIF && settings.quality == .high) ? .best : .automatic
        }

        if audioSources.contains(.system) {
            config.capturesAudio = true
            config.sampleRate = Int(ScreenRecordLiveEncoder.audioSampleRate)
            config.channelCount = ScreenRecordLiveEncoder.AudioSource.system.channelCount
            // PastePlus 自己的提示音不录进去。
            config.excludesCurrentProcessAudio = true
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            if audioSources.contains(.system) {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
            }
            self.stream = stream
            try await stream.startCapture()
            if Task.isCancelled || pendingStopExport == false {
                self.stream = nil
                try? await stream.stopCapture()
                liveEncoder.cancel()
                gifSpool?.cancel()
                gifSpool = nil
                isRunning = false
                state = .cancelled
                throw CancellationError()
            }
        } catch is CancellationError {
            self.stream = nil
            isRunning = false
            state = .cancelled
            liveEncoder.cancel()
            gifSpool?.cancel()
            gifSpool = nil
            throw CancellationError()
        } catch {
            self.stream = nil
            isRunning = false
            state = .failed
            liveEncoder.cancel()
            gifSpool?.cancel()
            gifSpool = nil
            throw SessionError.streamStartFailed(error.localizedDescription)
        }

        startedAt = ProcessInfo.processInfo.systemUptime
        state = .recording
        telemetryRecorder.start(selection: self.selection, startedAt: startedAt)
        armBuffer(
            startedAt: startedAt,
            minInterval: minFrameInterval,
            selectionWidth: self.selection.width,
            selectionHeight: self.selection.height,
            captureWidth: captureW,
            captureHeight: captureH,
            streamID: ObjectIdentifier(stream),
            overlay: autoZoomActive ? nil : overlay,
            encoder: isGIF ? nil : liveEncoder,
            gifSpool: gifSpool
        )

        if audioSources.contains(.microphone) {
            microphone.start { [weak self] sampleBuffer, hostTime in
                self?.acceptAudioOffMain(sampleBuffer, source: .microphone, hostTime: hostTime)
            }
        }
        DiagnosticLogger.info(
            .screenshot,
            "record audio system=\(audioSources.contains(.system)) microphone=\(audioSources.contains(.microphone))"
        )

        overlay.start(
            selection: self.selection,
            showClickEffects: settings.showClickEffects,
            showKeyHUD: settings.showKeyHUD,
            recordsHistory: autoZoomActive
        )

        startDurationAndProgress(duration: settings.durationSeconds, sessionID: sessionID)

        let result = try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            if let pendingStopExport {
                self.pendingStopExport = nil
                Task { @MainActor [weak self] in
                    await self?.stopInternal(export: pendingStopExport)
                }
            }
        }
        return result
    }

    func stopAndExport() {
        Task { @MainActor in
            await stopInternal(export: true)
        }
    }

    func cancel() {
        Task { @MainActor in
            await stopInternal(export: false)
        }
    }

    // MARK: - SCStreamOutput

    nonisolated func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        if type == .audio {
            guard CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer) else { return }
            acceptAudioOffMain(
                sampleBuffer,
                source: .system,
                hostTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            )
            return
        }
        guard type == .screen,
              CMSampleBufferIsValid(sampleBuffer),
              Self.isCompleteFrame(sampleBuffer),
              let imageBuffer = sampleBuffer.imageBuffer else {
            return
        }
        acceptPixelBufferOffMain(imageBuffer, streamID: ObjectIdentifier(stream))
    }

    /// Only `.complete` frames carry new pixels; the stream opens with a blank frame that
    /// would otherwise become a black first frame, and idle frames repeat old content.
    nonisolated private static func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: false
        ) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else {
            return false
        }
        return status == .complete
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        // Do NOT end the session early. Sample-handler overload / transient SCStream errors
        // used to cut recordings at 1–2s. Lifetime is owned by the duration deadline only.
        let stoppedStreamID = ObjectIdentifier(stream)
        let message = error.localizedDescription
        Task { @MainActor in
            guard self.stream.map(ObjectIdentifier.init) == stoppedStreamID,
                  self.isRunning,
                  !self.finished else { return }
            self.streamFailedMessage = message
            // Clear stream handle; duration task will finalize encoder at deadline.
            self.stream = nil
        }
    }

    // MARK: - Private

    /// Sound follows the same gate as video: nothing is written before the session is armed
    /// or after it stops.
    nonisolated private func acceptAudioOffMain(
        _ sampleBuffer: CMSampleBuffer,
        source: ScreenRecordLiveEncoder.AudioSource,
        hostTime: CMTime
    ) {
        buffer.lock.lock()
        let running = buffer.running
        let encoder = buffer.encoder
        let startedAt = buffer.startedAt
        buffer.lock.unlock()
        guard running, let encoder else { return }
        encoder.appendAudio(
            sampleBuffer,
            source: source,
            hostTime: hostTime,
            sessionStartUptime: startedAt
        )
    }

    nonisolated private func acceptPixelBufferOffMain(
        _ pixelBuffer: CVPixelBuffer,
        streamID: ObjectIdentifier
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        buffer.lock.lock()
        let running = buffer.running
        let expectedStreamID = buffer.streamID
        let encoder = buffer.encoder
        let gifSpool = buffer.gifSpool
        let overlay = buffer.overlay
        let selectionWidth = buffer.selectionWidth
        let selectionHeight = buffer.selectionHeight
        let captureWidth = buffer.captureWidth
        let captureHeight = buffer.captureHeight
        let gifMaxEdge = buffer.gifMaxEdge
        let accent = buffer.accent
        buffer.lock.unlock()
        guard running, expectedStreamID == streamID else { return }

        let overlaySnap = overlay?.threadSafeSnapshot(at: now) ?? ([], [])
        if let encoder, gifSpool == nil,
           CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
           CVPixelBufferGetWidth(pixelBuffer) == captureWidth,
           CVPixelBufferGetHeight(pixelBuffer) == captureHeight,
           let elapsed = markAcceptedFrame(now: now) {
            if overlaySnap.0.isEmpty, overlaySnap.1.isEmpty {
                encoder.append(pixelBuffer: pixelBuffer, elapsed: elapsed)
            } else {
                // 叠加层直接画进编码缓冲，不经过 CGImage 合成。
                let pulses = overlaySnap.0
                let keys = overlaySnap.1
                encoder.append(pixelBuffer: pixelBuffer, elapsed: elapsed) { context, width, height in
                    ScreenRecordCompositor.drawOverlays(
                        in: context,
                        width: width,
                        height: height,
                        selectionWidthPoints: selectionWidth,
                        selectionHeightPoints: selectionHeight,
                        pulses: pulses,
                        keys: keys,
                        accent: accent
                    )
                }
            }
            return
        }
        guard let elapsed = markAcceptedFrame(now: now) else { return }

        if let encoder {
            guard encoder.reserveImageAppend() else { return }
        } else if let gifSpool {
            guard gifSpool.reserveFrame() else { return }
        } else {
            return
        }

        guard let image = Self.makeCGImage(from: pixelBuffer) else {
            encoder?.releaseReservedImageAppend()
            gifSpool?.releaseReservedFrame()
            return
        }
        let needsComposite = !overlaySnap.0.isEmpty || !overlaySnap.1.isEmpty
        let outputImage: CGImage
        if needsComposite {
            outputImage = ScreenRecordCompositor.composite(
                base: image,
                selectionWidthPoints: selectionWidth,
                selectionHeightPoints: selectionHeight,
                pulses: overlaySnap.0,
                keys: overlaySnap.1,
                accent: accent
            ) ?? image
        } else {
            outputImage = image
        }

        encoder?.appendReserved(image: outputImage, elapsed: elapsed)
        gifSpool?.appendReserved(
            image: outputImage,
            presentationTime: elapsed,
            maxEdge: gifMaxEdge
        )
    }

    nonisolated private func markAcceptedFrame(now: TimeInterval) -> TimeInterval? {
        buffer.lock.lock()
        defer { buffer.lock.unlock() }
        guard buffer.running else { return nil }
        let elapsed = now - buffer.startedAt
        if buffer.lastAcceptedTime >= 0,
           elapsed - buffer.lastAcceptedTime < buffer.minInterval * 0.75 {
            return nil
        }
        buffer.lastAcceptedTime = elapsed
        return elapsed
    }

    private func startDurationAndProgress(duration: TimeInterval, sessionID: UUID) {
        durationTask?.cancel()
        progressTask?.cancel()

        let clampedDuration = max(duration, 0.1)
        let deadline = ContinuousClock.now + .seconds(clampedDuration)
        sessionDeadline = deadline

        progressTask = Task { @MainActor [weak self] in
            while let self, self.isRunning, !Task.isCancelled {
                guard self.sessionID == sessionID else { return }
                let elapsed = ProcessInfo.processInfo.systemUptime - self.startedAt
                self.elapsed = min(elapsed, clampedDuration)
                self.remaining = max(0, clampedDuration - elapsed)
                self.onProgress?(self.elapsed, self.remaining)
                // Hard stop if we passed the deadline (belt-and-suspenders with durationTask).
                if ContinuousClock.now >= deadline {
                    self.publishDurationComplete(clampedDuration)
                    await self.stopInternal(export: true, expectedSessionID: sessionID)
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        durationTask = Task { @MainActor [weak self] in
            // ContinuousClock sleep is not subject to timer coalescing the way RunLoop timers are.
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard let self, !Task.isCancelled, self.isRunning, self.sessionID == sessionID else { return }
            self.publishDurationComplete(clampedDuration)
            await self.stopInternal(export: true, expectedSessionID: sessionID)
        }
    }

    private func publishDurationComplete(_ duration: TimeInterval) {
        elapsed = duration
        remaining = 0
        onProgress?(duration, 0)
    }

    private func stopInternal(export: Bool, expectedSessionID: UUID? = nil) async {
        if let expectedSessionID, expectedSessionID != sessionID { return }
        guard isRunning || continuation != nil else { return }
        guard continuation != nil else {
            // A user can press stop while ScreenCaptureKit is still preparing, before the
            // continuation is installed. Defer the request so start() cannot leave a waiter behind.
            pendingStopExport = export
            return
        }
        guard !finished else { return }
        if isStopping {
            // Exporting is an await point.  A cancel request must be able to interrupt that
            // await, resolve the continuation once, and let the old stop task finish harmlessly.
            guard !export else { return }
            cancelInFlightStop()
            return
        }
        isStopping = true
        state = .stopping
        isRunning = false
        disarmBuffer()
        microphone.stop()
        durationTask?.cancel()
        progressTask?.cancel()
        durationTask = nil
        progressTask = nil
        overlay?.stop()
        let telemetry = telemetryRecorder.finish(
            duration: min(
                settings.durationSeconds,
                max(0, ProcessInfo.processInfo.systemUptime - startedAt)
            )
        )

        let streamToStop = stream
        stream = nil

        if !export {
            // Close both admission gates and resolve the caller immediately. Stream shutdown can
            // finish independently; no new samples are accepted after disarmBuffer().
            liveEncoder.cancel()
            gifSpool?.cancel()
            gifSpool = nil
            finish(error: CancellationError())
            if let streamToStop {
                Task { @MainActor in
                    try? await streamToStop.stopCapture()
                }
            }
            return
        }

        if let streamToStop {
            try? await streamToStop.stopCapture()
        }

        let expectedDuration = min(
            settings.durationSeconds,
            max(0, ProcessInfo.processInfo.systemUptime - startedAt)
        )
        let minimumSuccessfulDuration = max(0.5, expectedDuration * 0.8)

        state = .exporting
        if exportFormat == .gif {
            liveEncoder.cancel()
            do {
                guard let gifSpool else {
                    throw SessionError.noFrames
                }
                let result = try await gifSpool.finish()
                self.gifSpool = nil
                let actualDuration = max(
                    0,
                    (result.frames.last?.presentationTime ?? 0)
                        - (result.frames.first?.presentationTime ?? 0)
                )
                if let streamFailedMessage,
                   actualDuration < minimumSuccessfulDuration {
                    finish(
                        error: SessionError.streamEndedEarly(
                            streamFailedMessage,
                            recoveryPath: result.directory.path
                        )
                    )
                } else {
                    finish(result: Result(mp4TempURL: nil, gifSpool: result, telemetry: telemetry))
                }
            } catch {
                gifSpool?.cancel()
                self.gifSpool = nil
                finish(error: error)
            }
        } else {
            do {
                let output = try await liveEncoder.finish()
                if let streamFailedMessage,
                   output.duration < minimumSuccessfulDuration {
                    finish(
                        error: SessionError.streamEndedEarly(
                            streamFailedMessage,
                            recoveryPath: output.url.path
                        )
                    )
                } else {
                    let videoTelemetry = telemetry.retimed(
                        startingAt: output.startOffset,
                        duration: output.duration
                    )
                    let videoURL = await mergedAudioTracks(in: output.url)
                    guard !finished else {
                        // Cancelled while mixing; nobody will pick this file up.
                        try? FileManager.default.removeItem(at: videoURL)
                        return
                    }
                    finish(result: Result(
                        mp4TempURL: videoURL,
                        gifSpool: nil,
                        telemetry: videoTelemetry,
                        autoZoom: makeAutoZoomSource(
                            telemetry: videoTelemetry,
                            videoZeroUptime: startedAt + output.startOffset
                        )
                    ))
                }
            } catch {
                liveEncoder.cancel()
                finish(error: error)
            }
        }
    }

    /// System sound and microphone are recorded as two tracks; hand back one mixed track so the
    /// file plays with sound everywhere. Falls back to the two-track file if mixing fails.
    private func mergedAudioTracks(in url: URL) async -> URL {
        guard audioSources.count > 1 else { return url }
        do {
            return try await ScreenRecordAudioMixdown.mergingAudioTracks(in: url)
        } catch {
            DiagnosticLogger.error(.screenshot, "record audio mixdown failed=\(error.localizedDescription)")
            return url
        }
    }

    private func makeAutoZoomSource(
        telemetry: ScreenRecordTelemetry,
        videoZeroUptime: TimeInterval
    ) -> ScreenRecordAutoZoomSource? {
        guard autoZoomActive else { return nil }
        let history = overlay?.takeHistory() ?? (pulses: [], keys: [])
        return ScreenRecordAutoZoomSource(
            telemetry: telemetry,
            intensity: settings.autoZoomIntensity,
            sensitivity: settings.autoZoomSensitivity,
            framesPerSecond: autoZoomCaptureFPS,
            quality: settings.quality,
            outputWidth: autoZoomOutputSize.width,
            outputHeight: autoZoomOutputSize.height,
            pulses: history.pulses.map { pulse in
                var shifted = pulse
                shifted.startedAt -= videoZeroUptime
                return shifted
            },
            keys: history.keys.map { chip in
                var shifted = chip
                shifted.startedAt -= videoZeroUptime
                return shifted
            },
            accent: accent
        )
    }

    /// Cancels an export that is already stopping.  Encoder/spool cleanup is queued and returns
    /// immediately; the in-flight stop task is guarded by `finished` when it resumes.
    private func cancelInFlightStop() {
        durationTask?.cancel()
        progressTask?.cancel()
        durationTask = nil
        progressTask = nil
        isRunning = false
        disarmBuffer()
        overlay?.stop()
        telemetryRecorder.stop()
        let streamToStop = stream
        stream = nil
        liveEncoder.cancel()
        gifSpool?.cancel()
        gifSpool = nil
        finish(error: CancellationError())
        if let streamToStop {
            Task { @MainActor in
                try? await streamToStop.stopCapture()
            }
        }
    }

    private func finish(result: Result) {
        guard !finished else { return }
        finished = true
        isStopping = false
        isRunning = false
        state = .finished
        disarmBuffer()
        let cont = continuation
        continuation = nil
        cont?.resume(returning: result)
    }

    private func finish(error: Error) {
        guard !finished else { return }
        finished = true
        isStopping = false
        isRunning = false
        state = error is CancellationError ? .cancelled : .failed
        disarmBuffer()
        let cont = continuation
        continuation = nil
        cont?.resume(throwing: error)
    }

    private func cancelPreparationIfNeeded() throws {
        guard !Task.isCancelled, pendingStopExport != false else {
            liveEncoder.cancel()
            gifSpool?.cancel()
            gifSpool = nil
            isRunning = false
            state = .cancelled
            throw CancellationError()
        }
    }

    nonisolated private func clearBuffer() {
        buffer.lock.lock()
        buffer.lastAcceptedTime = -1
        buffer.running = false
        buffer.streamID = nil
        buffer.overlay = nil
        buffer.encoder = nil
        buffer.gifSpool = nil
        buffer.lock.unlock()
    }

    nonisolated private func armBuffer(
        startedAt: TimeInterval,
        minInterval: TimeInterval,
        selectionWidth: Double,
        selectionHeight: Double,
        captureWidth: Int,
        captureHeight: Int,
        streamID: ObjectIdentifier,
        overlay: ScreenRecordInputOverlay?,
        encoder: ScreenRecordLiveEncoder?,
        gifSpool: ScreenRecordFrameSpool?
    ) {
        buffer.lock.lock()
        buffer.startedAt = startedAt
        buffer.minInterval = minInterval
        buffer.selectionWidth = selectionWidth
        buffer.selectionHeight = selectionHeight
        buffer.captureWidth = captureWidth
        buffer.captureHeight = captureHeight
        buffer.overlay = overlay
        buffer.encoder = encoder
        buffer.gifSpool = gifSpool
        buffer.gifMaxEdge = ScreenRecordSettings.gifMaxEdge
        buffer.streamID = streamID
        buffer.lastAcceptedTime = -1
        buffer.running = true
        buffer.lock.unlock()
    }

    nonisolated private func disarmBuffer() {
        buffer.lock.lock()
        buffer.running = false
        buffer.streamID = nil
        buffer.overlay = nil
        buffer.encoder = nil
        buffer.gifSpool = nil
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

    /// 把采集缓冲拷成独立的 CGImage。
    ///
    /// 显式整块复制一次像素：采集缓冲解锁后会被 ScreenCaptureKit 复用，
    /// 不能依赖位图上下文 `makeImage()` 可能延后的写时复制。
    /// 保留 BGRA 原格式，下游的合成、编码与 GIF 归一化都会按需转换，不再额外转一次 RGBA。
    nonisolated private static func makeCGImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0,
              let base = CVPixelBufferGetBaseAddress(pixelBuffer),
              let provider = CGDataProvider(data: Data(bytes: base, count: bytesPerRow * height) as CFData) else {
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(
                rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            ),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}
