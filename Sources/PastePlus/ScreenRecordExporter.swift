import PastePlusCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ScreenRecordExporter {
    static func contentType(for format: ScreenRecordFileFormat) -> UTType {
        switch format {
        case .gif: return .gif
        case .mp4: return .mpeg4Movie
        }
    }

    /// Default auto-save directory: configured path, else `~/Movies/PastePlus`.
    static func resolvedOutputDirectory(settings: ScreenRecordSettings) -> URL {
        let trimmed = settings.outputDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return URL(fileURLWithPath: trimmed, isDirectory: true)
        }
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")
        return movies.appendingPathComponent("PastePlus", isDirectory: true)
    }

    static func exportFileName(timestamp: String, pathExtension: String) -> String {
        "pasteplus-\(timestamp).\(pathExtension)"
    }

    static func makeOutputURL(
        directory: URL,
        format: ScreenRecordFileFormat,
        timestamp: String
    ) -> URL {
        directory.appendingPathComponent(
            exportFileName(timestamp: timestamp, pathExtension: format.pathExtension)
        )
    }

    /// Move or copy a finished temp recording into the user-chosen location.
    /// Cross-volume copies are chunked so cancellation can stop without blocking the UI.
    static func installFinishedFile(
        from tempURL: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Double) -> Void = { _ in }
    ) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        do {
            try fm.moveItem(at: tempURL, to: destination)
            onProgress(1)
        } catch {
            let partial = destination.appendingPathExtension("part-\(UUID().uuidString)")
            do {
                let input = try FileHandle(forReadingFrom: tempURL)
                defer { try? input.close() }
                fm.createFile(
                    atPath: partial.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600]
                )
                let output = try FileHandle(forWritingTo: partial)
                defer { try? output.close() }
                let total = (try? fm.attributesOfItem(atPath: tempURL.path)[.size] as? NSNumber)
                    .map { max(1, $0.int64Value) }
                    ?? 1
                var copied: Int64 = 0
                while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                    try Task.checkCancellation()
                    try output.write(contentsOf: chunk)
                    copied += Int64(chunk.count)
                    onProgress(min(1, Double(copied) / Double(total)))
                }
                try Task.checkCancellation()
                try fm.moveItem(at: partial, to: destination)
                try fm.removeItem(at: tempURL)
            } catch {
                try? fm.removeItem(at: partial)
                throw error
            }
        }
    }

    static func installFinishedFileOffMain(
        from tempURL: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            try installFinishedFile(
                from: tempURL,
                to: destination,
                onProgress: onProgress
            )
        }
        try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    static func exportGIF(
        spool: ScreenRecordFrameSpoolResult,
        fps: Int,
        to url: URL,
        onProgress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        let work = Task.detached(priority: .userInitiated) {
            let fileManager = FileManager.default
            let partialURL = url.appendingPathExtension("part-\(UUID().uuidString)")
            do {
                if fileManager.fileExists(atPath: url.path) {
                    try fileManager.removeItem(at: url)
                }
                if fileManager.fileExists(atPath: partialURL.path) {
                    try fileManager.removeItem(at: partialURL)
                }
                guard !spool.frames.isEmpty else {
                    throw ExportError.gifFailed
                }
                let palette = try ScreenRecordGIFPixels.makeStablePalette(
                    for: spool.frames,
                    onProgress: { onProgress($0 * 0.2) }
                )
                guard let destination = CGImageDestinationCreateWithURL(
                    partialURL as CFURL,
                    UTType.gif.identifier as CFString,
                    spool.frames.count,
                    nil
                ) else {
                    throw ExportError.gifFailed
                }
                CGImageDestinationSetProperties(destination, [
                    kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
                ] as CFDictionary)

                let delay = max(0.04, 1.0 / Double(max(fps, 1)))
                let frameProperties = [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFDelayTime: delay,
                        kCGImagePropertyGIFUnclampedDelayTime: delay
                    ]
                ] as CFDictionary
                var colorMapper = ScreenRecordGIFPixels.ColorMapper(palette: palette)
                let progressStride = max(1, spool.frames.count / 100)
                for (index, frame) in spool.frames.enumerated() {
                    try Task.checkCancellation()
                    let added = try autoreleasepool {
                        guard let prepared = ScreenRecordGIFPixels.loadPrepared(from: frame) else {
                            return false
                        }
                        guard let indexedImage = try ScreenRecordGIFPixels.makeIndexedCGImage(
                            prepared,
                            mapper: &colorMapper
                        ) else {
                            return false
                        }
                        CGImageDestinationAddImage(destination, indexedImage, frameProperties)
                        return true
                    }
                    guard added else {
                        throw ExportError.gifFailed
                    }
                    if index % progressStride == 0 || index == spool.frames.count - 1 {
                        let encodedProgress = Double(index + 1) / Double(spool.frames.count)
                        onProgress(0.2 + encodedProgress * 0.8)
                    }
                }
                guard CGImageDestinationFinalize(destination) else {
                    throw ExportError.gifFailed
                }
                try Task.checkCancellation()
                try fileManager.moveItem(at: partialURL, to: url)
            } catch {
                try? fileManager.removeItem(at: partialURL)
                try? fileManager.removeItem(at: url)
                throw error
            }
        }
        try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    static func discardSpool(_ spool: ScreenRecordFrameSpoolResult) async {
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: spool.directory)
        }.value
    }

    enum ExportError: LocalizedError {
        case gifFailed

        var errorDescription: String? {
            switch self {
            case .gifFailed: return L("GIF 编码失败。", "GIF encoding failed.")
            }
        }
    }
}
