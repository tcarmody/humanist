import Foundation
import CoreGraphics
import Document
import OCR

/// A table on a page that has no layout regions, which is every scanned
/// page when Surya isn't installed.
public struct PageTable: Sendable, Equatable, Codable {
    /// Normalized page coordinates, bottom-left origin.
    public let box: CGRect
    public let rows: [[TableCell]]

    public init(box: CGRect, rows: [[TableCell]]) {
        self.box = box
        self.rows = rows
    }

    // MARK: - Building

    /// Longest average cell, in characters, that still looks like a
    /// table. Columns of running prose are far above this.
    static let maxAverageCellLength = 120
    /// The cells must hold at least this share of the text the page OCR
    /// found in the same place, or replacing it would lose words.
    static let minTextShare = 0.7

    /// Nil when the grid is too small, looks like prose set in columns,
    /// or holds clearly less text than the page OCR found there.
    init?(_ table: RecognizedTable, observations: [TextObservation]) {
        guard let rows = Self.rows(from: table) else { return nil }
        let cellLengths = table.cells
            .map { Self.length(of: $0.lines.joined()) }
            .filter { $0 > 0 }
        let total = cellLengths.reduce(0, +)
        guard total > 0, total <= Self.maxAverageCellLength * cellLengths.count
        else { return nil }
        let box = table.cells.map(\.box).reduce(table.box) { $0.union($1) }
        let replaced = observations
            .filter { Self.covers(box, $0) }
            .reduce(0) { $0 + Self.length(of: $1.text) }
        guard Double(total) >= Self.minTextShare * Double(replaced) else { return nil }
        self.init(box: box, rows: rows)
    }

    /// Rows ready for `Block.table`. Nil below 2 × 2, the same floor as
    /// the other extractors.
    static func rows(from table: RecognizedTable) -> [[TableCell]]? {
        guard let lastRow = table.cells.map(\.rows.upperBound).max(),
              let lastColumn = table.cells.map(\.columns.upperBound).max(),
              lastRow + 1 >= TableHeuristic.minRows,
              lastColumn + 1 >= TableHeuristic.minCols
        else { return nil }
        let hasHeader = Self.hasHeaderRow(table)
        return (0...lastRow).map { row in
            table.cells
                .filter { $0.rows.lowerBound == row }
                .sorted { $0.columns.lowerBound < $1.columns.lowerBound }
                .map { cell in
                    let text = cell.lines.reduce("") { Dehyphenation.join($0, $1) }
                    return TableCell(
                        runs: text.isEmpty ? [] : [InlineRun(text)],
                        isHeader: hasHeader && row == 0,
                        rowspan: cell.rows.count,
                        colspan: cell.columns.count
                    )
                }
        }
    }

    /// The reader doesn't say which cells are headings. Labels over a
    /// column of figures are a safe sign: no figure in the first row,
    /// and figures below it.
    private static func hasHeaderRow(_ table: RecognizedTable) -> Bool {
        func isFigure(_ cell: RecognizedTable.Cell) -> Bool {
            let text = cell.lines.joined(separator: " ")
            let digits = text.filter(\.isNumber).count
            return digits > 0 && digits >= text.filter(\.isLetter).count
        }
        let first = table.cells.filter { $0.rows.lowerBound == 0 }
        return first.contains { !$0.lines.isEmpty }
            && !first.contains(where: isFigure)
            && table.cells.contains { $0.rows.lowerBound > 0 && isFigure($0) }
    }

    private static func length(of text: String) -> Int {
        text.filter { !$0.isWhitespace }.count
    }

    private static func covers(_ box: CGRect, _ line: TextObservation) -> Bool {
        box.insetBy(dx: -0.005, dy: -0.005)
            .contains(CGPoint(x: line.box.midX, y: line.box.midY))
    }

    // MARK: - Reflow

    /// Reflow a page's lines with each table in its place. Lines inside
    /// a table are left out, because its cells already hold their text.
    static func reflow(
        _ observations: [TextObservation], tables: [PageTable]
    ) -> [Block] {
        guard !tables.isEmpty else { return ParagraphReflow().reflow(observations) }
        let prose = observations.filter { line in
            !tables.contains { covers($0.box, line) }
        }
        var placed = ParagraphReflow().reflowWithBoxes(prose)
        for table in tables.sorted(by: { $0.box.midY > $1.box.midY }) {
            // Blocks in another column don't say where the table goes.
            let sameColumn = placed.indices.filter { i in
                let box = placed[i].bbox
                return min(box.maxX, table.box.maxX) > max(box.minX, table.box.minX)
            }
            let next = sameColumn.first { placed[$0].bbox.midY < table.box.midY }
            let index = next ?? sameColumn.last.map { $0 + 1 } ?? placed.count
            placed.insert((.table(rows: table.rows, caption: []), table.box), at: index)
        }
        return placed.map(\.block)
    }
}

/// Reads one `.table` region with Apple's document reader. Backs up
/// Surya and the cloud extractors when they find no table in a region.
struct AppleTableExtractor: TableExtractor {
    let reader: any TableReader
    let languages: [BCP47]

    func extract(
        pageImage: CGImage,
        regionBox: CGRect,
        observations: [TextObservation],
        stagingDir: URL,
        pageIndex: Int,
        regionIndex: Int
    ) async -> [[TableCell]]? {
        guard let crop = RegionCascade.cropImage(pageImage, to: regionBox),
              let tables = try? await reader.tables(in: crop, languages: languages),
              // Two grids in one region means the split is a guess, and
              // keeping only one would lose text.
              tables.count == 1
        else { return nil }
        return PageTable.rows(from: tables[0])
    }
}
