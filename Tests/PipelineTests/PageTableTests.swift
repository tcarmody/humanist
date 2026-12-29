import XCTest
import CoreText
import Document
import OCR
import PDFIngest
@testable import Pipeline

/// Tables from Apple's document reader, on pages without a layout model.
final class PageTableTests: XCTestCase {

    private func line(
        _ text: String, x: CGFloat = 0.1, y: CGFloat, width: CGFloat = 0.8
    ) -> TextObservation {
        TextObservation(
            text: text, confidence: 0.9,
            box: CGRect(x: x, y: y, width: width, height: 0.02)
        )
    }

    /// Evenly spaced grid filling `box`.
    private func table(
        _ grid: [[String]],
        in box: CGRect = CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.2)
    ) -> RecognizedTable {
        let height = box.height / CGFloat(grid.count)
        let width = box.width / CGFloat(grid[0].count)
        var cells: [RecognizedTable.Cell] = []
        for (r, row) in grid.enumerated() {
            for (c, text) in row.enumerated() {
                cells.append(.init(
                    lines: text.isEmpty ? [] : text.components(separatedBy: "\n"),
                    box: CGRect(
                        x: box.minX + CGFloat(c) * width,
                        y: box.maxY - CGFloat(r + 1) * height,
                        width: width, height: height
                    ),
                    rows: r...r, columns: c...c
                ))
            }
        }
        return RecognizedTable(box: box, cells: cells)
    }

    private let landings = [["Season", "Tons"], ["Spring", "412"], ["Summer", "655"]]

    private func summary(_ blocks: [Block]) -> [String] {
        blocks.map { block in
            switch block {
            case .paragraph(let runs): return runs.map(\.text).joined()
            case .table(let rows, _): return "table \(rows.count)x\(rows[0].count)"
            default: return "other"
            }
        }
    }

    // MARK: - Building

    func test_labels_over_figures_become_a_header_row() throws {
        let rows = try XCTUnwrap(PageTable.rows(from: table(landings)))
        XCTAssertEqual(rows.map { $0.map(\.isHeader) }, [
            [true, true], [false, false], [false, false],
        ])
        XCTAssertEqual(rows[1].map { $0.runs.map(\.text).joined() }, ["Spring", "412"])
    }

    func test_no_header_when_the_first_row_is_data() throws {
        let rows = try XCTUnwrap(PageTable.rows(from: table(
            [["Spring", "412"], ["Summer", "655"]]
        )))
        XCTAssertFalse(rows.joined().contains(where: \.isHeader))
    }

    func test_merged_wrapped_and_blank_cells() throws {
        var source = table([["", "", ""], ["Autumn", "", "36"]])
        source.cells.removeFirst(3)
        source.cells.insert(contentsOf: [
            .init(lines: ["Season"], box: .zero, rows: 0...0, columns: 0...0),
            .init(lines: ["Catch and har-", "vest"], box: .zero, rows: 0...0, columns: 1...2),
        ], at: 0)
        let rows = try XCTUnwrap(PageTable.rows(from: source))
        XCTAssertEqual(rows[0].map(\.colspan), [1, 2])
        XCTAssertEqual(rows[0][1].runs.map(\.text), ["Catch and harvest"])
        XCTAssertEqual(rows[1].count, 3)
        XCTAssertTrue(rows[1][1].runs.isEmpty)
    }

    func test_a_single_row_or_column_is_not_a_table() {
        XCTAssertNil(PageTable.rows(from: table([["a", "b", "c"]])))
        XCTAssertNil(PageTable.rows(from: table([["a"], ["b"], ["c"]])))
    }

    func test_prose_in_columns_is_not_a_table() {
        let prose = String(repeating: "The harbour was built for boats. ", count: 12)
        XCTAssertNil(PageTable(
            table([[prose, prose], [prose, prose]]), observations: []
        ))
    }

    func test_a_table_that_would_lose_text_is_rejected() {
        let found = [
            line("Season and all the notes on the weather", y: 0.55),
            line("Spring, with a long remark in the margin", y: 0.50),
        ]
        XCTAssertNil(PageTable(table([["a", "b"], ["c", "d"]]), observations: found))
        XCTAssertNotNil(PageTable(table([["a", "b"], ["c", "d"]]), observations: []))
    }

    func test_a_half_empty_grid_is_rejected() {
        XCTAssertNil(PageTable.rows(from: table([["a", ""], ["", "d"]])))
        XCTAssertNotNil(PageTable.rows(from: table([["a", "b"], ["", "d"]])))
    }

    // MARK: - Second reading

    /// Answers the whole page with one table and a smaller image, a
    /// crop, with another.
    private struct TwoStepReader: TableReader {
        let pageWidth: Int
        let page: [RecognizedTable]
        let crop: [RecognizedTable]
        func tables(in image: CGImage, languages: [BCP47]) async throws -> [RecognizedTable] {
            image.width == pageWidth ? page : crop
        }
    }

    private func blankImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        return try XCTUnwrap(context.makeImage())
    }

    func test_the_enlarged_reading_wins_and_is_placed_on_the_page() async throws {
        let rough = table([["a", "b"], ["c", "d"]],
                          in: CGRect(x: 0.12, y: 0.42, width: 0.26, height: 0.16))
        let better = table(landings, in: CGRect(x: 0, y: 0, width: 1, height: 0.5))
        let reader = TwoStepReader(pageWidth: 1000, page: [rough], crop: [better])
        let tables = await PageTableReader(reader: reader, languages: [.en])
            .tables(in: try blankImage(), observations: [])
        XCTAssertEqual(tables.map(\.rows.count), [3])
        // The crop covers 0.10...0.40 across and 0.40...0.60 up.
        let box = try XCTUnwrap(tables.first).box
        XCTAssertEqual(box.minX, 0.10, accuracy: 0.003)
        XCTAssertEqual(box.minY, 0.40, accuracy: 0.003)
        XCTAssertEqual(box.maxX, 0.40, accuracy: 0.003)
        XCTAssertEqual(box.maxY, 0.50, accuracy: 0.003)
    }

    func test_the_first_reading_is_kept_when_the_crop_shows_no_table() async throws {
        let reader = TwoStepReader(pageWidth: 1000, page: [table(landings)], crop: [])
        let tables = await PageTableReader(reader: reader, languages: [.en])
            .tables(in: try blankImage(), observations: [])
        XCTAssertEqual(tables.map(\.rows.count), [3])
    }

    // MARK: - Placement

    func test_table_replaces_its_lines_between_the_paragraphs() throws {
        let lines = [
            line("Before the table.", y: 0.80),
            line("Season Tons", y: 0.56), line("Spring 412", y: 0.49),
            line("Summer 655", y: 0.42),
            line("After the table.", y: 0.20),
        ]
        let page = try XCTUnwrap(PageTable(table(landings), observations: lines))
        XCTAssertEqual(summary(PageTable.reflow(lines, tables: [page])), [
            "Before the table.", "table 3x2", "After the table.",
        ])
    }

    func test_table_goes_in_its_own_column() throws {
        // Two columns, with the table halfway down the right one.
        let left = (0..<12).map { line("left \($0)", x: 0.08, y: 0.9 - CGFloat($0) * 0.07, width: 0.38) }
        let right = (0..<12).map { line("right \($0)", x: 0.54, y: 0.9 - CGFloat($0) * 0.07, width: 0.38) }
        let page = try XCTUnwrap(PageTable(
            table(landings, in: CGRect(x: 0.54, y: 0.40, width: 0.38, height: 0.14)),
            observations: []
        ))
        let blocks = summary(PageTable.reflow(left + right, tables: [page]))
        let index = try XCTUnwrap(blocks.firstIndex(of: "table 3x2"))
        XCTAssertTrue(blocks[..<index].joined().contains("left 11"))
        XCTAssertTrue(blocks[..<index].joined().contains("right 4"))
        XCTAssertTrue(blocks[(index + 1)...].joined().contains("right 11"))
    }

    func test_table_alone_on_the_page_is_kept() throws {
        let page = try XCTUnwrap(PageTable(table(landings), observations: []))
        XCTAssertEqual(summary(PageTable.reflow([], tables: [page])), ["table 3x2"])
    }

    // MARK: - Pipeline

    private struct FixedEngine: OCREngine {
        let lines: [TextObservation]
        func recognize(image: CGImage, hints: OCRHints) async throws -> OCRResult {
            OCRResult(
                text: lines.map(\.text).joined(separator: "\n"),
                meanConfidence: 0.9, observations: lines
            )
        }
    }

    private struct FixedReader: TableReader {
        let found: [RecognizedTable]
        func tables(in image: CGImage, languages: [BCP47]) async throws -> [RecognizedTable] {
            found
        }
    }

    private func readBlankPage(languages: [BCP47]) async throws -> [Block] {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("page-table-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()

        let engine = FixedEngine(lines: [
            line("Before the table.", y: 0.80), line("Season Tons", y: 0.50),
        ])
        let pipeline = PDFToEPUBPipeline(
            visionEngine: engine, tesseractEngine: nil, suryaConnection: nil,
            tableReader: FixedReader(found: [table(landings)])
        )
        return try await pipeline.reOCRSinglePage(
            pdfURL: url, pageIndex: 0, engine: engine, languages: languages, dpi: 72
        ).blocks
    }

    func test_pages_without_surya_get_tables() async throws {
        let blocks = try await readBlankPage(languages: [.en])
        XCTAssertTrue(summary(blocks).contains("table 3x2"))
        XCTAssertFalse(summary(blocks).contains("Season Tons"))
    }

    /// Apple's reader doesn't know Greek, so its cells would be wrong.
    func test_greek_pages_keep_their_own_text() async throws {
        let blocks = try await readBlankPage(languages: [.grc, .en])
        XCTAssertFalse(summary(blocks).contains("table 3x2"))
    }

    func test_checkpoint_keeps_tables_and_reads_older_files() throws {
        let page = try XCTUnwrap(PageTable(table(landings), observations: []))
        let checkpoint = PageCheckpoint(
            pageIndex: 0, pageBoundsWidth: 1, pageBoundsHeight: 1,
            observations: [], layoutRegions: nil, figures: [],
            tableExtractionsByRegionIndex: [:], verdict: nil,
            correctionTrailEntries: [], pageTables: [page]
        )
        let data = try JSONEncoder().encode(checkpoint)
        XCTAssertEqual(
            try JSONDecoder().decode(PageCheckpoint.self, from: data).pageTables, [page]
        )
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        object["pageTables"] = nil
        let older = try JSONSerialization.data(withJSONObject: object)
        XCTAssertNil(try JSONDecoder().decode(PageCheckpoint.self, from: older).pageTables)
    }

    // MARK: - The real reader

    func test_apple_reads_a_ruled_table() async throws {
        let size = CGSize(width: 1700, height: 2200)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.setStrokeColor(CGColor(gray: 0, alpha: 1))
        let font = CTFontCreateWithName("Times-Roman" as CFString, 36, nil)
        let grid = [
            ["Season", "Catch", "Boats"], ["Spring", "412", "38"],
            ["Summer", "655", "41"], ["Autumn", "298", "36"],
        ]
        for (r, row) in grid.enumerated() {
            for (c, text) in row.enumerated() {
                let cell = CGRect(
                    x: 200 + CGFloat(c) * 400, y: 1500 - CGFloat(r) * 80,
                    width: 400, height: 80
                )
                context.stroke(cell, width: 2)
                context.textPosition = CGPoint(x: cell.minX + 20, y: cell.minY + 26)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
                    string: text, attributes: [.font: font]
                )), context)
            }
        }
        let image = try XCTUnwrap(context.makeImage())
        let tables: [RecognizedTable]
        do {
            tables = try await AppleDocumentReader().tables(in: image, languages: [.en])
        } catch {
            throw XCTSkip("Vision's document model isn't available here: \(error)")
        }
        let rows = try XCTUnwrap(tables.first.flatMap(PageTable.rows))
        XCTAssertEqual(rows.map { $0.map { $0.runs.map(\.text).joined() } }, grid)
        // Same corner as the page's text boxes: the table is in the top half.
        XCTAssertGreaterThan(tables[0].box.midY, 0.5)
    }
}
