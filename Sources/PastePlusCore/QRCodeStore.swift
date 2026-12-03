import AppKit
import CoreImage
import Foundation

public enum QRCodeError: Error, Equatable {
    case emptyContent
    case generationFailed
    case pngEncodingFailed
    case unsafeDirectory
}

public enum QRCodeFactory {
    public static func defaultContent(from record: ClipboardRecord) -> String? {
        switch record.kind {
        case .text:
            return normalizedContent(record.text ?? record.preview).isEmpty ? nil : normalizedContent(record.text ?? record.preview)
        case .link:
            let content = record.urlString ?? record.text ?? record.preview
            return normalizedContent(content).isEmpty ? nil : normalizedContent(content)
        case .image, .file:
            return nil
        }
    }

    public static func record(
        content: String,
        imagePath: String,
        sourceRecordID: UUID?,
        id: UUID = UUID(),
        now: Date = Date()
    ) throws -> QRCodeRecord {
        let normalized = normalizedContent(content)
        guard !normalized.isEmpty else {
            throw QRCodeError.emptyContent
        }
        return QRCodeRecord(
            id: id,
            content: normalized,
            imagePath: imagePath,
            sourceRecordID: sourceRecordID,
            createdAt: now
        )
    }

    public static func normalizedContent(_ content: String) -> String {
        content.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum QRCodeFileStore {
    public static func create(
        content: String,
        sourceRecordID: UUID?,
        directory: URL,
        id: UUID = UUID(),
        now: Date = Date()
    ) throws -> QRCodeRecord {
        if FileManager.default.fileExists(atPath: directory.path) {
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw QRCodeError.unsafeDirectory
            }
        }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
        let fileURL = directory.appendingPathComponent("\(id.uuidString).png")
        let record = try QRCodeFactory.record(
            content: content,
            imagePath: fileURL.path,
            sourceRecordID: sourceRecordID,
            id: id,
            now: now
        )
        let data = try QRCodeImageGenerator.pngData(for: record.content)
        do {
            try data.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path
            )
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            throw error
        }
        return record
    }
}

public enum QRCodeImageGenerator {
    public static func pngData(for content: String, scale: CGFloat = 12) throws -> Data {
        let normalized = QRCodeFactory.normalizedContent(content)
        guard !normalized.isEmpty else {
            throw QRCodeError.emptyContent
        }
        guard let message = normalized.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            throw QRCodeError.generationFailed
        }
        filter.setValue(message, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else {
            throw QRCodeError.generationFailed
        }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else {
            throw QRCodeError.generationFailed
        }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw QRCodeError.pngEncodingFailed
        }
        return png
    }
}
