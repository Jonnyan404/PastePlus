import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import PastePlusCore

/// Inputs auto zoom needs after capture. Overlay times are video seconds (same as PTS).
struct ScreenRecordAutoZoomSource: Sendable {
    var telemetry: ScreenRecordTelemetry
    var intensity: ScreenRecordAutoZoomIntensity
    var sensitivity: ScreenRecordAutoZoomSensitivity
    var framesPerSecond: Int
    var quality: ScreenRecordQuality
    /// Final video size; the capture may be larger so zoomed shots stay sharp.
    var outputWidth: Int
    var outputHeight: Int
    var pulses: [ScreenRecordClickPulse]
    var keys: [ScreenRecordKeyChip]
    var accent: ScreenRecordAccent

    var hasOverlays: Bool { !pulses.isEmpty || !keys.isEmpty }
}

/// Re-encodes a finished recording through the auto-zoom camera track, then draws click
/// ripples (following the camera) and the key HUD (fixed to the frame) on top.
enum ScreenRecordAutoZoomRenderer {
    enum RenderError: LocalizedError {
        case noVideoTrack
        case readerFailed(String)
        case writerFailed(String)

        var errorDescription: String? {
            switch self {
            case .noVideoTrack: return L("录屏文件中没有视频轨道。", "No video track found in recording.")
            case let .readerFailed(message): return L("读取录屏失败：\(message)", "Failed to read recording: \(message)")
            case let .writerFailed(message): return L("写入运镜视频失败：\(message)", "Failed to write auto-zoom video: \(message)")
            }
        }
    }

    private struct Writer: @unchecked Sendable {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
    }

