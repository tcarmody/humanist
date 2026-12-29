import CoreGraphics

/// Finds whole pictures on a scanned page.
///
/// Type is made of small marks, and pictures of large ones. So a picture
/// is where large marks lie that aren't lines of text, together with the
/// smaller marks around them. That also tells pictures from lines of type
/// the recognizer missed, and from tables once their rules are gone.
struct InkPictureFinder {
    typealias GrayPage = ScanPictureDetector.GrayPage

    /// A mark is large when both its sides are at least this many times
    /// the height of a line of text.
    static let largeMark: CGFloat = 2
    /// Least share of a group's area that large marks must span.
    static let minLargeShare = 0.3
    /// Side of the squares that ink is grouped by, in pixels, and how
    /// many squares apart ink still belongs together.
    static let cell = 8
    static let reach = 2
    /// Parts of one picture lie at most this far apart, as a fraction of
    /// the page's longer side, with only paper and labels between them.
    static let partGap: CGFloat = 0.12
    /// A line of text at most this many times as wide as it is high is a
    /// label, such as the "a" or "12" beside a drawing.
    static let labelWidth = 3
    /// Least picture area and side, as fractions of the page.
    static let minArea: CGFloat = 0.01
    static let minSide: CGFloat = 0.05
    /// Largest share of the page's text that may lie inside a picture.
    /// Labels are a small part of it; an area with more is a text block.
    static let maxTextInside: CGFloat = 0.3
    /// Least change in brightness at the edge of a pale printed ground.
    static let tintStep = 0.03
    /// A stroke at least this long and at most this thick is a rule.
    static let ruleLength = 80
    static let ruleThickness = 5
    /// Shortest straight stroke, for telling the grid of a table.
    static let strokeLength = 24
    /// Shadows at the edge of a scan are narrower than this.
    static let shadowWidth: CGFloat = 0.06

    let page: GrayPage
    /// Lines of text, in Vision's coordinates.
    let text: [CGRect]

    /// Picture boxes in Vision's coordinates, top of the page first.
    func pictures() -> [CGRect] {
        // Type set sideways, as on maps, gets a loose box that hides what
        // is drawn around it.
        let lines = text.map(pixels).filter { $0.width >= $0.height }
        let heights = lines.map(\.height).sorted()
        let lineHeight = heights.isEmpty ? page.height / 60 : heights[heights.count / 2]
        let large = Int(CGFloat(lineHeight) * Self.largeMark)

        var ink = pageInk()
        let whole = marks(in: ink)
        removeEdgeShadows(whole, from: &ink)
        let isStraight = removeRules(&ink)

        // Letters go; large marks stay whole even where a label covers them.
        let isText = mask(lines)
        var largeMarks: [Box] = []
        for mark in marks(in: ink) {
            func mostly(_ mask: [Bool]) -> Bool {
                mark.pixels.reduce(0) { $0 + (mask[$1] ? 1 : 0) } * 2 >= mark.pixels.count
            }
            if min(mark.box.width, mark.box.height) >= large,
               !mostly(isText), !mostly(isStraight) {
                largeMarks.append(mark.box)
            } else {
                for i in mark.pixels where isText[i] { ink[i] = false }
            }
        }

        let parts = groups(of: ink).filter { group in
            let spanned = largeMarks.reduce(0) { $0 + group.overlap($1) }
            return Double(spanned) >= Double(group.area) * Self.minLargeShare
        }
        return merge(parts, around: lines)
            .map { labeled(tinted(framed($0, by: whole), around: lines), with: lines) }
            .filter { isPicture($0, lines: lines) }
            .sorted { $0.y0 < $1.y0 }
            .map(normalized)
    }

    // MARK: - Ink

    private func pageInk() -> [Bool] {
        var ink = [Bool](repeating: false, count: page.width * page.height)
        for y in 0..<page.height {
            for x in 0..<page.width { ink[y * page.width + x] = page.isInk(x: x, y: y) }
        }
        return ink
    }

    private func mask(_ lines: [Box]) -> [Bool] {
        var mask = [Bool](repeating: false, count: page.width * page.height)
        // With room for tilted lines, because the boxes hug the letters.
        for line in lines {
            let side = page.width / 100, above = max(page.height / 330, line.height / 4)
            for y in max(0, line.y0 - above)..<min(page.height, line.y1 + above) {
                for x in max(0, line.x0 - side)..<min(page.width, line.x1 + side) { mask[y * page.width + x] = true }
            }
        }
        return mask
    }

