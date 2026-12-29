import Foundation
import CoreGraphics
import Vision
import Document

/// A table read from a page image. Boxes use the same normalized,
/// bottom-left coordinates as `TextObservation`.
public struct RecognizedTable: Sendable, Equatable {
    public struct Cell: Sendable, Equatable {
        /// Printed lines of the cell, top to bottom. Empty for a blank cell.
        public var lines: [String]
        public var box: CGRect
        /// Rows and columns the cell covers. Wider than one for merged cells.
        public var rows: ClosedRange<Int>
        public var columns: ClosedRange<Int>

        public init(
            lines: [String], box: CGRect,
            rows: ClosedRange<Int>, columns: ClosedRange<Int>
        ) {
            self.lines = lines
            self.box = box
            self.rows = rows
            self.columns = columns
        }
    }

    public var box: CGRect
    /// Every cell once, in reading order.
    public var cells: [Cell]

    public init(box: CGRect, cells: [Cell]) {
        self.box = box
        self.cells = cells
    }
}

/// Finds tables on a page image without a layout model.
public protocol TableReader: Sendable {
    func tables(in image: CGImage, languages: [BCP47]) async throws -> [RecognizedTable]
}

/// Apple's structured document reader (`RecognizeDocumentsRequest`),
/// built into macOS 26.
///
/// Humanist uses its tables and, for benchmarks, its lines. Its
/// paragraphs, title and lists are left alone. On test pages paragraphs
/// were split after an indented first line, the title was whatever
/// line came first, and footnotes were reported as a numbered list.
public struct AppleDocumentReader: TableReader {
    public init() {}

    public func tables(
        in image: CGImage, languages: [BCP47]
    ) async throws -> [RecognizedTable] {
        try await read(image, languages: languages).flatMap { observation in
            observation.document.tables.map(Self.table)
        }
    }

    /// Every line on the page, in the reader's own order.
    func lines(in image: CGImage, languages: [BCP47]) async throws -> [TextObservation] {
        try await read(image, languages: languages).flatMap { observation in
            observation.document.text.lines.compactMap { line in
                guard let best = line.topCandidates(1).first else { return nil }
                return TextObservation(
                    text: best.string,
                    confidence: Double(best.confidence),
                    box: line.boundingRegion.boundingBox.cgRect
                )
            }
        }
    }

    /// Empty when the reader doesn't know one of the languages: it
    /// would read the page as if it were in another script.
    private func read(
        _ image: CGImage, languages: [BCP47]
    ) async throws -> [DocumentObservation] {
        var request = RecognizeDocumentsRequest()
        guard let matched = Self.match(
            languages, to: request.supportedRecognitionLanguages
        ) else { return [] }
        request.textRecognitionOptions.recognitionLanguages = matched
        request.textRecognitionOptions.useLanguageCorrection = true
        return try await request.perform(on: image)
    }

    /// The reader lists regional codes such as `en-US`, while books are
    /// tagged `en`. Nil when any language has no match.
    static func match(
        _ languages: [BCP47], to supported: [Locale.Language]
    ) -> [Locale.Language]? {
        var out: [Locale.Language] = []
        for language in languages {
            let wanted = Locale.Language(identifier: language.rawValue)
            guard let found = supported.first(where: { $0 == wanted })
                ?? supported.first(where: { $0.languageCode == wanted.languageCode })
            else { return nil }
            if !out.contains(found) { out.append(found) }
        }
        return out.isEmpty ? nil : out
    }

    private static func table(
        _ table: DocumentObservation.Container.Table
    ) -> RecognizedTable {
        var cells: [RecognizedTable.Cell] = []
        for cell in table.rows.joined() {
            // A merged cell must be counted once even if it is listed
            // under every row it covers.
            guard !cells.contains(where: {
                $0.rows.lowerBound == cell.rowRange.lowerBound
                    && $0.columns.lowerBound == cell.columnRange.lowerBound
            }) else { continue }
            cells.append(RecognizedTable.Cell(
                lines: cell.content.text.lines.map(\.transcript),
                box: cell.content.boundingRegion.boundingBox.cgRect,
                rows: cell.rowRange,
                columns: cell.columnRange
            ))
        }
        return RecognizedTable(box: table.boundingRegion.boundingBox.cgRect, cells: cells)
    }
}

/// `AppleDocumentReader` as a line-by-line OCR engine, so its accuracy
/// can be scored against the other engines.
///
/// Not used for conversions: its confidence stays near 0.6 to 0.7 even
/// for perfect text, so the per-region cascade would re-read every page.
public struct AppleDocumentOCREngine: OCREngine {
    public init() {}

    public func recognize(image: CGImage, hints: OCRHints) async throws -> OCRResult {
        let lines = try await AppleDocumentReader()
            .lines(in: image, languages: hints.languages)
        return OCRResult(
            text: lines.map(\.text).joined(separator: "\n"),
            meanConfidence: lines.isEmpty
                ? .nan
                : lines.map(\.confidence).reduce(0, +) / Double(lines.count),
            observations: lines
        )
    }
}
