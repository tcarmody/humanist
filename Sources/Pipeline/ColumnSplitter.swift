import Foundation
import CoreGraphics
import OCR

/// Detect a multi-column layout by finding a vertical "gutter" — a band
/// of x-coordinates that no observation crosses — and split observations
/// into per-column groups in left-to-right reading order.
///
/// Returns a single group when no clear gutter is found, so callers
/// always treat the result as `[column0, column1, ...]`.
///
/// **Spanning observations** (a banner heading, subtitle, or epigraph
/// that crosses both columns at the top of a 2-column page) are
/// detected by width and excluded from gutter scanning — otherwise a
/// single full-width title bin lights up the whole gutter band and
/// detection fails. Spans above the column body are emitted before the
/// columns; spans below are emitted after. Spans interleaved with
/// column body (rare) collapse to the spans-above bucket — this is a
/// known limitation of the heuristic path; the layout-aware reflow
/// handles section breaks via separate Surya regions.
///
/// **Narrow gutters**: older books set their columns so close together
/// that the gap is only about 1% of the page, and the running head
/// crosses it. When no wide empty band exists, `splitAtNarrowGutter`
/// looks for a line that almost no text crosses and that the columns'
/// edges line up against.
///
/// **Crossed gutters**: a title too short to count as spanning still
/// hides a wide gap on a page with only a few lines. When neither rule
/// above fits, `splitAtCrossedGutter` looks for the gap among the lines
/// that have another line beside them, which a title doesn't.
///
/// Heuristic, not a layout model. Handles the dominant case (two-column
/// prose). Three+ columns degrade gracefully to two; pages with figures
/// that create false gutters are guarded against by requiring both
/// candidate columns to span most of the page's vertical text extent.
struct ColumnSplitter {
    /// Minimum width of an empty vertical band to qualify as a gutter,
    /// as a fraction of page width.
    var minGutterFraction: CGFloat = 0.04
    /// Skip the leftmost / rightmost N% when scanning for a gutter — the
    /// page margins always look "empty."
    var marginFraction: CGFloat = 0.15
    /// Each side must contain at least this many observations to count
    /// as a column.
    var minObservationsPerColumn: Int = 3
    /// Each side must vertically span at least this fraction of the
    /// combined text extent. Guards against figures or tables creating
    /// a fake gutter that splits a single-column page in half.
    var minColumnVerticalSpan: CGFloat = 0.4
    /// Number of x-bins to scan. 200 → ~0.5% resolution.
    var bins: Int = 200
    /// Observations whose bounding box is wider than this fraction of
    /// the page (in normalized coords) are treated as **spanning** —
    /// they're excluded from gutter detection and from the per-column
    /// partition, then re-emitted as their own group above (or below)
    /// the columns. A single column line in a 2-column book is at
    /// most ~0.45 of page width, so 0.6 is a comfortable margin that
    /// captures spanning headers/epigraphs without false-flagging
    /// regular body lines.
    var spanWidthFraction: CGFloat = 0.6

    /// Returns groups in reading order. Possible shapes:
    ///   * `[observations]`          — no gutter detected.
    ///   * `[left, right]`           — 2 columns, no spanning content.
    ///   * `[spans, left, right]`    — 2 columns with spanning content
    ///                                  above the columns (or
    ///                                  interleaved — see class docs).
    ///   * `[left, right, spans]`    — 2 columns with spanning content
    ///                                  below the columns.
    ///   * `[above, left, right, below]` — both above- and below-spans.
    ///   * For narrow and crossed gutters, the last shape repeated down the page,
    ///     once for each stretch between full-width headings.
    func split(_ observations: [TextObservation]) -> [[TextObservation]] {
        splitAtWideGutter(observations)
            ?? splitAtNarrowGutter(observations)
            ?? splitAtCrossedGutter(observations)
            ?? [observations]
    }

