import AppKit
import PDFKit

/// Finds fixed-width type by measuring where characters sit.
///
/// Font names don't help: PDFKit reports most embedded fonts as
/// Helvetica, never fixed-width. But in fixed-width type every character
/// starts a whole number of columns after the one before, narrow letters
/// and wide ones alike, and no proportional font does that.
///
/// Positions come from one-character selections. `characterBounds(at:)`
/// is both less even and out of step with `page.string`.
struct FixedPitchDetector {
    let page: PDFPage
    let geometry: PDFPageGeometry
    private let pageText: NSString

    init(page: PDFPage, geometry: PDFPageGeometry) {
        self.page = page
        self.geometry = geometry
        self.pageText = (page.string ?? "") as NSString
    }

    enum Pitch: Equatable {
        /// `text` has the spaces the columns call for, which PDFKit
        /// tends to collapse.
        case fixed(advance: CGFloat, text: String)
        /// Evenly spaced, but so few or such similar characters that a
        /// proportional font could look the same ("}", "open", "2024").
        case unclear(advance: CGFloat?)
        case proportional
    }

    // MARK: - Measuring

    /// Letters and marks that proportional fonts set much narrower than
    /// the rest.
    private static let narrow = Set("iljtfrI.,:;'|!()[]")

    /// Average advance over type size. Prose averages under 0.46 and
    /// fixed-width fonts start at 0.5, so most prose lines are ruled out
    /// without measuring each character.
    private static let minimumAdvanceRatio: CGFloat = 0.46

    static func classify(
        _ characters: [(character: Character, x: CGFloat)]
    ) -> Pitch {
        // Indexes of visible characters; spaces only show as gaps.
        let visible = characters.indices.filter {
            !characters[$0].character.isWhitespace
        }
        guard visible.count >= 2 else { return .unclear(advance: nil) }
        let steps = zip(visible, visible.dropFirst())
        let adjacent = steps.filter { $1 == $0 + 1 }
            .map { characters[$1].x - characters[$0].x }
            .sorted()
        guard !adjacent.isEmpty else { return .unclear(advance: nil) }
        let advance = adjacent[adjacent.count / 2]
        guard advance > 0 else { return .proportional }

        var text = ""
        var sawNarrow = false
        var sawRegular = false
        var previous: Character?
        for (from, to) in steps {
            let distance = characters[to].x - characters[from].x
            let columns = (distance / advance).rounded()
            let excess = distance - columns * advance
            let character = characters[from].character
            // Some books pad an empty "()" so the two don't touch.
            let isPadded = character == "(" && characters[to].character == ")"
                || previous == "(" && character == ")"
            previous = character
            guard columns >= 1, excess >= -0.04 * advance,
                  excess <= (isPadded ? 0.25 : 0.04) * advance
            else { return .proportional }
            text.append(character)
            text += String(repeating: " ", count: min(Int(columns) - 1, 200))
            if columns == 1 {
                if narrow.contains(character) {
                    sawNarrow = true
                } else if character.isLetter {
                    sawRegular = true
                }
            }
        }
        text.append(characters[visible[visible.count - 1]].character)
        // Two or three letters can happen to be equally wide ("rst").
        guard sawNarrow, sawRegular, visible.count >= 5 else {
            return .unclear(advance: advance)
        }
        return .fixed(advance: advance, text: text)
    }

    private func pitch(of range: NSRange, typeSize: CGFloat?) -> Pitch {
        guard range.length > 0, NSMaxRange(range) <= pageText.length else {
            return .unclear(advance: nil)
        }
        if let typeSize, typeSize > 0, range.length >= 8,
           let bounds = page.selection(for: range)?.bounds(for: page) {
            let width = bounds.applying(geometry.toDisplay).width
            if width / CGFloat(range.length) < Self.minimumAdvanceRatio * typeSize {
                return .proportional
            }
        }
        var characters: [(character: Character, x: CGFloat)] = []
        var at = range.location
        while at < NSMaxRange(range) {
            let one = pageText.rangeOfComposedCharacterSequence(at: at)
            at = NSMaxRange(one)
            guard let character = pageText.substring(with: one).first else { continue }
            if character.isWhitespace {
                characters.append((" ", 0))
                continue
            }
            guard let bounds = page.selection(for: one)?.bounds(for: page),
                  !bounds.isEmpty else { return .unclear(advance: nil) }
            characters.append((character, bounds.applying(geometry.toDisplay).minX))
        }
        return Self.classify(characters)
    }

    // MARK: - Lines

    struct Result {
        /// Replacement text, with collapsed spaces restored. Nil to keep
        /// the line's own text.
        var text: String?
        /// Column width in points for a whole line of code.
        var advance: CGFloat?
        /// Code inside a prose line, as character offsets into the
        /// line's trimmed text.
        var spans: [Range<Int>] = []
    }

