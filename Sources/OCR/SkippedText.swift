import CoreGraphics

/// Finds passages that Vision passed over.
///
/// On a page set in two sizes, Vision sometimes skips a whole block of the
/// smaller type. That leaves a hole between two lines of a column. Read
/// from a picture of the hole alone, the lines are found.
enum SkippedText {
    /// A hole is at least this many lines high. Ordinary space above a
    /// heading is less.
    static let minLines: CGFloat = 3
    /// Pages with more holes are tables or drawings, not columns of text.
    static let maxHoles = 6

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
        let new = found.filter { line in
            hole.contains(CGPoint(x: line.box.midX, y: line.box.midY))
                && (0.4...1.6).contains(line.box.height / max(height, .ulpOfOne))
                && !lines.contains {
                    line.box.coversSameText(as: $0.box, verticalThreshold: 0.5)
                }
        }
        let wide = new.filter { $0.box.width >= hole.width / 2 }
        let letters = new.reduce(0) { $0 + $1.text.filter(\.isLetter).count }
        let marks = new.reduce(0) { $0 + $1.text.filter { !$0.isWhitespace }.count }
        guard wide.count >= 2, wide.count * 2 >= new.count,
              wide.reduce(0, { $0 + $1.box.height }) >= hole.height * 0.4,
              letters * 10 >= marks * 7 else { return [] }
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
