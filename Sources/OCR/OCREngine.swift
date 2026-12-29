import Foundation
import CoreGraphics
import Document

/// Hints passed to an OCR engine. Future fields: PSM (page segmentation
/// mode for Tesseract), max length, character allowlist, etc.
public struct OCRHints: Sendable, Equatable {
    public enum Quality: Sendable, Equatable { case fast, accurate }

    /// BCP-47 language tags, ordered by preference. Vision uses these for
    /// language-corrected recognition; Tesseract uses them to pick a
    /// traineddata file.
    public var languages: [BCP47]
    public var quality: Quality

    public init(languages: [BCP47] = [.en], quality: Quality = .accurate) {
        self.languages = languages
        self.quality = quality
    }
}

/// Where a text observation came from. Vision OCR is the primary
/// source; the embedded PDF text layer fills gaps where Vision is
/// silent (see `Pipeline.EmbeddedTextGapFiller`); Tesseract handles
/// ancient and non-Latin scripts where Vision is weak.
public enum ObservationSource: String, Sendable, Equatable, Codable {
    case vision
    case embedded
    case tesseract
}

/// One recognized text region, with location and confidence. Bounding
/// box uses Vision's normalized [0,1] coordinate system, origin at the
/// lower-left corner of the input image.
public struct TextObservation: Sendable, Equatable, Codable {
    public var text: String
    public var confidence: Double  // 0...1
    public var box: CGRect
    public var source: ObservationSource
    /// Italic detection from the originating engine. Tesseract sets
    /// this when every word in the line is reported as italic by
    /// `TessResultIteratorWordFontAttributes`. Vision can't detect
    /// italics (the API doesn't expose font traits); Vision-sourced
    /// observations leave it false. Reflow propagates the flag into
    /// `InlineRun.isItalic` when every observation in a paragraph
    /// agrees.
    public var isItalic: Bool
    /// Bold detection. Same posture as `isItalic` — set only by
    /// engines that surface per-word font traits.
    public var isBold: Bool
    /// Where the line is set in fixed-width type. Known only for text
    /// read from a PDF's own text layer.
    public var fixedPitch: FixedPitch?

    public init(
        text: String,
        confidence: Double,
        box: CGRect,
        source: ObservationSource = .vision,
        isItalic: Bool = false,
        isBold: Bool = false,
        fixedPitch: FixedPitch? = nil
    ) {
        self.text = text
        self.confidence = confidence
        self.box = box
        self.source = source
        self.isItalic = isItalic
        self.isBold = isBold
        self.fixedPitch = fixedPitch
    }

    /// True when the whole line is code.
    public var isCodeLine: Bool {
        if case .line = fixedPitch { return true }
        return false
    }
}

extension CGRect {
    /// True when two text boxes cover the same stretch of the same
    /// printed line: they share at least `verticalThreshold` of the
    /// shorter box's height *and* some width. Height alone isn't
    /// enough — on a two-column page every line has a neighbour at the
    /// same height in the other column.
    public func coversSameText(
        as other: CGRect,
        verticalThreshold: CGFloat,
        horizontalThreshold: CGFloat = 0.1
    ) -> Bool {
        let minHeight = Swift.min(height, other.height)
        let minWidth = Swift.min(width, other.width)
        guard minHeight > 0, minWidth > 0 else { return false }
        let sharedHeight = Swift.min(maxY, other.maxY) - Swift.max(minY, other.minY)
        let sharedWidth = Swift.min(maxX, other.maxX) - Swift.max(minX, other.minX)
        return sharedHeight >= verticalThreshold * minHeight
            && sharedWidth >= horizontalThreshold * minWidth
    }
}

public struct OCRResult: Sendable, Equatable {
    /// Concatenation of all observations in reading order, joined by `\n`.
    public var text: String
    /// Mean confidence across observations. 0...1. NaN if no observations.
    public var meanConfidence: Double
    public var observations: [TextObservation]

    public init(text: String, meanConfidence: Double, observations: [TextObservation]) {
        self.text = text
        self.meanConfidence = meanConfidence
        self.observations = observations
    }
}

/// The seam every OCR engine implements. Per the plan, this is the type
/// that everything routes through — Apple Vision today, Tesseract in
/// Phase 3, transformer-OCR if needed later. Adding a new backend only
/// requires conforming to this protocol.
public protocol OCREngine: Sendable {
    func recognize(image: CGImage, hints: OCRHints) async throws -> OCRResult
}

/// One word and where it stands on the page, in `TextObservation`'s
/// coordinates.
public struct ReadWord: Sendable, Equatable {
    public var text: String
    public var box: CGRect

    public init(text: String, box: CGRect) {
        self.text = text
        self.box = box
    }
}

/// An engine that can say where each word stands, for proofreading and
/// for finding what stands beside a word.
public protocol WordReader: Sendable {
    /// The words of each line, left to right.
    func readWords(image: CGImage, hints: OCRHints) async throws -> [[ReadWord]]
}
