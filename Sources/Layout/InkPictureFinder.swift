import CoreGraphics

/// Finds whole pictures on a scanned page: large inked areas that the
/// lines of text don't account for.
struct InkPictureFinder {
    typealias GrayPage = ScanPictureDetector.GrayPage

    /// Side of the squares that ink is counted in, in pixels.
    static let cell = 8
    /// Least share of a square that must be ink for it to count.
    static let minCellInk = 0.04
    /// Squares this many steps apart belong to the same picture.
    static let reach = 2
    /// Least picture area and side, as fractions of the page.
    static let minArea: CGFloat = 0.02
    static let minSide: CGFloat = 0.05
    /// Least share of a picture's squares that must hold ink. Rules and
    /// frames enclose a large area but fill little of it.
    static let minFilledSquares = 0.25
    /// A stroke at least this long and at most this thick is a rule.
    static let ruleLength = 80
    static let ruleThickness = 5
    /// Shadows at the edge of a scan are narrower than this.
    static let shadowWidth: CGFloat = 0.06

    let page: GrayPage
    /// Lines of text, in Vision's coordinates.
    let text: [CGRect]

    /// A box in pixels, top row first. The upper bounds are exclusive.
    struct Box: Equatable {
        var x0: Int, y0: Int, x1: Int, y1: Int
        var width: Int { x1 - x0 }
        var height: Int { y1 - y0 }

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
    }

    /// Picture boxes in Vision's coordinates, top of the page first.
    func pictures() -> [CGRect] {
        let lines = text.map(pixels)
        let ink = pictureInk(lines: text.map(ScanPictureDetector.roomy).map(pixels))
        let squares = Squares(ink: ink, width: page.width, height: page.height)

        var boxes = merge(squares.groups(), around: lines)
            .map { grow($0, over: lines) }
        boxes = merge(boxes, around: lines)
        return boxes
            .filter { isPicture($0, ink: ink, squares: squares, lines: lines) }
            .sorted { $0.y0 < $1.y0 }
            .map(normalized)
    }

    // MARK: - Ink

    /// Ink that belongs to no line of text, rule or edge shadow.
    private func pictureInk(lines: [Box]) -> [Bool] {
        let width = page.width, height = page.height
        var ink = [Bool](repeating: false, count: width * height)
        for y in 0..<height {
            for x in 0..<width { ink[y * width + x] = page.isInk(x: x, y: y) }
        }
        for line in lines {
            for y in line.y0..<line.y1 {
                for x in line.x0..<line.x1 { ink[y * width + x] = false }
            }
        }
        removeRules(&ink)
        removeEdgeShadows(&ink)
        return ink
    }

    private func removeRules(_ ink: inout [Bool]) {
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
        for i in ink.indices where ink[i] {
            let long = max(across[i], down[i]), thick = min(across[i], down[i])
            if long >= Self.ruleLength, thick <= Self.ruleThickness { ink[i] = false }
        }
    }

    /// Clears narrow marks that touch the edge of the scan.
    private func removeEdgeShadows(_ ink: inout [Bool]) {
        let width = page.width, height = page.height
        let limit = Int(Self.shadowWidth * CGFloat(min(width, height)))
        var seen = [Bool](repeating: false, count: ink.count)
        let edge = (0..<width).flatMap { [$0, (height - 1) * width + $0] }
            + (0..<height).flatMap { [$0 * width, $0 * width + width - 1] }
        for start in edge where ink[start] && !seen[start] {
            var mark = [start], next = 0
            var box = Box(x0: width, y0: height, x1: 0, y1: 0)
            seen[start] = true
            while next < mark.count {
                let x = mark[next] % width, y = mark[next] / width
                next += 1
                box = box.union(Box(x0: x, y0: y, x1: x + 1, y1: y + 1))
                for ny in max(0, y - 1)...min(height - 1, y + 1) {
                    for nx in max(0, x - 1)...min(width - 1, x + 1) {
                        let i = ny * width + nx
                        if ink[i], !seen[i] { seen[i] = true; mark.append(i) }
                    }
                }
            }
            if min(box.width, box.height) <= limit {
                for i in mark { ink[i] = false }
            }
        }
    }

    /// The page divided into squares, and which of them hold ink.
    struct Squares {
        let columns: Int, rows: Int
        let filled: [Bool]

        init(ink: [Bool], width: Int, height: Int) {
            let cell = InkPictureFinder.cell
            columns = width / cell
            rows = height / cell
            var filled = [Bool](repeating: false, count: columns * rows)
            let least = Int((Double(cell * cell) * InkPictureFinder.minCellInk).rounded(.up))
            for row in 0..<rows {
                for column in 0..<columns {
                    var count = 0
                    for y in row * cell..<(row + 1) * cell {
                        for x in column * cell..<(column + 1) * cell
                        where ink[y * width + x] { count += 1 }
                    }
                    filled[row * columns + column] = count >= least
                }
            }
            self.filled = filled
        }

