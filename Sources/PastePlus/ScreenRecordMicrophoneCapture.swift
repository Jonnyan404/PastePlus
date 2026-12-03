import AVFoundation
import CoreMedia
import Foundation

/// Captures the default microphone as 48 kHz mono PCM for a screen recording.
/// Buffers are handed out with their capture time on the host clock so the encoder can line
/// them up with the video.
final class ScreenRecordMicrophoneCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate,
    @unchecked Sendable {
    typealias Handler = @Sendable (_ sampleBuffer: CMSampleBuffer, _ hostTime: CMTime) -> Void

    /// The app bundle must declare why it wants the microphone, or the system kills the
    /// process on first access. Unpackaged debug builds have no Info.plist entry.
    static var isSupported: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
    }

    static var isAuthorized: Bool {
        isSupported && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// Asks for microphone access when the user has not decided yet.
    static func requestAccess() async -> Bool {
        guard isSupported else { return false }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "local.pasteplus.screenrecord.microphone")
    private let lock = NSLock()
    private var handler: Handler?
    private var isPrepared = false

    /// Wires the default microphone into the capture session. Returns false when there is no
    /// usable microphone or access has not been granted; recording then continues without it.
    func prepare() -> Bool {
        guard Self.isAuthorized, let device = AVCaptureDevice.default(for: .audio) else { return false }
        return queue.sync {
            if isPrepared { return true }
            guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                return false
            }
            let output = AVCaptureAudioDataOutput()
            output.audioSettings = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: ScreenRecordLiveEncoder.audioSampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            guard session.canAddOutput(output) else { return false }
            session.beginConfiguration()
            session.addInput(input)
            session.addOutput(output)
            session.commitConfiguration()
            output.setSampleBufferDelegate(self, queue: queue)
            isPrepared = true
            return true
        }
    }

    func start(handler: @escaping Handler) {
        lock.withLock { self.handler = handler }
        queue.async { [self] in
            guard !session.isRunning else { return }
            session.startRunning()
        }
    }

    func stop() {
        lock.withLock { handler = nil }
        queue.async { [self] in
            guard session.isRunning else { return }
            session.stopRunning()
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let handler = lock.withLock({ self.handler }),
              CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let hostClock = CMClockGetHostTimeClock()
        let hostTime: CMTime
        if let clock = session.synchronizationClock, clock != hostClock {
            hostTime = CMSyncConvertTime(time, from: clock, to: hostClock)
        } else {
            hostTime = time
        }
        handler(sampleBuffer, hostTime)
    }
}
