import Foundation
import ImageIO
import Vision

struct WebComicTextRegion: Sendable {
    enum Background: String, Sendable {
        case light, dark, artwork
    }

    let id: String
    let imageID: String
    let text: String
    let rect: CGRect
    let lineHeight: CGFloat
    let background: Background
    let fillColor: Int?
}

enum WebComicTranslationInput {
    static func isAddress(_ original: String) -> Bool {
        let trimmed = original.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "|")))
        return trimmed.range(of: #"^(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s]*)?$"#,
                             options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func text(_ original: String, source: Locale.Language) -> String? {
        guard !isAddress(original) else { return nil }
        // Sentence casing gives Apple's model the punctuation and casing it
        // normally sees in prose. Keep short titles, initialisms and names as
        // printed when they are the entire region.
        guard source.languageCode?.identifier == "en", original == original.uppercased(),
              original.split(whereSeparator: \.isWhitespace).count >= 3 else { return original }
        let lower = original.lowercased().replacingOccurrences(
            of: #"(?<![\p{L}\p{N}])i(?![\p{L}\p{N}])"#, with: "I", options: .regularExpression
        )
        var startsSentence = true
        return lower.reduce(into: "") { text, character in
            if character.isLetter, startsSentence {
                text.append(contentsOf: character.uppercased())
                startsSentence = false
            } else {
                text.append(character)
                if ".?!…".contains(character) { startsSentence = true }
            }
        }
    }
}

struct WebComicRecognitionBatch: Sendable {
    let regions: [WebComicTextRegion]
    let completedTiles: Int
    let totalTiles: Int
}

@available(iOS 18.0, *)
enum WebComicTextRecognition {
    private struct Line: Equatable {
        let text: String
        let rect: CGRect
        let confidence: Float
        let clippedByTile: Bool
    }

    static func recognize(file: URL, imageID: String, language: String?,
                          onBatch: (@Sendable (WebComicRecognitionBatch) -> Void)? = nil) async throws -> [WebComicTextRegion] {
        guard let image = boundedImage(from: file) else { return [] }
        return try await recognize(image, imageID: imageID, language: language, onBatch: onBatch)
    }