    /// Nil when no empty band is wide enough.
    private func splitAtWideGutter(
        _ observations: [TextObservation]
    ) -> [[TextObservation]]? {
        guard observations.count >= 8 else { return nil }

        // Partition observations into spanning vs column candidates.
        // Gutter detection only sees the column candidates — a single
        // banner heading would otherwise paint coverage across the
        // entire page width and obscure the gutter.
        let spans = observations.filter { $0.box.width >= spanWidthFraction }
        let candidates = observations.filter { $0.box.width < spanWidthFraction }

        // Need enough non-span observations to find a gutter at all.
        guard candidates.count >= 8 else { return nil }

        // Build a per-x-bin coverage histogram from the column
        // candidates only.
        var coverage = [Int](repeating: 0, count: bins)
        for obs in candidates {
            let startBin = max(0, min(bins - 1, Int(obs.box.minX * CGFloat(bins))))
            let endBin   = max(0, min(bins - 1, Int(obs.box.maxX * CGFloat(bins))))
            if startBin <= endBin {
                for b in startBin...endBin { coverage[b] += 1 }
            }
        }

        // Scan only the central region for a gutter; margins are noise.
        let leftEdge = max(0, Int(CGFloat(bins) * marginFraction))
        let rightEdge = min(bins, Int(CGFloat(bins) * (1 - marginFraction)))

        var bestStart = 0
        var bestLength = 0
        var runStart = leftEdge
        var runLength = 0
        for b in leftEdge..<rightEdge {
            if coverage[b] == 0 {
                if runLength == 0 { runStart = b }
                runLength += 1
                if runLength > bestLength {
                    bestLength = runLength
                    bestStart = runStart
                }
            } else {
                runLength = 0
            }
        }

        let gutterWidthFraction = CGFloat(bestLength) / CGFloat(bins)
        guard gutterWidthFraction >= minGutterFraction else {
            return nil
        }

        let gutterX = (CGFloat(bestStart) + CGFloat(bestLength) / 2) / CGFloat(bins)
        let left  = candidates.filter { $0.box.midX <  gutterX }
        let right = candidates.filter { $0.box.midX >= gutterX }

        // Both columns need real content.
        guard left.count >= minObservationsPerColumn,
              right.count >= minObservationsPerColumn else {
            return nil
        }

        // Both columns need to span most of the page's text extent —
        // otherwise we're probably looking at a figure or pull-quote
        // creating a fake gutter, not a real two-column layout. Use
        // candidates' Y range here, not all observations' — including
        // spans would make the column span fraction look smaller than
        // it actually is for the body.
        let allMin = candidates.map(\.box.minY).min() ?? 0
        let allMax = candidates.map(\.box.maxY).max() ?? 1
        let totalH = max(allMax - allMin, 0.0001)

        let leftSpan  = (left.map(\.box.maxY).max() ?? 0)  - (left.map(\.box.minY).min() ?? 0)
        let rightSpan = (right.map(\.box.maxY).max() ?? 0) - (right.map(\.box.minY).min() ?? 0)

        guard leftSpan / totalH >= minColumnVerticalSpan,
              rightSpan / totalH >= minColumnVerticalSpan else {
            return nil
        }

        // Partition spans by Y position relative to the column body's
        // vertical extent. "Above" = midY higher than the column body's
        // top (Vision normalized coords have Y=1 at top). "Below" =
        // midY lower than the column body's bottom. Anything inside
        // the column body's Y range collapses to "above" — see class
        // docs.
        guard !spans.isEmpty else { return [left, right] }
        // Only the bottom edge matters for the above/below split: anything
        // above the column or inside its Y range collapses to "above"
        // (see the comment block above), so columnTopY isn't needed.
        let columnBottomY = candidates.map(\.box.minY).min() ?? 0
        var above: [TextObservation] = []
        var below: [TextObservation] = []
        for s in spans {
            if s.box.midY < columnBottomY {
                below.append(s)
            } else {
                // Above OR within column Y range — collapse to above
                // so middle spans don't get emitted after the columns.
                above.append(s)
            }
        }
        // Sort spans top-to-bottom within their group so banner-stack
        // ordering (title → subtitle → epigraph) is preserved.
        above.sort { $0.box.midY > $1.box.midY }
        below.sort { $0.box.midY > $1.box.midY }

        var groups: [[TextObservation]] = []
        if !above.isEmpty { groups.append(above) }
        groups.append(left)
        groups.append(right)
        if !below.isEmpty { groups.append(below) }
        return groups
    }

    // MARK: - Narrow gutters

    /// Fewest lines on each side of a narrow gutter. Higher than for a
    /// wide one, because the evidence is weaker.
    private static let minLinesBesideNarrowGutter = 8
    /// Largest share of the page's lines that may cross it.
    private static let maxCrossingShare: CGFloat = 0.06
    /// How far from the gutter a line may end (or start) and still
    /// count as lined up against it.
    private static let alignment: CGFloat = 0.04
    /// Share of the lines on one side that must line up against it.
    private static let minAlignedShare: CGFloat = 0.6
    /// At least one side must hold lines of prose, not table cells.
    private static let minColumnLineWidth: CGFloat = 0.25
    /// Boxes from OCR are a little loose, so they may poke this far
    /// over the gutter.
    private static let overhang: CGFloat = 0.006