    /// Clears long rules, and returns which ink lies in straight strokes.
    private func removeRules(_ ink: inout [Bool]) -> [Bool] {
        let width = page.width, height = page.height
        var across = [Int](repeating: 0, count: ink.count)
        var down = across
        func measure(_ count: Int, _ length: Int, at index: (Int, Int) -> Int,
                     into runs: inout [Int]) {
            for i in 0..<count {
                var start = 0
                for j in 0...length where j == length || !ink[index(i, j)] {
                    for k in start..<max(start, j) { runs[index(i, k)] = j - start }
                    start = j + 1
                }
            }
        }
        measure(height, width, at: { $0 * width + $1 }, into: &across)
        measure(width, height, at: { $1 * width + $0 }, into: &down)
        var isStraight = [Bool](repeating: false, count: ink.count)
        for i in ink.indices where ink[i] {
            let long = max(across[i], down[i]), thick = min(across[i], down[i])
            guard thick <= Self.ruleThickness else { continue }
            isStraight[i] = long >= Self.strokeLength
            if long >= Self.ruleLength { ink[i] = false }
        }
        return isStraight
    }

    /// Clears narrow marks that touch the edge of the scan.
    private func removeEdgeShadows(_ marks: [Mark], from ink: inout [Bool]) {
        let limit = Int(Self.shadowWidth * CGFloat(min(page.width, page.height)))
        for mark in marks where min(mark.box.width, mark.box.height) <= limit {
            let box = mark.box
            guard box.x0 == 0 || box.y0 == 0
                || box.x1 == page.width || box.y1 == page.height else { continue }
            for i in mark.pixels { ink[i] = false }
        }
    }

    // MARK: - Marks

    /// Ink that hangs together.
    private struct Mark {
        var box: Box
        var pixels: [Int]
    }

    private func marks(in ink: [Bool]) -> [Mark] {
        connected(ink, columns: page.width, rows: page.height, reach: 1)
    }

    /// Boxes around ink that lies close together, in pixels.
    private func groups(of ink: [Bool]) -> [Box] {
        let cell = Self.cell
        let columns = (page.width + cell - 1) / cell, rows = (page.height + cell - 1) / cell
        var counts = [Int](repeating: 0, count: columns * rows)
        for y in 0..<page.height {
            for x in 0..<page.width where ink[y * page.width + x] {
                counts[y / cell * columns + x / cell] += 1
            }
        }
        // Three pixels, so that dust doesn't link things.
        return connected(counts.map { $0 >= 3 }, columns: columns, rows: rows, reach: Self.reach)
            .map(\.box).map {
                Box(x0: $0.x0 * cell, y0: $0.y0 * cell,
                    x1: min(page.width, $0.x1 * cell), y1: min(page.height, $0.y1 * cell))
            }
    }

    private func connected(
        _ filled: [Bool], columns: Int, rows: Int, reach: Int
    ) -> [Mark] {
        var seen = [Bool](repeating: false, count: filled.count)
        var out: [Mark] = []
        for start in filled.indices where filled[start] && !seen[start] {
            var found = [start], next = 0
            var x0 = columns, y0 = rows, x1 = 0, y1 = 0
            seen[start] = true
            while next < found.count {
                let x = found[next] % columns, y = found[next] / columns
                next += 1
                x0 = min(x0, x); x1 = max(x1, x + 1)
                y0 = min(y0, y); y1 = max(y1, y + 1)
                for ny in max(0, y - reach)...min(rows - 1, y + reach) {
                    for nx in max(0, x - reach)...min(columns - 1, x + reach) {
                        let i = ny * columns + nx
                        if filled[i], !seen[i] { seen[i] = true; found.append(i) }
                    }
                }
            }
            out.append(Mark(box: Box(x0: x0, y0: y0, x1: x1, y1: y1), pixels: found))
        }
        return out
    }

    // MARK: - Boxes

    /// A box in pixels, top row first. The upper bounds are exclusive.
    struct Box: Equatable {
        var x0: Int, y0: Int, x1: Int, y1: Int
        var width: Int { x1 - x0 }
        var height: Int { y1 - y0 }
        var area: Int { width * height }

        func union(_ o: Box) -> Box {
            Box(x0: min(x0, o.x0), y0: min(y0, o.y0),
                x1: max(x1, o.x1), y1: max(y1, o.y1))
        }
        func overlap(_ o: Box) -> Int {
            max(0, min(x1, o.x1) - max(x0, o.x0))
                * max(0, min(y1, o.y1) - max(y0, o.y0))
        }
        func isWithin(_ distance: Int, of o: Box) -> Bool {
            x0 - distance < o.x1 && o.x0 - distance < x1
                && y0 - distance < o.y1 && o.y0 - distance < y1
        }
        /// Whether at least half of `line` lies in the box.
        func holds(_ line: Box) -> Bool { overlap(line) * 2 >= line.area }
    }