    /// One result per line. `lines` are PDFKit's own line selections, in
    /// its order.
    func analyze(_ lines: [PDFSelection]) -> [Result] {
        var results = [Result](repeating: Result(), count: lines.count)
        if let content = page.pageRef, InvisibleTextProbe.hasInvisibleText(content) {
            return results
        }
        let ranges = lines.map(textRange)
        let sizes = lines.map(typeSize)
        let pitches = zip(ranges, sizes).map { range, size in
            range.map { pitch(of: $0, typeSize: size) } ?? .proportional
        }
        let boxes = lines.map { $0.bounds(for: page).applying(geometry.toDisplay) }

        for (i, pitch) in pitches.enumerated() {
            if case .fixed(let advance, let text) = pitch {
                results[i] = Result(text: text, advance: advance)
            }
        }
        // "}" alone proves nothing, but directly under or over a line of
        // code in the same size it is code too.
        for order in [Array(lines.indices), lines.indices.reversed()] {
            for (previous, i) in zip(order, order.dropFirst()) {
                guard results[i].advance == nil,
                      let advance = results[previous].advance,
                      case .unclear(let own) = pitches[i],
                      own.map({ abs($0 - advance) <= 0.04 * advance }) ?? true,
                      let size = sizes[i], let other = sizes[previous],
                      abs(size - other) < 0.1,
                      abs(boxes[i].midY - boxes[previous].midY) < 2.5 * size
                else { continue }
                results[i].advance = advance
            }
        }
        markSpans(in: &results, lines: lines, ranges: ranges, pitches: pitches)
        return results
    }

    /// Code inside sentences. It shows up as a stretch with its own font
    /// or size, so only those stretches are measured.
    private func markSpans(
        in results: inout [Result], lines: [PDFSelection],
        ranges: [NSRange?], pitches: [Pitch]
    ) {
        struct Style: Hashable { let font: String; let size: CGFloat }
        struct Stretch {
            let line: Int
            let range: Range<Int>
            let style: Style
            let pitch: Pitch
        }
        var stretches: [Stretch] = []
        for (i, line) in lines.enumerated() where results[i].advance == nil {
            guard let whole = ranges[i], case .proportional = pitches[i],
                  let styled = line.attributedString,
                  styled.length == whole.length else { continue }
            var runs: [(range: NSRange, style: Style)] = []
            styled.enumerateAttribute(
                .font, in: NSRange(location: 0, length: styled.length)
            ) { value, range, _ in
                let font = value as? NSFont
                runs.append((range, Style(
                    font: font?.fontName ?? "", size: font?.pointSize ?? 0
                )))
            }
            guard runs.count > 1 else { continue }
            let string = styled.string as NSString
            let lead = styled.string.prefix(while: \.isWhitespace).count
            for run in runs {
                let text = string.substring(with: run.range)
                var trimmed = text.trimmingCharacters(in: .whitespaces)
                // The sentence's own punctuation is often set in the
                // code font.
                while let last = trimmed.last, ".,".contains(last) {
                    trimmed.removeLast()
                }
                guard trimmed.count >= 2, trimmed.first != "," else { continue }
                let skipped = (text as NSString).range(of: trimmed).location
                let start = string.substring(to: run.range.location + skipped).count
                    - lead
                guard start >= 0 else { continue }
                stretches.append(Stretch(
                    line: i,
                    range: start..<(start + trimmed.count),
                    style: run.style,
                    pitch: pitch(
                        of: NSRange(
                            location: whole.location + run.range.location + skipped,
                            length: (trimmed as NSString).length
                        ),
                        typeSize: run.style.size
                    )
                ))
            }
        }
        // A word like `open` is unclear by itself. Another stretch in the
        // same style that is clearly code settles it.
        var known: [Style: CGFloat] = [:]
        for stretch in stretches {
            if case .fixed(let advance, _) = stretch.pitch {
                known[stretch.style] = advance
            }
        }
        for stretch in stretches {
            switch stretch.pitch {
            case .fixed: break
            case .unclear(let advance?):
                guard let expected = known[stretch.style],
                      abs(advance - expected) <= 0.04 * expected
                else { continue }
            case .unclear, .proportional: continue
            }
            results[stretch.line].spans.append(stretch.range)
        }
    }

    private func textRange(of line: PDFSelection) -> NSRange? {
        guard line.numberOfTextRanges(on: page) == 1 else { return nil }
        var range = line.range(at: 0, on: page)
        guard range.location != NSNotFound,
              NSMaxRange(range) <= pageText.length else { return nil }
        // PDFKit counts the line break as part of every line but the
        // page's last; the line's own text leaves it out.
        while range.length > 0,
              let last = UnicodeScalar(pageText.character(at: NSMaxRange(range) - 1)),
              CharacterSet.newlines.contains(last) {
            range.length -= 1
        }
        return range
    }

    private func typeSize(of line: PDFSelection) -> CGFloat? {
        guard let text = line.attributedString, text.length > 0 else { return nil }
        return (text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?
            .pointSize
    }

    // MARK: - Whole documents

    /// True when nearly all of the text is fixed-width: a typescript or
    /// screenplay, where the type says nothing about code.
    static func isTypescript(_ document: PDFDocument) -> Bool {
        let samples = 12
        let step = max(1, document.pageCount / samples)
        var fixed = 0
        var proportional = 0
        for index in stride(from: 0, to: document.pageCount, by: step) {
            autoreleasepool {
                guard let page = document.page(at: index),
                      let all = page.selection(for: page.bounds(for: .mediaBox))
                else { return }
                let detector = FixedPitchDetector(
                    page: page, geometry: PDFPageGeometry(page: page)
                )
                for line in all.selectionsByLine() {
                    guard let range = detector.textRange(of: line) else { continue }
                    switch detector.pitch(
                        of: range, typeSize: detector.typeSize(of: line)
                    ) {
                    case .fixed: fixed += 1
                    case .proportional: proportional += 1
                    case .unclear: break
                    }
                }
            }
        }
        return fixed > 0 && Double(fixed) > 0.7 * Double(fixed + proportional)
    }
}