    private struct NarrowGutter {
        var x: CGFloat
        var left: [TextObservation] = []
        var right: [TextObservation] = []
        var crossing: [TextObservation] = []

        init(x: CGFloat, observations: [TextObservation]) {
            self.x = x
            for line in observations {
                if line.box.maxX <= x + ColumnSplitter.overhang {
                    left.append(line)
                } else if line.box.minX >= x - ColumnSplitter.overhang {
                    right.append(line)
                } else {
                    crossing.append(line)
                }
            }
        }

        var leftAligned: Int { left.filter { $0.box.maxX > x - ColumnSplitter.alignment }.count }
        var rightAligned: Int { right.filter { $0.box.minX < x + ColumnSplitter.alignment }.count }
    }

    /// Nil when the page doesn't look like two columns.
    private func splitAtNarrowGutter(
        _ observations: [TextObservation]
    ) -> [[TextObservation]]? {
        guard let gutter = narrowGutter(in: observations) else { return nil }
        return columns(at: gutter, breaks: sectionBreaks(at: gutter))
    }

    /// Full-width headings and notes cut the page into stretches, each
    /// read down the left column and then the right one.
    private func columns(
        at gutter: NarrowGutter, breaks: [TextObservation]
    ) -> [[TextObservation]] {
        var groups: [[TextObservation]] = []
        var heading: [TextObservation] = []
        var top = CGFloat.infinity
        func appendColumns(downTo bottom: CGFloat) {
            func stretch(_ lines: [TextObservation]) -> [TextObservation] {
                lines.filter { $0.box.midY < top && $0.box.midY >= bottom }
            }
            let isBreak = Set(breaks.map(\.box.midY))
            // A line that crosses without being a heading is two lines
            // that OCR joined. It starts with the left column's words.
            let joined = gutter.crossing.filter { !isBreak.contains($0.box.midY) }
            let columns = [stretch(gutter.left + joined), stretch(gutter.right)]
                .filter { !$0.isEmpty }
            guard !columns.isEmpty else { return }
            if !heading.isEmpty { groups.append(heading) }
            heading = []
            groups += columns
        }
        for line in breaks {
            appendColumns(downTo: line.box.midY)
            heading.append(line)
            top = line.box.midY
        }
        appendColumns(downTo: -.infinity)
        if !heading.isEmpty { groups.append(heading) }
        return groups
    }

    /// The x that the fewest lines cross, if both sides look like columns.
    private func narrowGutter(in observations: [TextObservation]) -> NarrowGutter? {
        let minLines = Self.minLinesBesideNarrowGutter
        guard observations.count >= 2 * minLines else { return nil }
        var best: NarrowGutter?
        for x in stride(from: CGFloat(0.3), through: 0.7, by: 0.002) {
            let candidate = NarrowGutter(x: x, observations: observations)
            guard candidate.left.count >= minLines,
                  candidate.right.count >= minLines else { continue }
            guard let current = best else { best = candidate; continue }
            let crossing = candidate.crossing.count
            let aligned = candidate.leftAligned + candidate.rightAligned
            let currentAligned = current.leftAligned + current.rightAligned
            if crossing < current.crossing.count
                || (crossing == current.crossing.count && aligned > currentAligned) {
                best = candidate
            }
        }
        guard let best else { return nil }

        func share(_ count: Int, of lines: [TextObservation]) -> CGFloat {
            CGFloat(count) / CGFloat(lines.count)
        }
        func height(_ lines: [TextObservation]) -> CGFloat {
            (lines.map(\.box.maxY).max() ?? 0) - (lines.map(\.box.minY).min() ?? 0)
        }
        func medianWidth(_ lines: [TextObservation]) -> CGFloat {
            lines.map(\.box.width).sorted()[lines.count / 2]
        }
        let pageHeight = max(height(observations), 0.0001)
        guard share(best.crossing.count, of: observations) <= Self.maxCrossingShare,
              max(share(best.leftAligned, of: best.left),
                  share(best.rightAligned, of: best.right)) >= Self.minAlignedShare,
              max(medianWidth(best.left), medianWidth(best.right))
                >= Self.minColumnLineWidth,
              height(best.left) / pageHeight >= minColumnVerticalSpan,
              height(best.right) / pageHeight >= minColumnVerticalSpan
        else { return nil }
        return best
    }