    static func recognize(_ image: CGImage, imageID: String, language: String?,
                          onBatch: (@Sendable (WebComicRecognitionBatch) -> Void)? = nil) async throws -> [WebComicTextRegion] {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let tileHeight = min(1280, image.height)
        let step = tileHeight - min(160, tileHeight / 4)
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeightFraction = 0.0035
        let supported = request.supportedRecognitionLanguages
        let recognitionLanguage = language.flatMap { identifier in
            let hint = Locale.Language(identifier: identifier)
            return supported.first(where: { $0.minimalIdentifier == hint.minimalIdentifier })
                ?? supported.first(where: { $0.languageCode == hint.languageCode })
        }
        if let recognitionLanguage {
            request.recognitionLanguages = [recognitionLanguage]
            if recognitionLanguage.languageCode?.identifier != "en",
               let english = supported.first(where: { $0.languageCode?.identifier == "en" }) {
                request.recognitionLanguages.append(english)
            }
        } else { request.automaticallyDetectsLanguage = true }
        // English correction resolves ambiguous comic glyphs such as an
        // italic capital I, while handling the context of the whole line.
        request.usesLanguageCorrection = recognitionLanguage?.languageCode?.identifier == "en"

        let tileCount = (image.height - tileHeight + step - 1) / step + 1
        let samples = ColorSamples(image)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let regionLimit = 180
        var lines: [Line] = []
        var publishedRegions: [WebComicTextRegion] = []
        for index in 0..<tileCount {
            let top = index * step
            try Task.checkCancellation()
            let crop = CGRect(x: 0, y: top, width: image.width, height: min(tileHeight, image.height - top))
            guard let tile = image.cropping(to: crop) else { continue }
            let observations = try await request.perform(on: tile)
            for observation in observations {
                guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.55,
                      candidate.string.unicodeScalars.contains(where: CharacterSet.letters.contains) else { continue }
                let box = observation.boundingBox.cgRect
                let rect = CGRect(x: box.minX * width, y: crop.minY + (1 - box.maxY) * crop.height,
                                  width: box.width * width, height: box.height * crop.height)
                guard rect.width > 4, rect.height > 4 else { continue }
                let clipped = (crop.minY > 0 && rect.minY - crop.minY < 3)
                    || (crop.maxY < height && crop.maxY - rect.maxY < 3)
                let line = Line(text: candidate.string, rect: rect, confidence: candidate.confidence, clippedByTile: clipped)
                if let index = lines.firstIndex(where: { existing in
                    let overlap = existing.rect.intersection(rect)
                    return !overlap.isNull && overlap.width * overlap.height >= min(
                        existing.rect.width * existing.rect.height, rect.width * rect.height
                    ) * 0.7
                }) {
                    let previous = lines[index]
                    if (previous.clippedByTile && !line.clippedByTile)
                        || (previous.clippedByTile == line.clippedByTile && line.confidence > previous.confidence) {
                        lines[index] = line
                    }
                } else {
                    lines.append(line)
                }
            }
            if let onBatch {
                try Task.checkCancellation()
                let nextTop = CGFloat(top + step)
                let isLastTile = index == tileCount - 1
                let ready = group(lines).filter { dialogue in
                    guard let last = dialogue.last else { return false }
                    // Retain dialogue near the seam long enough to merge the
                    // overlapping observations and any following line.
                    return isLastTile || last.rect.maxY + last.rect.height * 2 <= nextTop
                }
                let batch = ready.prefix(regionLimit - publishedRegions.count).enumerated().map { offset, dialogue in
                    makeRegion(dialogue, index: publishedRegions.count + offset, imageID: imageID, bounds: bounds, samples: samples)
                }
                let readyLines = ready.flatMap { $0 }
                lines.removeAll { readyLines.contains($0) }
                publishedRegions.append(contentsOf: batch)
                let finished = publishedRegions.count == regionLimit
                onBatch(WebComicRecognitionBatch(regions: batch, completedTiles: finished ? tileCount : index + 1,
                                                  totalTiles: tileCount))
                if finished { break }
            }
        }

        if onBatch != nil { return publishedRegions }
        return group(lines).prefix(regionLimit).enumerated().map { index, dialogue in
            makeRegion(dialogue, index: index, imageID: imageID, bounds: bounds, samples: samples)
        }
    }

    private static func makeRegion(_ lines: [Line], index: Int, imageID: String, bounds: CGRect,
                                   samples: ColorSamples?) -> WebComicTextRegion {
        let textBounds = lines.reduce(CGRect.null) { $0.union($1.rect) }
        let lineHeight = lines.reduce(CGFloat(0)) { $0 + $1.rect.height } / CGFloat(lines.count)
        func normalized(_ horizontalPadding: CGFloat, _ verticalPadding: CGFloat) -> CGRect {
            let padded = textBounds.insetBy(dx: -lineHeight * horizontalPadding, dy: -lineHeight * verticalPadding)
                .intersection(bounds)
            return CGRect(x: padded.minX / bounds.width, y: padded.minY / bounds.height,
                          width: padded.width / bounds.width, height: padded.height / bounds.height)
        }
        var rect = normalized(0.35, 0.27)
        var fill = samples?.uniformFill(around: rect)
        // A curved outline can intersect the padded box of a small bubble.
        // Try a second sample that still covers the entire printed line.
        if fill == nil {
            let inset = normalized(0.12, 0.14)
            if let innerFill = samples?.uniformFill(around: inset) {
                rect = inset
                fill = innerFill
            }
        }
        return WebComicTextRegion(
            id: "\(imageID)-\(index)", imageID: imageID, text: dialogueText(lines.map(\.text)),
            rect: rect, lineHeight: lineHeight / bounds.height, background: fill?.background ?? .artwork,
            fillColor: fill?.rgb
        )
    }