        /// Boxes around filled squares that lie close together, in pixels.
        func groups() -> [Box] {
            let cell = InkPictureFinder.cell, reach = InkPictureFinder.reach
            var seen = [Bool](repeating: false, count: filled.count)
            var out: [Box] = []
            for start in filled.indices where filled[start] && !seen[start] {
                var group = [start], next = 0
                var box = Box(x0: .max, y0: .max, x1: 0, y1: 0)
                seen[start] = true
                while next < group.count {
                    let column = group[next] % columns, row = group[next] / columns
                    next += 1
                    box = box.union(Box(
                        x0: column * cell, y0: row * cell,
                        x1: (column + 1) * cell, y1: (row + 1) * cell
                    ))
                    for r in max(0, row - reach)...min(rows - 1, row + reach) {
                        for c in max(0, column - reach)...min(columns - 1, column + reach) {
                            let i = r * columns + c
                            if filled[i], !seen[i] { seen[i] = true; group.append(i) }
                        }
                    }
                }
                // A speck or a stray letter.
                if group.count >= 4 { out.append(box) }
            }
            return out
        }

        func filledShare(of box: Box) -> Double {
            let cell = InkPictureFinder.cell
            var count = 0, total = 0
            for row in box.y0 / cell..<min(rows, (box.y1 + cell - 1) / cell) {
                for column in box.x0 / cell..<min(columns, (box.x1 + cell - 1) / cell) {
                    total += 1
                    if filled[row * columns + column] { count += 1 }
                }
            }
            return total == 0 ? 0 : Double(count) / Double(total)
        }
    }

    // MARK: - Boxes

    /// Joins boxes that overlap or nearly touch, unless joining them
    /// would take in a line of text that neither holds.
    private func merge(_ boxes: [Box], around lines: [Box]) -> [Box] {
        func held(_ line: Box, by box: Box) -> Bool {
            box.overlap(line) * 2 >= line.width * line.height
        }
        var boxes = boxes
        var changed = true
        while changed {
            changed = false
            search: for i in boxes.indices {
                for j in boxes.indices where j > i {
                    let a = boxes[i], b = boxes[j]
                    guard a.isWithin(3 * Self.cell, of: b) else { continue }
                    let both = a.union(b)
                    let takesInText = lines.contains {
                        held($0, by: both) && !held($0, by: a) && !held($0, by: b)
                    }
                    if takesInText, a.overlap(b) == 0 { continue }
                    boxes[i] = both
                    boxes.remove(at: j)
                    changed = true
                    break search
                }
            }
        }
        return boxes
    }

    /// Takes in labels that lie mostly inside the picture.
    private func grow(_ box: Box, over lines: [Box]) -> Box {
        lines.filter { box.overlap($0) * 2 >= $0.width * $0.height }
            .reduce(box) { $0.union($1) }
    }

    private func isPicture(
        _ box: Box, ink: [Bool], squares: Squares, lines: [Box]
    ) -> Bool {
        let size = CGSize(width: page.width, height: page.height)
        let across = CGFloat(box.width) / size.width
        let down = CGFloat(box.height) / size.height
        guard across * down >= Self.minArea, min(across, down) >= Self.minSide,
              squares.filledShare(of: box) >= Self.minFilledSquares
        else { return false }
        let allText = lines.reduce(0) { $0 + $1.width * $1.height }
        let textInside = lines.reduce(0) { $0 + box.overlap($1) }
        guard CGFloat(textInside)
            <= CGFloat(allText) * ScanPictureDetector.maxFractionOfPageTextInside
                || across * down >= 0.5
        else { return false }
        return ScanPictureDetector.holdsPicture(normalized(box), page: page, text: text)
            && !isUnreadText(box, ink: ink, lines: lines)
    }

    /// Lines of type that the recognizer missed leave ink outside the
    /// text too, but in even bands with clear paper between them.
    private func isUnreadText(_ box: Box, ink: [Bool], lines: [Box]) -> Bool {
        var bands: [Int] = [], height = 0
        for y in box.y0..<box.y1 {
            let count = (box.x0..<box.x1).reduce(0) { $0 + (ink[y * page.width + $1] ? 1 : 0) }
            if count * 100 >= box.width * 2 {
                height += 1
            } else if height > 0 {
                bands.append(height)
                height = 0
            }
        }
        if height > 0 { bands.append(height) }
        let heights = lines.map(\.height).sorted()
        let line = heights.isEmpty ? page.height / 60 : heights[heights.count / 2]
        let inLines = bands.filter { $0 <= line * 2 }.reduce(0, +)
        return bands.count >= 3 && inLines * 10 >= bands.reduce(0, +) * 7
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