    /// Joins the parts of a picture: boxes that overlap, or that have
    /// nothing but paper and labels between them.
    private func merge(_ boxes: [Box], around lines: [Box]) -> [Box] {
        let gap = Int(Self.partGap * CGFloat(max(page.width, page.height)))
        let lines = lines.filter { $0.width > $0.height * Self.labelWidth }
        var boxes = boxes
        func joinOne() -> Bool {
            for i in boxes.indices {
                for j in boxes.indices where j > i {
                    let a = boxes[i], b = boxes[j], both = a.union(b)
                    guard a.overlap(b) > 0 || a.isWithin(gap, of: b) && !lines.contains(where: {
                        both.holds($0) && !a.holds($0) && !b.holds($0)
                    }) else { continue }
                    boxes[i] = both
                    boxes.remove(at: j)
                    return true
                }
            }
            return false
        }
        while joinOne() {}
        return boxes
    }

    /// The picture with the frame printed around it, if it has one. Pale
    /// skies would otherwise be cut off.
    private func framed(_ box: Box, by marks: [Mark]) -> Box {
        marks.map(\.box).filter {
            $0.overlap(box) * 10 >= box.area * 9 && $0.area <= box.area * 2
        }.reduce(box) { $0.union($1) }
    }

    /// The picture with the pale ground it is printed on, which is too
    /// light to be ink: each side moves out to where the paper suddenly
    /// gets lighter, unless a line of text comes first.
    private func tinted(_ box: Box, around lines: [Box]) -> Box {
        let cell = Self.cell
        let most = Int(Self.partGap * CGFloat(max(page.width, page.height))) / cell
        func edge(_ strip: (Int) -> Box) -> Int {
            var tones: [Int] = []
            for step in 0..<most {
                let s = strip(step)
                guard s.x0 >= 0, s.y0 >= 0, s.x1 <= page.width, s.y1 <= page.height,
                      !lines.contains(where: { $0.overlap(s) > 0 }) else { break }
                tones.append(medianTone(of: s))
            }
            // Two strips apart, since an edge can fall inside one.
            let rises = tones.indices.dropLast(2).map { (step: $0, by: tones[$0 + 2] - tones[$0]) }
            guard let edge = rises.max(by: { $0.by < $1.by }),
                  Double(edge.by) >= Self.tintStep * Double(tones[edge.step + 2])
            else { return 0 }
            return (edge.step + 2) * cell
        }
        let left = edge { Box(x0: box.x0 - ($0 + 1) * cell, y0: box.y0, x1: box.x0 - $0 * cell, y1: box.y1) }
        let right = edge { Box(x0: box.x1 + $0 * cell, y0: box.y0, x1: box.x1 + ($0 + 1) * cell, y1: box.y1) }
        let above = edge { Box(x0: box.x0, y0: box.y0 - ($0 + 1) * cell, x1: box.x1, y1: box.y0 - $0 * cell) }
        let below = edge { Box(x0: box.x0, y0: box.y1 + $0 * cell, x1: box.x1, y1: box.y1 + ($0 + 1) * cell) }
        return Box(x0: box.x0 - left, y0: box.y0 - above, x1: box.x1 + right, y1: box.y1 + below)
    }

    /// The picture with all of each label that lies mostly inside it.
    private func labeled(_ box: Box, with lines: [Box]) -> Box {
        lines.filter(box.holds).reduce(box) { $0.union($1) }
    }

    private func medianTone(of box: Box) -> Int {
        var counts = [Int](repeating: 0, count: 256)
        for y in box.y0..<box.y1 {
            for x in box.x0..<box.x1 { counts[Int(page.pixels[y * page.width + x])] += 1 }
        }
        var left = box.area / 2
        return counts.firstIndex { left -= $0; return left < 0 } ?? 255
    }

    private func isPicture(_ box: Box, lines: [Box]) -> Bool {
        let across = CGFloat(box.width) / CGFloat(page.width)
        let down = CGFloat(box.height) / CGFloat(page.height)
        guard across * down >= Self.minArea, min(across, down) >= Self.minSide
        else { return false }
        let allText = lines.reduce(0) { $0 + $1.area }
        let textInside = lines.reduce(0) { $0 + box.overlap($1) }
        return CGFloat(textInside) <= CGFloat(allText) * Self.maxTextInside
            || across * down >= 0.5
    }

    // MARK: - Coordinates

    private func pixels(_ box: CGRect) -> Box {
        let columns = page.columns(box), rows = page.rows(box)
        return Box(x0: columns.lowerBound, y0: rows.lowerBound,
                   x1: columns.upperBound, y1: rows.upperBound)
    }

    private func normalized(_ box: Box) -> CGRect {
        let width = CGFloat(page.width), height = CGFloat(page.height)
        return CGRect(
            x: CGFloat(box.x0) / width, y: 1 - CGFloat(box.y1) / height,
            width: CGFloat(box.width) / width, height: CGFloat(box.height) / height
        )
    }
}