    private static func boundedImage(from file: URL) -> CGImage? {
        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard bytes > 0, bytes <= 24 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double,
              width >= 120, height >= 60, width * height <= 120_000_000 else { return nil }
        let scale = min(1, 16_000 / max(width, height), sqrt(16_000_000 / (width * height)))
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(max(width, height) * scale),
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    private static func group(_ lines: [Line]) -> [[Line]] {
        let ordered = lines.sorted { first, second in
            if first.rect.minY == second.rect.minY { return first.rect.minX < second.rect.minX }
            return first.rect.minY < second.rect.minY
        }
        var groups: [[Line]] = []
        for line in ordered {
            let box = line.rect
            let nearest = groups.indices.compactMap { index -> (index: Int, distance: CGFloat)? in
                guard let previous = groups[index].last?.rect, groups[index].count < 12 else { return nil }
                let height = max(previous.height, box.height)
                let sharedWidth = min(previous.maxX, box.maxX) - max(previous.minX, box.minX)
                let gap = box.minY - previous.maxY
                let alignment = min(abs(previous.midX - box.midX), abs(previous.minX - box.minX))
                guard box.midY > previous.midY + height * 0.5,
                      min(previous.height, box.height) >= height * 0.60,
                      gap >= -height * 0.35, gap <= height * 1.05,
                      sharedWidth >= min(previous.width, box.width) * 0.52,
                      alignment <= max(previous.width, box.width) * 0.28 else { return nil }
                return (index, max(0, gap) / height + alignment / max(previous.width, box.width))
            }.min { $0.distance < $1.distance }?.index
            if let nearest { groups[nearest].append(line) }
            else { groups.append([line]) }
        }
        return groups
    }

    static func dialogueText(_ lines: [String]) -> String {
        lines.reduce(into: "") { dialogue, line in
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = text.first else { return }
            if let last = dialogue.last {
                if last == "\u{00AD}" {
                    dialogue.removeLast()
                } else if !(last == "-" && first.isLetter) && !(isEastAsian(last) && isEastAsian(first)) {
                    dialogue.append(" ")
                }
            }
            dialogue.append(text)
        }
    }

    private static func isEastAsian(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            (0x3040...0x30FF).contains(scalar.value) || (0x3400...0x9FFF).contains(scalar.value)
                || (0x3000...0x303F).contains(scalar.value)
        }
    }

    private struct ColorSamples {
        let width: Int
        let height: Int
        let pixels: [UInt8]

        init?(_ image: CGImage) {
            let width = 120
            let height = max(1, min(3_000, image.height * width / image.width))
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = pixels.withUnsafeMutableBytes { storage -> Bool in
                guard let context = CGContext(data: storage.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
                                                  | CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            self.width = width
            self.height = height
            self.pixels = pixels
        }

        func uniformFill(around rect: CGRect) -> (background: WebComicTextRegion.Background, rgb: Int)? {
            var light: [Int] = [], dark: [Int] = [], colors: [Int] = []
            for fraction: CGFloat in [0.15, 0.38, 0.62, 0.85] {
                let x = rect.minX + rect.width * fraction
                let y = rect.minY + rect.height * fraction
                for point in [CGPoint(x: x, y: rect.minY), CGPoint(x: x, y: rect.maxY),
                              CGPoint(x: rect.minX, y: y), CGPoint(x: rect.maxX, y: y)] {
                    let column = min(width - 1, max(0, Int(point.x * CGFloat(width))))
                    let row = min(height - 1, max(0, Int(point.y * CGFloat(height))))
                    let offset = 4 * (row * width + column)
                    if pixels[offset + 3] < 240 { continue }
                    let minimum = min(pixels[offset], pixels[offset + 1], pixels[offset + 2])
                    let maximum = max(pixels[offset], pixels[offset + 1], pixels[offset + 2])
                    let rgb = Int(pixels[offset]) << 16 | Int(pixels[offset + 1]) << 8 | Int(pixels[offset + 2])
                    colors.append(rgb)
                    if minimum >= 214 { light.append(rgb) }
                    if maximum <= 48 { dark.append(rgb) }
                }
            }
            if light.count >= 13 { return (.light, light.sorted()[light.count / 2]) }
            if dark.count >= 13 { return (.dark, dark.sorted()[dark.count / 2]) }
            guard colors.count >= 13 else { return nil }
            let center = colors.sorted()[colors.count / 2]
            let channels = [16, 8, 0]
            let closeColors = colors.filter { color in
                channels.allSatisfy { abs(((color >> $0) & 255) - ((center >> $0) & 255)) <= 18 }
            }
            guard closeColors.count >= 13 else { return nil }
            let luma = 299 * (center >> 16) + 587 * ((center >> 8) & 255) + 114 * (center & 255)
            return (luma >= 145_000 ? .light : .dark, center)
        }
    }
}
