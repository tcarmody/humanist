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
    /// the other extractors, and nil when half or more of the cells are
    /// blank: on scans, that means the columns were found wrongly.
    static func rows(from table: RecognizedTable) -> [[TableCell]]? {
        guard let lastRow = table.cells.map(\.rows.upperBound).max(),
              let lastColumn = table.cells.map(\.columns.upperBound).max(),
              lastRow + 1 >= TableHeuristic.minRows,
              lastColumn + 1 >= TableHeuristic.minCols,
              table.cells.filter({ $0.lines.isEmpty }).count * 2 < table.cells.count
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

    /// The lines outside every table.
    static func prose(
        in observations: [TextObservation], tables: [PageTable]
    ) -> [TextObservation] {
        observations.filter { line in !tables.contains { covers($0.box, line) } }
    }

    /// Reflow a page's lines with each table and figure in its place.
    /// Lines inside a table are left out, because its cells already hold
    /// their text. So is a figure that is a picture of a table.
    static func reflow(
        _ observations: [TextObservation], tables: [PageTable],
        figures: [(block: Block, box: CGRect)] = []
    ) -> [Block] {
        var placed = ParagraphReflow().reflowWithBoxes(prose(in: observations, tables: tables))
        let objects = tables.map { table -> (block: Block, box: CGRect) in
            (.table(rows: table.rows, caption: []), table.box)
        } + figures.filter { figure in
            !tables.contains {
                $0.box.contains(CGPoint(x: figure.box.midX, y: figure.box.midY))
            }
        }
        for object in objects.sorted(by: { $0.box.midY > $1.box.midY }) {
            // Blocks in another column don't say where the object goes.
            let sameColumn = placed.indices.filter { i in
                let box = placed[i].bbox
                return min(box.maxX, object.box.maxX) > max(box.minX, object.box.minX)
            }
            let next = sameColumn.first { placed[$0].bbox.midY < object.box.midY }
            let index = next ?? sameColumn.last.map { $0 + 1 } ?? placed.count
            placed.insert((object.block, object.box), at: index)
        }
        return placed.map(\.block)
    }
}

/// Reads the tables on a page twice: once to find them, then each one
/// again from an enlarged crop. On old scans the second reading got more
/// than twice as many cells right.
struct PageTableReader {
    let reader: any TableReader
    let languages: [BCP47]

    /// Border kept around a table, as a fraction of the page.
    static let margin: CGFloat = 0.02
    static let enlargement: CGFloat = 2
    /// Limits memory for a table that fills a large page.
    static let maxPixels: CGFloat = 8000

    /// A failed read means no tables, and the text still comes through
    /// as paragraphs.
    func tables(
        in image: CGImage, observations: [TextObservation]
    ) async -> [PageTable] {
        let found = (try? await reader.tables(in: image, languages: languages)) ?? []
        var out: [PageTable] = []
        for first in found {
            let best = await reread(first, in: image) ?? first
            guard let table = PageTable(best, observations: observations) else { continue }
            // Two crops can show the same table.
            let isRepeat = out.contains { kept in
                kept.box.contains(CGPoint(x: table.box.midX, y: table.box.midY))
                    || table.box.contains(CGPoint(x: kept.box.midX, y: kept.box.midY))
            }
            if !isRepeat { out.append(table) }
        }
        return out
    }

    /// Nil when the crop shows no table.
    private func reread(
        _ table: RecognizedTable, in image: CGImage
    ) async -> RecognizedTable? {
        let size = CGSize(width: image.width, height: image.height)
        let page = CGRect(origin: .zero, size: size)
        let wanted = table.box.insetBy(dx: -Self.margin, dy: -Self.margin)
        // Pixels count from the top, normalized boxes from the bottom.
        let pixels = CGRect(
            x: wanted.minX * size.width, y: (1 - wanted.maxY) * size.height,
            width: wanted.width * size.width, height: wanted.height * size.height
        ).integral.intersection(page)
        guard !pixels.isEmpty,
              let crop = image.cropping(to: pixels),
              let enlarged = Self.enlarge(crop),
              let tables = try? await reader.tables(in: enlarged, languages: languages),
              let largest = tables.max(by: {
                  $0.box.width * $0.box.height < $1.box.width * $1.box.height
              })
        else { return nil }
        let area = CGRect(
            x: pixels.minX / size.width, y: 1 - pixels.maxY / size.height,
            width: pixels.width / size.width, height: pixels.height / size.height
        )
        return largest.placed(in: area)
    }

    private static func enlarge(_ image: CGImage) -> CGImage? {
        let longest = CGFloat(max(image.width, image.height))
        let scale = min(enlargement, maxPixels / longest)
        guard scale > 1 else { return image }
        let width = Int(CGFloat(image.width) * scale)
        let height = Int(CGFloat(image.height) * scale)
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

extension RecognizedTable {
    /// The table in page coordinates, when it was read from a crop
    /// that covers `area` of the page.
    func placed(in area: CGRect) -> RecognizedTable {
        func place(_ box: CGRect) -> CGRect {
            CGRect(
                x: area.minX + box.minX * area.width,
                y: area.minY + box.minY * area.height,
                width: box.width * area.width, height: box.height * area.height
            )
        }
        var out = self
        out.box = place(box)
        for i in out.cells.indices { out.cells[i].box = place(cells[i].box) }
        return out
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
