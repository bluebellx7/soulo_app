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
        self.regions = ScreenTextLayout.separated(regions)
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

    // NLTokenizer may return overlapping ranges for mixed-language OCR text.
    // Reject the split before slicing separators or asking Vision for word boxes.
    // An empty result keeps the original line selectable as one region.
    nonisolated static func validatedWords(_ tokens: [Range<String.Index>], in text: String) -> [Range<String.Index>] {
        var previousEnd = text.startIndex
        for range in tokens {
            guard !range.isEmpty, previousEnd <= range.lowerBound, range.upperBound <= text.endIndex,
                  range.lowerBound.samePosition(in: text) != nil,
                  range.upperBound.samePosition(in: text) != nil else { return [] }
            previousEnd = range.upperBound
        }
        return tokens
    }

    nonisolated private static func screenRegions(in observations: [VNRecognizedTextObservation]) -> [ImageTextRegion] {
        let tokenizer = NLTokenizer(unit: .word)
        return observations.prefix(280).flatMap { observation -> [ImageTextRegion] in
            guard let candidate = observation.topCandidates(1).first, !candidate.string.isEmpty else { return [] }
            let line = candidate.string
            tokenizer.string = line
            let tokens = validatedWords(tokenizer.tokens(for: line.startIndex..<line.endIndex), in: line)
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


enum ScreenTextLayout {
    // Work once on normalized coordinates, never on the gesture/render path. Keep
    // logical order and separators even when the visual order is right-to-left.
    static func separated(_ regions: [ImageTextRegion]) -> [ImageTextRegion] {
        var boxes = regions.map(\.bounds)
        let order = boxes.indices.sorted { boxes[$0].minX < boxes[$1].minX }
        for (position, i) in order.enumerated() {
            for j in order.dropFirst(position + 1) {
                if regions[j].bounds.minX >= boxes[i].maxX { break }
                let a = boxes[i], b = boxes[j]
                let overlap = a.intersection(b)
                guard !overlap.isNull, !overlap.isEmpty else { continue }
                let horizontal = abs(a.midX - b.midX) / max(a.width, b.width)
                let vertical = abs(a.midY - b.midY) / max(a.height, b.height)
                if horizontal >= vertical {
                    let (l, r) = a.midX <= b.midX ? (i, j) : (j, i)
                    let edge = overlap.midX
                    let end = boxes[r].maxX
                    boxes[l].size.width = edge - boxes[l].minX
                    boxes[r].origin.x = edge
                    boxes[r].size.width = end - edge
                } else {
                    let (t, bottom) = a.midY <= b.midY ? (i, j) : (j, i)
                    let edge = overlap.midY
                    let end = boxes[bottom].maxY
                    boxes[t].size.height = edge - boxes[t].minY
                    boxes[bottom].origin.y = edge
                    boxes[bottom].size.height = end - edge
                }
            }
        }
        return regions.indices.map { i in
            ImageTextRegion(text: regions[i].text, separatorBefore: regions[i].separatorBefore, bounds: boxes[i])
        }
    }

    static func outline(_ rect: CGRect) -> CGRect {
        rect.insetBy(dx: min(rect.width * 0.18, 1.25), dy: min(rect.height * 0.18, 1))
    }

    static func hit(_ point: CGPoint, in boxes: [CGRect]) -> Int? {
        if let exact = boxes.firstIndex(where: { $0.contains(point) }) { return exact }
        func distance(_ rect: CGRect) -> CGFloat {
            hypot(max(0, rect.minX - point.x, point.x - rect.maxX),
                  max(0, rect.minY - point.y, point.y - rect.maxY))
        }
        return boxes.indices.filter { distance(boxes[$0]) <= 3 }
            .min { distance(boxes[$0]) < distance(boxes[$1]) }
    }
}
