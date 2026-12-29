import CoreGraphics

/// Finds passages that Vision passed over.
///
/// On a page set in two sizes, Vision sometimes skips a whole block of the
/// smaller type. That leaves a hole between two lines of a column, or one
/// high line of nonsense where two or three lines are. Read from a picture
/// of that place alone, the lines are found.
enum SkippedText {
    /// A hole is at least this many ordinary lines high. Two or three lines
    /// of small print are little more.
    static let minLines: CGFloat = 2
    /// Pages with more holes are tables or drawings, not columns of text.
    static let maxHoles = 6

    /// The lines that are really two or three lines of small print, read as
    /// one line of nonsense. They are twice as high as the others. A large
    /// heading is too, but read alone it stays one line.
    static func squeezed(in lines: [TextObservation]) -> [TextObservation] {
        let height = median(lines.map(\.box.height))
        guard lines.count >= 5 else { return [] }
        let high = lines.filter {
            $0.box.height >= height * 2 && $0.box.width > $0.box.height * 6
        }
        return high.count <= maxHoles ? high : []
    }

    /// The empty places between a line and the next one below it, top of
    /// the page first.
    static func holes(in lines: [TextObservation]) -> [CGRect] {
        let boxes = lines.map(\.box)
        guard boxes.count >= 5 else { return [] }
        let height = median(boxes.map(\.height))
        var holes: [CGRect] = []
        for box in boxes {
            // Only lines of running text say how wide the column is.
            guard box.width > height * 6 else { continue }
            func isInColumn(_ other: CGRect) -> Bool {
                min(box.maxX, other.maxX) - max(box.minX, other.minX)
                    > min(box.width, other.width) / 2
            }
            guard let next = boxes.filter({ $0.midY < box.minY && isInColumn($0) })
                .max(by: { $0.maxY < $1.maxY }),
                box.minY - next.maxY >= height * minLines else { continue }
            let hole = CGRect(
                x: min(box.minX, next.minX), y: next.maxY,
                width: max(box.maxX, next.maxX) - min(box.minX, next.minX),
                height: box.minY - next.maxY
            )
            // Lines at the side make the hole narrower, not smaller.
            let clear = boxes.reduce(hole) { hole, other in
                guard other.midY > hole.minY, other.midY < hole.maxY,
                      other.maxX > hole.minX, other.minX < hole.maxX else { return hole }
                return other.midX > hole.midX
                    ? CGRect(x: hole.minX, y: hole.minY,
                             width: max(0, other.minX - hole.minX), height: hole.height)
                    : CGRect(x: other.maxX, y: hole.minY,
                             width: max(0, hole.maxX - other.maxX), height: hole.height)
            }
            guard clear.width > height * 6,
                  !holes.contains(where: { overlap($0, clear) > 0.5 }) else { continue }
            holes.append(clear)
        }
        return holes.count <= maxHoles ? holes.sorted { $0.maxY > $1.maxY } : []
    }

    /// The part of the page to read, with a little of what is around it so
    /// that no letter is cut.
    static func crop(for hole: CGRect, lineHeight: CGFloat) -> CGRect {
        hole.insetBy(dx: -lineHeight, dy: -lineHeight / 2)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// The lines read in the hole, when they are a passage of text that
    /// fills it. The labels of a drawing and the noise of a photograph
    /// don't.
    static func passage(
        _ found: [TextObservation], in hole: CGRect, among lines: [TextObservation]
    ) -> [TextObservation] {
        let height = median(lines.map(\.box.height))
        // Boxes overlap a little, so the last line may stand on the edge. A
        // line that the crop cuts looks lower than it is.
        let edge = hole.insetBy(dx: 0, dy: -height / 2)
        let new = found.filter { line in
            let middle = CGPoint(x: line.box.midX, y: line.box.midY)
            let share = line.box.height / max(height, .ulpOfOne)
            return edge.contains(middle)
                && ((hole.contains(middle) ? 0.4 : 0.55)...1.6).contains(share)
                && !lines.contains {
                    line.box.coversSameText(as: $0.box, verticalThreshold: 0.5)
                }
        }
        // The words in one column of a table are short.
        let wide = new.filter {
            $0.box.width >= max(hole.width / 2, $0.box.height * 12)
        }
        let letters = new.reduce(0) { $0 + $1.text.filter(\.isLetter).count }
        let marks = new.reduce(0) { $0 + $1.text.filter { !$0.isWhitespace }.count }
        guard wide.count >= 2, wide.count * 2 >= new.count,
              wide.reduce(0, { $0 + $1.box.height }) >= hole.height * 0.4,
              // Lists of books have many years and pages in them.
              letters * 2 >= marks else { return [] }
        return new
    }

    /// Share of the smaller box that the other covers.
    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let both = a.intersection(b)
        guard !both.isNull else { return 0 }
        return both.width * both.height
            / max(min(a.width * a.height, b.width * b.height), .ulpOfOne)
    }

    static func median(_ values: [CGFloat]) -> CGFloat {
        values.isEmpty ? 0 : values.sorted()[values.count / 2]
    }
}
