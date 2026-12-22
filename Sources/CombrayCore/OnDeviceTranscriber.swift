import Foundation
import ImageIO
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Transcribes letter photos entirely on this Mac — no network, no account.
///
/// 1. **Reading**: Apple's Vision handwriting/text recognizer reads each page. Its output is kept
///    verbatim as the transcription; low-confidence lines become `uncertain_spans`, so they show up
///    in the existing questionable-readings review.
/// 2. **Metadata** (title, sender, recipients, date, summary…): Apple's on-device foundation model
///    (macOS 26+, Apple Intelligence on) fills these from the text. Without it, simple heuristics
///    fill what they can (salutation, sign-off, first written date).
public struct OnDeviceTranscriber: Sendable {
    public init() {}

    /// Vision confidence below which a line is flagged for review.
    static let uncertainBelow: Float = 0.5

    public func transcribe(imageURLs: [URL]) async throws -> TranscriptionResult {
        var pages: [String] = []
        var uncertain: [TranscriptionResult.UncertainSpan] = []
        for url in imageURLs {
            let lines = try Self.recognize(url)
            pages.append(Self.layout(lines))
            for l in lines where l.confidence < Self.uncertainBelow {
                var s = TranscriptionResult.UncertainSpan()
                s.text = l.text
                s.reason = "Low-confidence on-device reading"
                uncertain.append(s)
            }
        }
        let text = pages.filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !text.isEmpty else { throw OnDeviceError.nothingRead }

        var r = await Self.modelMetadata(text) ?? Self.heuristicMetadata(text)
        r.transcription = text
        r.uncertain_spans = uncertain
        return r
    }

    // MARK: - Reading

    struct Line { var text: String; var confidence: Float; var box: CGRect }

    static func recognize(_ url: URL) throws -> [Line] {
        guard let image = uprightImage(url) else { throw OnDeviceError.unreadableImage(url.lastPathComponent) }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate          // the handwriting-capable model
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            return Line(text: top.string, confidence: top.confidence, box: obs.boundingBox)
        }
    }

    /// Decodes HEIC/JPEG/PNG with EXIF orientation applied (iPhone photos are often stored rotated).
    static func uprightImage(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// Orders lines top-to-bottom (Vision's origin is bottom-left) and inserts a blank line where the
    /// vertical gap is clearly larger than a normal line step — a paragraph break.
    static func layout(_ lines: [Line]) -> String {
        let sorted = lines.sorted { $0.box.maxY != $1.box.maxY ? $0.box.maxY > $1.box.maxY : $0.box.minX < $1.box.minX }
        guard !sorted.isEmpty else { return "" }
        let heights = sorted.map(\.box.height).sorted()
        let typical = heights[heights.count / 2]
        var out = sorted[0].text
        for i in 1..<sorted.count {
            let gap = sorted[i - 1].box.minY - sorted[i].box.maxY
            out += gap > typical * 1.2 ? "\n\n" : "\n"
            out += sorted[i].text
        }
        return out
    }

    // MARK: - Metadata via Apple's on-device model

    static func modelMetadata(_ text: String) async -> TranscriptionResult? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return await AppleModelMetadata.extract(text)
        }
        #endif
        return nil
    }

    // MARK: - Metadata via heuristics (no model available)

    static func heuristicMetadata(_ text: String) -> TranscriptionResult {
        var r = TranscriptionResult()
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }

        // Salutation → recipient ("Dear Anne," / "My dearest Tom").
        if let first = lines.prefix(4).first(where: { $0.lowercased().hasPrefix("dear") || $0.lowercased().hasPrefix("my dear") }) {
            let name = first.replacingOccurrences(of: #"^(?i)(my\s+)?dear(est)?\s+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!:"))
            if !name.isEmpty, name.split(separator: " ").count <= 4 { r.recipients = [name]; r.document_type = "letter" }
        }

        // Sign-off → sender: the short line after "Love," / "Yours," / "With love" …
        let signoffs = ["love", "yours", "with love", "all my love", "regards", "best wishes", "affectionately", "sincerely", "fondly", "much love"]
        if let i = lines.lastIndex(where: { l in
            let low = l.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!"))
            return signoffs.contains { low == $0 || low.hasPrefix($0 + " ") || low.hasSuffix(" " + $0) }
        }), i + 1 < lines.count, lines[i + 1].split(separator: " ").count <= 3 {
            r.sender = lines[i + 1].trimmingCharacters(in: CharacterSet(charactersIn: " ,.!x"))
        }

        // First date written on the page.
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
           let m = detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(m.range, in: text) {
            r.date.value = String(text[range])
            r.date.source = DateSource.written.rawValue
            r.date.confidence = Confidence.low.rawValue
        }
        return r
    }
}

public enum OnDeviceError: LocalizedError {
    case nothingRead
    case unreadableImage(String)
    public var errorDescription: String? {
        switch self {
        case .nothingRead: return "No writing could be read on this Mac. Try a sharper, well-lit photo, or use Claude."
        case .unreadableImage(let name): return "Couldn't open the image \(name)."
        }
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
enum AppleModelMetadata {
    @Generable
    struct Fields {
        @Guide(description: "A short title, e.g. 'Letter from Anne to Tom'")
        var title: String
        @Guide(description: "letter, postcard, note, card, list, or other")
        var documentType: String
        @Guide(description: "Two or three sentences summarising the document")
        var summary: String
        @Guide(description: "Who wrote it, as signed; empty if unknown")
        var sender: String
        @Guide(description: "Who it is addressed to; empty list if unknown")
        var recipients: [String]
        @Guide(description: "The date exactly as written on the document; empty if none")
        var writtenDate: String
        @Guide(description: "Other people named in the text")
        var peopleMentioned: [String]
        @Guide(description: "Where it was written, if stated; empty otherwise")
        var location: String
        @Guide(description: "Up to three short, striking sentences quoted exactly")
        var notableQuotes: [String]
    }

    static func extract(_ text: String) async -> TranscriptionResult? {
        guard case .available = SystemLanguageModel.default.availability else { return nil }
        let session = LanguageModelSession(instructions: """
            You catalogue transcribed handwritten letters for a private archive. Read the \
            transcription and fill in the fields. Use only what the text says; leave a field empty \
            rather than guess. The transcription may contain recognition errors.
            """)
        // The on-device context is small; metadata only needs the opening and the sign-off.
        let clipped = text.count > 6000 ? String(text.prefix(4000)) + "\n…\n" + String(text.suffix(2000)) : text
        guard let fields = try? await session.respond(to: "Transcription:\n\(clipped)", generating: Fields.self).content
        else { return nil }

        var r = TranscriptionResult()
        r.title = fields.title
        r.document_type = fields.documentType
        r.summary = fields.summary
        r.sender = fields.sender
        r.recipients = fields.recipients
        if !fields.writtenDate.isEmpty {
            r.date.value = fields.writtenDate
            r.date.source = DateSource.written.rawValue
            r.date.confidence = Confidence.medium.rawValue
        }
        r.people_mentioned = fields.peopleMentioned
        r.meta.location = fields.location
        r.notable_quotes = fields.notableQuotes
        return r
    }
}
#endif