    static func render(
        input inputURL: URL,
        output outputURL: URL,
        track cameraTrack: ScreenRecordCameraTrack,
        source: ScreenRecordAutoZoomSource,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let work = Task.detached(priority: .userInitiated) {
            do {
                try await renderBody(
                    input: inputURL,
                    output: outputURL,
                    track: cameraTrack,
                    source: source,
                    onProgress: onProgress
                )
            } catch {
                try? FileManager.default.removeItem(at: outputURL)
                throw error
            }
        }
        try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private static func renderBody(
        input inputURL: URL,
        output outputURL: URL,
        track cameraTrack: ScreenRecordCameraTrack,
        source: ScreenRecordAutoZoomSource,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: inputURL)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw RenderError.noVideoTrack
        }
        let totalSeconds = max(CMTimeGetSeconds(try await asset.load(.duration)), 0.001)

        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ])
        readerOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOutput) else {
            throw RenderError.readerFailed(L("无法读取视频轨道。", "Could not read video track."))
        }
        reader.add(readerOutput)
        // Sound is decoded and re-encoded next to the re-rendered video.
        let audioOutput = try await ScreenRecordAudioMixdown.makeMixOutput(for: asset)
        if let audioOutput {
            guard reader.canAdd(audioOutput) else {
                throw RenderError.readerFailed(L("无法读取音频轨道。", "Could not read audio track."))
            }
            reader.add(audioOutput)
        }

        let width = max(2, source.outputWidth - source.outputWidth % 2)
        let height = max(2, source.outputHeight - source.outputHeight % 2)
        let output = try makeWriter(
            url: outputURL,
            width: width,
            height: height,
            fps: source.framesPerSecond,
            bitrate: source.quality.averageBitrate(
                width: width,
                height: height,
                framesPerSecond: source.framesPerSecond
            )
        )
        var audioTransfer: ScreenRecordAudioMixdown.Transfer?
        if let audioOutput {
            let audioInput = ScreenRecordAudioMixdown.makeMixInput()
            guard output.writer.canAdd(audioInput) else {
                throw RenderError.writerFailed(L("无法创建音频写入器。", "Could not create audio writer."))
            }
            output.writer.add(audioInput)
            audioTransfer = ScreenRecordAudioMixdown.Transfer(
                from: audioOutput, to: audioInput, writer: output.writer, label: "autozoom.audio"
            )
        }
        guard reader.startReading() else {
            throw RenderError.readerFailed(reader.error?.localizedDescription ?? L("开始读取失败。", "Failed to start reading."))
        }
        guard output.writer.startWriting() else {
            reader.cancelReading()
            throw RenderError.writerFailed(output.writer.error?.localizedDescription ?? L("开始写入失败。", "Failed to start writing."))
        }
        output.writer.startSession(atSourceTime: .zero)
        // Runs beside the video loop; it ends on its own once the reader is cancelled or dry.
        let audioTask = audioTransfer.map { transfer in
            Task { await ScreenRecordAudioMixdown.run(transfer) }
        }

        // Color management off: pixels pass through untouched, matching the original capture.
        let ciContext = CIContext(options: [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .cacheIntermediates: false
        ])
        let outputRect = CGRect(x: 0, y: 0, width: width, height: height)

        do {
            while let sample = readerOutput.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let sourceBuffer = sample.imageBuffer else { continue }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                let time = CMTimeGetSeconds(pts)
                let camera = cameraTrack.sample(at: time)

                while !output.input.isReadyForMoreMediaData {
                    try Task.checkCancellation()
                    guard output.writer.status == .writing else { break }
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                guard output.writer.status == .writing else {
                    throw RenderError.writerFailed(output.writer.error?.localizedDescription ?? L("写入中断。", "Writing interrupted."))
                }
                guard let pool = output.adaptor.pixelBufferPool,
                      let buffer = try await makeBuffer(pool: pool) else {
                    throw RenderError.writerFailed(L("无法分配视频帧。", "Could not allocate video frame."))
                }

                let image = zoomedImage(
                    CIImage(cvPixelBuffer: sourceBuffer),
                    camera: camera,
                    outputSize: outputRect.size
                )
                ciContext.render(image, to: buffer, bounds: outputRect, colorSpace: nil)
                drawOverlays(on: buffer, camera: camera, time: time, source: source)

                guard output.adaptor.append(buffer, withPresentationTime: pts) else {
                    throw RenderError.writerFailed(output.writer.error?.localizedDescription ?? L("追加视频帧失败。", "Failed to append video frame."))
                }
                onProgress(min(max(time / totalSeconds, 0), 1))
            }
            if reader.status == .failed {
                throw RenderError.readerFailed(reader.error?.localizedDescription ?? L("未知错误", "Unknown error"))
            }
            try Task.checkCancellation()
        } catch {
            reader.cancelReading()
            output.input.markAsFinished()
            output.writer.cancelWriting()
            throw error
        }

        output.input.markAsFinished()
        await audioTask?.value
        await output.writer.finishWriting()
        guard output.writer.status == .completed else {
            throw RenderError.writerFailed(output.writer.error?.localizedDescription ?? L("完成写入失败。", "Failed to finish writing."))
        }
        onProgress(1)
    }

    /// Crops the camera's visible rect and scales it to the output size.
    static func zoomedImage(
        _ source: CIImage,
        camera: ScreenRecordCameraKeyframe,
        outputSize: CGSize
    ) -> CIImage {
        let extent = source.extent
        let view = camera.visibleRect
        // Camera rect is top-left based; Core Image is bottom-left.
        let crop = CGRect(
            x: extent.minX + view.x * extent.width,
            y: extent.minY + (1 - view.y - view.height) * extent.height,
            width: view.width * extent.width,
            height: view.height * extent.height
        )
        let scaleX = outputSize.width / max(crop.width, 1)
        let scaleY = outputSize.height / max(crop.height, 1)
        var image = source.clampedToExtent()
            .cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        if scaleX < 0.999 || scaleY < 0.999 {
            // Downscaling a high-resolution capture: Lanczos avoids shimmering text.
            // Pad with repeated edge pixels so the kernel never samples transparency.
            let padded = image.clampedToExtent().cropped(to: image.extent.insetBy(dx: -4, dy: -4))
            let lanczos = CIFilter(name: "CILanczosScaleTransform")
            lanczos?.setValue(padded, forKey: kCIInputImageKey)
            lanczos?.setValue(scaleY, forKey: kCIInputScaleKey)
            lanczos?.setValue(scaleX / scaleY, forKey: kCIInputAspectRatioKey)
            image = lanczos?.outputImage ?? image.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        } else {
            image = image.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        }
        return image.cropped(to: CGRect(origin: .zero, size: outputSize))
    }

    private static func drawOverlays(
        on buffer: CVPixelBuffer,
        camera: ScreenRecordCameraKeyframe,
        time: TimeInterval,
        source: ScreenRecordAutoZoomSource
    ) {
        guard source.hasOverlays else { return }
        let selectionWidth = source.telemetry.selectionWidth
        let selectionHeight = source.telemetry.selectionHeight
        let view = camera.visibleRect
        // Ripples follow the content through the camera; their size stays constant on screen.
        let pulses = ScreenRecordClickPulseLogic.active(pulses: source.pulses, at: time).map { entry in
            var pulse = entry.pulse
            pulse.x = (pulse.x / max(selectionWidth, 1) - view.x) / view.width * selectionWidth
            pulse.y = (pulse.y / max(selectionHeight, 1) - view.y) / view.height * selectionHeight
            return (pulse, entry.progress)
        }
        let keys = ScreenRecordKeyHUDLogic.visible(chips: source.keys, at: time)
            .suffix(ScreenRecordKeyChip.maxVisible)
            .map { ($0.chip, $0.opacity) }
        guard !pulses.isEmpty || !keys.isEmpty else { return }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else {
            return
        }
        ScreenRecordCompositor.drawOverlays(
            in: context,
            width: width,
            height: height,
            selectionWidthPoints: selectionWidth,
            selectionHeightPoints: selectionHeight,
            pulses: pulses,
            keys: Array(keys),
            accent: source.accent
        )
        context.flush()
    }

    private static func makeWriter(
        url: URL,
        width: Int,
        height: Int,
        fps: Int,
        bitrate: Int
    ) throws -> Writer {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: ScreenRecordLiveEncoder.colorProperties,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(bitrate, 1_000_000),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: max(fps, 1),
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
        )
        guard writer.canAdd(input) else {
            throw RenderError.writerFailed(L("无法创建视频写入器。", "Could not create video writer."))
        }
        writer.add(input)
        return Writer(writer: writer, input: input, adaptor: adaptor)
    }

    /// Frames waiting in the encoder each hold a full-size buffer. Capping the pool keeps peak
    /// memory down; the hardware encoder is the bottleneck either way, so throughput is unchanged.
    private static let maxBuffersInFlight = 2

    private static func makeBuffer(pool: CVPixelBufferPool) async throws -> CVPixelBuffer? {
        let aux = [kCVPixelBufferPoolAllocationThresholdKey: maxBuffersInFlight] as CFDictionary
        var buffer: CVPixelBuffer?
        while CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, aux, &buffer)
                == kCVReturnWouldExceedAllocationThreshold {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        return buffer
    }
}
