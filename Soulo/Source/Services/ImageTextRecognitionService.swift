import NaturalLanguage
import UIKit
import Vision
import VisionKit

struct ImageTextRegion {
    let text: String
    let separatorBefore: String
    let bounds: CGRect
}

struct ImageTextRecognitionResult: Identifiable {
    let id = UUID()
    let image: UIImage
    let text: String
    let sourceURL: URL
    let isScreenCapture: Bool
    let screenFrame: CGRect?
    let regions: [ImageTextRegion]

    init(image: UIImage, text: String, sourceURL: URL, isScreenCapture: Bool = false,
         screenFrame: CGRect? = nil, regions: [ImageTextRegion] = []) {
        self.image = image
        self.text = text
        self.sourceURL = sourceURL
        self.isScreenCapture = isScreenCapture
        self.screenFrame = screenFrame
        self.regions = regions
    }
}

enum ImageTextRecognitionError: LocalizedError {
    case unavailable
    case noText

    var errorDescription: String? {
        switch self {
        case .unavailable: return AppLocalization.string("image_text_unavailable")
        case .noText: return AppLocalization.string("image_text_none")
        }
    }
}

enum ImageTextRecognitionService {
    static func recognize(_ image: UIImage, sourceURL: URL, isScreenCapture: Bool = false,
                          screenFrame: CGRect? = nil) async throws -> ImageTextRecognitionResult {
        let transcript: String
        var regions: [ImageTextRegion] = []
        if !isScreenCapture && ImageAnalyzer.isSupported {
            let analyzer = ImageAnalyzer()
            var configuration = ImageAnalyzer.Configuration([.text, .machineReadableCode])
            configuration.locales = Array(Locale.preferredLanguages.prefix(4))
            transcript = try await analyzer.analyze(image, configuration: configuration).transcript
        } else {
            guard let cgImage = image.cgImage else { throw ImageTextRecognitionError.unavailable }
            (transcript, regions) = try await Task.detached(priority: .userInitiated) {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.automaticallyDetectsLanguage = true
                try VNImageRequestHandler(cgImage: cgImage).perform([request])
                let observations = request.results ?? []
                let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                return (lines.joined(separator: "\n"), isScreenCapture ? screenRegions(in: observations) : [])
            }.value
        }
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ImageTextRecognitionError.noText }
        return ImageTextRecognitionResult(image: image, text: text, sourceURL: sourceURL, isScreenCapture: isScreenCapture,
                                          screenFrame: screenFrame, regions: regions)
    }

    nonisolated private static func screenRegions(in observations: [VNRecognizedTextObservation]) -> [ImageTextRegion] {
        let tokenizer = NLTokenizer(unit: .word)
        return observations.prefix(280).flatMap { observation -> [ImageTextRegion] in
            guard let candidate = observation.topCandidates(1).first, !candidate.string.isEmpty else { return [] }
            let line = candidate.string
            tokenizer.string = line
            let tokens = tokenizer.tokens(for: line.startIndex..<line.endIndex)
            let words = tokens.indices.compactMap { index -> ImageTextRegion? in
                let range = tokens[index]
                guard let word = try? candidate.boundingBox(for: range), !word.boundingBox.isEmpty else { return nil }
                let preceding = index == 0 ? line.startIndex : tokens[index - 1].upperBound
                let separator = index == 0 ? "\n" + line[preceding..<range.lowerBound]
                    : String(line[preceding..<range.lowerBound])
                let ending = index == tokens.count - 1 ? line[range.upperBound...] : ""
                return ImageTextRegion(text: String(line[range]) + ending, separatorBefore: separator,
                                       bounds: viewBounds(word.boundingBox))
            }
            if words.count == tokens.count, !words.isEmpty { return words }
            return [ImageTextRegion(text: line, separatorBefore: "\n", bounds: viewBounds(observation.boundingBox))]
        }
    }

    nonisolated private static func viewBounds(_ normalized: CGRect) -> CGRect {
        CGRect(x: normalized.minX, y: 1 - normalized.maxY, width: normalized.width, height: normalized.height)
    }
}

extension Notification.Name {
    static let imageTextRecognitionCompleted = Notification.Name("soulo.imageTextRecognitionCompleted")
    static let imageTextRecognitionFailed = Notification.Name("soulo.imageTextRecognitionFailed")
}
