import AVFoundation
import CoreMedia
import Foundation
import PastePlusCore

/// Sound handling shared by recording post-processing.
///
/// System sound and the microphone are recorded as two AAC tracks. Many players, browsers and
/// chat apps only play the first audio track, so finished recordings carry one mixed track.
enum ScreenRecordAudioMixdown {
    enum MixdownError: LocalizedError {
        case readerFailed(String)
        case writerFailed(String)

        var errorDescription: String? {
            switch self {
            case let .readerFailed(message): return L("读取录屏声音失败：\(message)", "Failed to read recording audio: \(message)")
            case let .writerFailed(message): return L("写入录屏声音失败：\(message)", "Failed to write recording audio: \(message)")
            }
        }
    }

    /// One reader output feeding one writer input. AVFoundation serialises access to these
    /// objects itself, so the bundle can cross into the transfer queue.
    struct Transfer: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        let writer: AVAssetWriter
        let queue: DispatchQueue

        init(from output: AVAssetReaderOutput, to input: AVAssetWriterInput, writer: AVAssetWriter, label: String) {
            self.output = output
            self.input = input
            self.writer = writer
            self.queue = DispatchQueue(label: "local.pasteplus.screenrecord.\(label)")
        }
    }

    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?

        init(_ continuation: CheckedContinuation<Void, Never>) {
            self.continuation = continuation
        }

        func resume() {
            let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                defer { continuation = nil }
                return continuation
            }
            pending?.resume()
        }
    }

    /// PCM the reader decodes (and mixes) every audio track into.
    static var mixedPCMSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: ScreenRecordLiveEncoder.audioSampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
    }

    /// AAC settings for the single mixed track in a finished recording.
    static var mixedAACSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: ScreenRecordLiveEncoder.audioSampleRate,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000
        ]
    }

    /// Reader output that decodes and mixes all audio tracks of `asset`, or nil when silent.
    static func makeMixOutput(for asset: AVAsset) async throws -> AVAssetReaderAudioMixOutput? {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: mixedPCMSettings)
        output.alwaysCopiesSampleData = false
        return output
    }

    static func makeMixInput() -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: mixedAACSettings)
        input.expectsMediaDataInRealTime = false
        return input
    }

    /// Moves every sample from `output` to `input`, then marks the input finished.
    /// Returns once the reader runs dry (also when reading was cancelled or writing failed).
    static func run(_ transfer: Transfer) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let done = ResumeOnce(continuation)
            transfer.input.requestMediaDataWhenReady(on: transfer.queue) {
                while transfer.input.isReadyForMoreMediaData {
                    guard transfer.writer.status == .writing,
                          let sample = transfer.output.copyNextSampleBuffer(),
                          transfer.input.append(sample) else {
                        if transfer.writer.status == .writing {
                            transfer.input.markAsFinished()
                        }
                        done.resume()
                        return
                    }
                }
            }
        }
    }

    /// When `url` carries more than one audio track, rewrites it with the video untouched and
    /// the sound mixed into one track. Returns the file to use from here on: the new file (the
    /// original is deleted) or `url` itself when nothing had to change.
    static func mergingAudioTracks(in url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard audioTracks.count > 1,
              let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            return url
        }
        let videoFormat = try await videoTrack.load(.formatDescriptions).first
        let videoTransform = try await videoTrack.load(.preferredTransform)

        let reader = try AVAssetReader(asset: asset)
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        videoOutput.alwaysCopiesSampleData = false
        let audioOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: mixedPCMSettings)
        audioOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput), reader.canAdd(audioOutput) else {
            throw MixdownError.readerFailed(L("无法读取轨道。", "Could not read tracks."))
        }
        reader.add(videoOutput)
        reader.add(audioOutput)

        let mixedURL = url.deletingLastPathComponent()
            .appendingPathComponent("PastePlus-Record-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: mixedURL, fileType: .mp4)
        // nil settings pass the encoded video through, so quality and timing are unchanged.
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoFormat)
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = videoTransform
        let audioInput = makeMixInput()
        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else {
            throw MixdownError.writerFailed(L("无法创建写入器。", "Could not create writer."))
        }
        writer.add(videoInput)
        writer.add(audioInput)

        guard reader.startReading() else {
            throw MixdownError.readerFailed(reader.error?.localizedDescription ?? L("开始读取失败。", "Failed to start reading."))
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw MixdownError.writerFailed(writer.error?.localizedDescription ?? L("开始写入失败。", "Failed to start writing."))
        }
        writer.startSession(atSourceTime: .zero)

        let videoTransfer = Transfer(from: videoOutput, to: videoInput, writer: writer, label: "mixdown.video")
        let audioTransfer = Transfer(from: audioOutput, to: audioInput, writer: writer, label: "mixdown.audio")
        async let video: Void = run(videoTransfer)
        async let audio: Void = run(audioTransfer)
        _ = await (video, audio)

        guard reader.status == .completed, writer.status == .writing else {
            let message = reader.error?.localizedDescription
                ?? writer.error?.localizedDescription ?? L("未知错误", "Unknown error")
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: mixedURL)
            throw MixdownError.writerFailed(message)
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: mixedURL)
            throw MixdownError.writerFailed(writer.error?.localizedDescription ?? L("完成写入失败。", "Failed to finish writing."))
        }
        try? FileManager.default.removeItem(at: url)
        return mixedURL
    }
}
