import CoreGraphics
import PastePlusCore
import Vision

/// Estimates vertical viewport motion with region consensus so fixed headers or animated areas
/// cannot dominate a single whole-frame registration result.
enum ScrollingCaptureVisionAligner {
    private struct Translation {
        var x: CGFloat
        var y: CGFloat
        var confidence: Float
    }

    private static let comparisonBandCount = 5
    private static let minimumBandHeight = 80
    private static let agreementTolerance: CGFloat = 3
    private static let maximumHorizontalMovement: CGFloat = 3
    private static let validatedBandConfidence: Float = 0.8
    private static let fullFrameConfidence: Float = 0.9

    static func alignment(
        previous: ScrollingCapturePixelBuffer,
        next: ScrollingCapturePixelBuffer
    ) -> ScrollingCaptureAlignment? {
        guard previous.width == next.width,
              previous.height == next.height,
              let previousImage = ScrollingCaptureImageBridge.cgImage(from: previous),
              let nextImage = ScrollingCaptureImageBridge.cgImage(from: next) else {
            return nil
        }

        let frameHeight = CGFloat(next.height)
        let bandTranslations = comparisonBands(width: next.width, height: next.height).compactMap {
            rect -> Translation? in
            guard let previousBand = previousImage.cropping(to: rect),
                  let nextBand = nextImage.cropping(to: rect),
                  let translation = translation(from: nextBand, to: previousBand),
                  isValid(translation, frameHeight: frameHeight) else {
                return nil
            }
            return translation
        }

        let resolved: Translation?
        if let consensus = bestConsensus(in: bandTranslations, minimumCount: 4) {
            resolved = average(consensus)
        } else {
            let fullFrame = translation(from: nextImage, to: previousImage)
            resolved = resolveFallback(
                bandTranslations: bandTranslations,
                fullFrame: fullFrame,
                frameHeight: frameHeight
            )
        }

        guard let resolved, isValid(resolved, frameHeight: frameHeight) else { return nil }
        let rows = Int(resolved.y.rounded())
        let minimumNovelRows = max(
            2,
            Int((Double(next.height) * ScrollingCapturePolicy.minNovelFraction).rounded(.up))
        )

        if rows >= minimumNovelRows {
            return .extendDown(novelRows: rows)
        }
        if rows <= -minimumNovelRows {
            return .extendUp(novelRows: abs(rows))
        }
        return ScrollingCaptureDiff.areNearlyIdentical(previous, next) ? .identical : .contained
    }

    private static func comparisonBands(width: Int, height: Int) -> [CGRect] {
        guard width > 0, height > 0 else { return [] }
        let bandHeight = min(height, max(minimumBandHeight, height / 3))
        let maximumY = max(0, height - bandHeight)
        guard maximumY > 0 else {
            return [CGRect(x: 0, y: 0, width: width, height: bandHeight)]
        }

        return (0..<comparisonBandCount).map { index in
            let y = CGFloat(maximumY) * CGFloat(index) / CGFloat(comparisonBandCount - 1)
            return CGRect(x: 0, y: y.rounded(), width: CGFloat(width), height: CGFloat(bandHeight))
        }
    }

    private static func resolveFallback(
        bandTranslations: [Translation],
        fullFrame: Translation?,
        frameHeight: CGFloat
    ) -> Translation? {
        let validBands = bandTranslations.filter { isValid($0, frameHeight: frameHeight) }
        guard let fullFrame,
              isValid(fullFrame, frameHeight: frameHeight) else {
            return nil
        }

        if fullFrame.confidence >= validatedBandConfidence,
           let partial = bestConsensus(in: validBands, minimumCount: 3),
           let bandAverage = average(partial),
           abs(bandAverage.y - fullFrame.y) <= agreementTolerance {
            return Translation(
                x: bandAverage.x,
                y: bandAverage.y,
                confidence: min(bandAverage.confidence, fullFrame.confidence)
            )
        }

        return fullFrame.confidence >= fullFrameConfidence ? fullFrame : nil
    }

    private static func bestConsensus(
        in translations: [Translation],
        minimumCount: Int
    ) -> [Translation]? {
        var best: [Translation] = []
        for translation in translations {
            let group = translations.filter {
                abs($0.y - translation.y) <= agreementTolerance
                    && abs($0.x - translation.x) <= agreementTolerance
            }
            if group.count > best.count {
                best = group
            }
        }
        return best.count >= minimumCount ? best : nil
    }

    private static func average(_ translations: [Translation]) -> Translation? {
        guard !translations.isEmpty else { return nil }
        let count = CGFloat(translations.count)
        return Translation(
            x: translations.reduce(0) { $0 + $1.x } / count,
            y: translations.reduce(0) { $0 + $1.y } / count,
            confidence: translations.reduce(0) { $0 + $1.confidence } / Float(translations.count)
        )
    }

    private static func isValid(_ translation: Translation, frameHeight: CGFloat) -> Bool {
        let maximumVerticalMovement = frameHeight * ScrollingCapturePolicy.maxNovelFraction
        return abs(translation.x) <= maximumHorizontalMovement
            && abs(translation.y) <= maximumVerticalMovement
    }

    private static func translation(from current: CGImage, to previous: CGImage) -> Translation? {
        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: previous)
        let handler = VNImageRequestHandler(cgImage: current)
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first else {
            return nil
        }
        return Translation(
            x: observation.alignmentTransform.tx,
            y: observation.alignmentTransform.ty,
            confidence: observation.confidence
        )
    }
}