    /// Crossing lines that really run over both columns, top to bottom.
    private func sectionBreaks(at gutter: NarrowGutter) -> [TextObservation] {
        let columnLines = gutter.left + gutter.right
        let top = columnLines.map(\.box.midY).max() ?? 1
        let leftEdge = gutter.left.map(\.box.minX).sorted()[gutter.left.count / 2]
        let rightEdge = columnLines.map(\.box.maxX).max() ?? 1

        // A stray box in the gutter has column text beside it.
        let clear = gutter.crossing
            .filter { line in
                line.box.midY > top || !columnLines.contains {
                    abs($0.box.midY - line.box.midY)
                        < min($0.box.height, line.box.height) / 2
                }
            }
            .sorted { $0.box.midY > $1.box.midY }

        return clear.enumerated().filter { i, line in
            let looksJoined = line.box.minX < leftEdge + Self.alignment
                && line.box.maxX > (gutter.x + rightEdge) / 2
            guard looksJoined, line.box.midY < top else { return true }
            // One such line alone is two lines joined by OCR. Several
            // in a row are a full-width paragraph.
            return [i - 1, i + 1].contains { j in
                clear.indices.contains(j)
                    && abs(clear[j].box.midY - line.box.midY)
                        < 2 * max(clear[j].box.height, line.box.height)
            }
        }.map(\.element)
    }

    // MARK: - Crossed gutters

    /// Fewest lines on each side of a crossed gutter. Three could be a
    /// letterhead, or a pair of signatures.
    private static let minLinesBesideCrossedGutter = 4
    /// Largest share of the page's lines that may cross it.
    private static let maxHeadingShare: CGFloat = 0.25
    /// How closely the lines of a column must start together.
    private static let sharedEdge: CGFloat = 0.015

    /// Nil unless both sides hold lines of prose and everything that
    /// crosses the gap stands alone on its line.
    private func splitAtCrossedGutter(
        _ observations: [TextObservation]
    ) -> [[TextObservation]]? {
        let minLines = Self.minLinesBesideCrossedGutter
        guard observations.count >= 2 * minLines else { return nil }
        let paired = observations.indices.filter { i in
            observations.indices.contains { j in
                i != j && Self.isBeside(observations[i], observations[j])
            }
        }.map { observations[$0] }
        guard paired.count >= 2 * minLines,
              let x = widestGap(in: paired) else { return nil }

        let gutter = NarrowGutter(x: x, observations: observations)
        guard gutter.left.count >= minLines, gutter.right.count >= minLines,
              CGFloat(gutter.crossing.count)
                <= Self.maxHeadingShare * CGFloat(observations.count)
        else { return nil }
        let columnLines = gutter.left + gutter.right
        guard !gutter.crossing.contains(where: { heading in
            columnLines.contains { Self.isBeside(heading, $0) }
        }) else { return nil }

        // Rows of a table also leave a gap, but their cells are short,
        // or don't start together.
        func isProse(_ lines: [TextObservation]) -> Bool {
            let widths = lines.map(\.box.width).sorted()
            let starts = lines.map(\.box.minX).sorted()
            let start = starts[starts.count / 2]
            let together = starts.filter { abs($0 - start) < Self.sharedEdge }
            return widths[widths.count / 2] >= Self.minColumnLineWidth
                && CGFloat(together.count) >= Self.minAlignedShare * CGFloat(lines.count)
        }
        func height(_ lines: [TextObservation]) -> CGFloat {
            (lines.map(\.box.maxY).max() ?? 0) - (lines.map(\.box.minY).min() ?? 0)
        }
        let minHeight = minColumnVerticalSpan * height(columnLines)
        guard isProse(gutter.left), isProse(gutter.right),
              height(gutter.left) >= minHeight,
              height(gutter.right) >= minHeight
        else { return nil }
        return columns(
            at: gutter, breaks: gutter.crossing.sorted { $0.box.midY > $1.box.midY }
        )
    }

    private static func isBeside(_ a: TextObservation, _ b: TextObservation) -> Bool {
        abs(a.box.midY - b.box.midY) < min(a.box.height, b.box.height) / 2
    }

    /// The middle of the widest band that no line enters, if it is wide
    /// enough to be a gutter.
    private func widestGap(in lines: [TextObservation]) -> CGFloat? {
        var best: (width: CGFloat, middle: CGFloat)?
        var end = CGFloat.infinity
        for line in lines.sorted(by: { $0.box.minX < $1.box.minX }) {
            let width = line.box.minX - end
            let middle = end + width / 2
            if width >= minGutterFraction, width > (best?.width ?? 0),
               middle > 0.3, middle < 0.7 {
                best = (width, middle)
            }
            end = end == .infinity ? line.box.maxX : max(end, line.box.maxX)
        }
        return best?.middle
    }
}
