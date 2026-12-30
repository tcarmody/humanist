import Foundation

/// Reads a chapter by where its blocks begin and end, whatever elements they
/// are. Some publishers and converters set every paragraph in a `<div>`, or
/// put text straight in the page with `<br/>`s between.
enum LooseText {
    struct Run {
        /// The text with its inline tags.
        let text: NSRange
        /// `text` with the tag that opened its block, which may hold an id.
        let element: NSRange
        /// Characters other than tags and white space.
        let visibleCount: Int
    }

    /// Cells of a table row stay together.
    private static let blocks = Set(
        (BookFinder.blocks + " center").split(separator: " ").map(String.init)
    ).subtracting(["td", "th"])
    private static let skipped = Set(
        BookFinder.skipped.split(separator: " ").map(String.init)
    )

    /// Every stretch of text between two block boundaries, in order. Two line
    /// breaks in a row are a boundary too.
    static func runs(in xhtml: String) -> [Run] {
        let units = Array(xhtml.utf16)
        var out: [Run] = []
        var start = 0, elementStart = 0, visible = 0
        var afterBreak = false

        func isSpace(_ unit: UInt16) -> Bool {
            unit == 32 || (9...13).contains(unit) || unit == 0xA0
        }
        func endRun(at end: Int) {
            guard visible > 0 else { return }
            out.append(Run(
                text: NSRange(location: start, length: end - start),
                element: NSRange(location: elementStart, length: end - elementStart),
                visibleCount: visible
            ))
        }
        /// Where `text` ends when it is next found, or the end.
        func skip(past text: String, from index: Int) -> Int {
            let wanted = Array(text.utf16)
            var at = index
            while at + wanted.count <= units.count {
                if units[at] == wanted[0], units[at..<(at + wanted.count)].elementsEqual(wanted) {
                    return at + wanted.count
                }
                at += 1
            }
            return units.count
        }

        var at = 0
        while at < units.count {
            guard units[at] == 60 /* < */ else {
                if !isSpace(units[at]) {
                    visible += 1
                    afterBreak = false
                }
                at += 1
                continue
            }
            let tagStart = at
            if units[at...].prefix(4).elementsEqual("<!--".utf16) {
                at = skip(past: "-->", from: at + 4)
                continue
            }
            at += 1
            let closes = at < units.count && units[at] == 47 /* / */
            if closes { at += 1 }
            let nameStart = at
            while at < units.count, units[at] != 62, units[at] != 47, !isSpace(units[at]) {
                at += 1
            }
            let name = String(decoding: units[nameStart..<at], as: UTF16.self).lowercased()
            at = skip(past: ">", from: at)
            let isEmpty = at >= 2 && units[at - 2] == 47

            if skipped.contains(name), !closes, !isEmpty {
                endRun(at: tagStart)
                // Not tag by tag: a script can hold any `<`.
                at = skip(past: ">", from: skip(past: "</" + name, from: at))
                (start, elementStart, visible) = (at, at, 0)
            } else if blocks.contains(name) {
                endRun(at: tagStart)
                (start, elementStart, visible) = (at, closes || isEmpty ? at : tagStart, 0)
                afterBreak = false
            } else if name == "br", !closes {
                if afterBreak {
                    endRun(at: tagStart)
                    (start, elementStart, visible) = (at, at, 0)
                }
                afterBreak = true
            }
        }
        endRun(at: units.count)
        return out
    }
}
