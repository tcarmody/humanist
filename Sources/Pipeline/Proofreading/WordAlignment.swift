import Foundation

/// Pairs the words of a page's text with the words of another reading of
/// the same page.
///
/// The two may put columns, notes and running heads in a different order,
/// so long runs of equal words are matched wherever they stand, and only
/// the gaps between them are compared word by word.
enum WordAlignment {

    /// For each word of `text`, the words of `reading` that stand in its
    /// place: one for a match or a different reading, several where the
    /// reading splits it, none where it has nothing there.
    static func align(_ text: [String], _ reading: [String]) -> [Range<Int>?] {
        var match = [Int?](repeating: nil, count: text.count)
        var used = [Bool](repeating: false, count: reading.count)
        while true {
            let runs = longRuns(text, reading, match: match, used: used)
            var added = false
            for run in runs {
                let t = run.text..<run.text + run.length
                let r = run.reading..<run.reading + run.length
                guard !t.contains(where: { match[$0] != nil }),
                      !r.contains(where: { used[$0] }) else { continue }
                for k in 0..<run.length {
                    match[run.text + k] = run.reading + k
                    used[run.reading + k] = true
                }
                added = true
            }
            if !added { break }
        }

        pairLeftovers(text, reading, match: &match, used: &used)
        var out = match.map { $0.map { $0..<$0 + 1 } }
        var start = 0
        while start < text.count {
            guard match[start] == nil else { start += 1; continue }
            var end = start
            while end < text.count, match[end] == nil { end += 1 }
            if let gap = gap(
                after: start > 0 ? match[start - 1] : nil,
                before: end < text.count ? match[end] : nil,
                length: end - start, used: used
            ) {
                for (offset, range) in fill(
                    Array(text[start..<end]), Array(reading[gap.range]),
                    // Words between two matches stand in the same place. At
                    // a loose end they must also look alike.
                    limit: gap.isClosed && gap.range.count == end - start ? 1 : 0.6
                ).enumerated() {
                    out[start + offset] = range.map {
                        gap.range.lowerBound + $0.lowerBound..<gap.range.lowerBound + $0.upperBound
                    }
                }
            }
            start = end
        }
        return out
    }

    private struct Run { var text: Int, reading: Int, length: Int }
    /// Shorter runs of common words turn up in the wrong place too often.
    private static let shortestRun = 3

    private static func longRuns(
        _ text: [String], _ reading: [String], match: [Int?], used: [Bool]
    ) -> [Run] {
        var runs: [Run] = []
        var above = [Int](repeating: 0, count: reading.count + 1)
        for t in 0...text.count {
            var row = [Int](repeating: 0, count: reading.count + 1)
            if t < text.count, match[t] == nil {
                for r in reading.indices where !used[r] && text[t] == reading[r] {
                    row[r + 1] = above[r] + 1
                }
            }
            // A run ends where the next row doesn't carry it on.
            for r in 0..<reading.count where above[r + 1] >= shortestRun {
                let carriesOn = r + 1 < reading.count && row[r + 2] == above[r + 1] + 1
                if !carriesOn {
                    let length = above[r + 1]
                    runs.append(Run(text: t - length, reading: r + 1 - length, length: length))
                }
            }
            above = row
        }
        return runs.sorted { ($0.length, $1.text) > ($1.length, $0.text) }
    }

    /// Table cells read in another order leave the same words over on both
    /// sides. Pairs those that are left equally often.
    private static func pairLeftovers(
        _ text: [String], _ reading: [String], match: inout [Int?], used: inout [Bool]
    ) {
        let missing = Dictionary(
            grouping: text.indices.filter { match[$0] == nil && !text[$0].isEmpty },
            by: { text[$0] }
        )
        let spare = Dictionary(
            grouping: reading.indices.filter { !used[$0] }, by: { reading[$0] }
        )
        for (word, places) in missing {
            guard let found = spare[word], found.count == places.count else { continue }
            for (t, r) in zip(places, found) {
                match[t] = r
                used[r] = true
            }
        }
    }

    /// The unused words of the reading that stand where the gap is.
    private static func gap(
        after: Int?, before: Int?, length: Int, used: [Bool]
    ) -> (range: Range<Int>, isClosed: Bool)? {
        if let after, let before, after < before,
           !used[(after + 1)..<before].contains(true),
           before - after - 1 <= length * 2 + 4 {
            return after + 1 == before ? nil : (after + 1..<before, true)
        }
        let reach = length + 2
        if let after {
            var end = after + 1
            while end < used.count, !used[end], end - after <= reach { end += 1 }
            if end > after + 1 { return (after + 1..<end, false) }
        }
        if let before {
            var start = before
            while start > 0, !used[start - 1], before - start < reach { start -= 1 }
            if start < before { return (start..<before, false) }
        }
        guard after == nil, before == nil, used.count <= length * 2 + 4,
              !used.contains(true), !used.isEmpty else { return nil }
        return (0..<used.count, false)
    }

    /// Compares two short stretches, cheapest pairing first. One word may
    /// stand for two on the other side ("some thing" for "something").
    private static func fill(
        _ text: [String], _ reading: [String], limit: Double
    ) -> [Range<Int>?] {
        let n = text.count, m = reading.count
        let skip = 0.6
        var cost = [[Double]](
            repeating: [Double](repeating: .infinity, count: m + 1), count: n + 1
        )
        var step = [[(Int, Int)]](
            repeating: [(Int, Int)](repeating: (0, 0), count: m + 1), count: n + 1
        )
        cost[0][0] = 0
        for i in 0...n {
            for j in 0...m where cost[i][j] < .infinity {
                func offer(_ di: Int, _ dj: Int, _ extra: Double) {
                    guard i + di <= n, j + dj <= m,
                          cost[i][j] + extra < cost[i + di][j + dj] else { return }
                    cost[i + di][j + dj] = cost[i][j] + extra
                    step[i + di][j + dj] = (di, dj)
                }
                offer(1, 0, skip)
                offer(0, 1, skip)
                func pair(_ di: Int, _ dj: Int) {
                    guard i + di <= n, j + dj <= m else { return }
                    let gap = difference(
                        text[i..<i + di].joined(), reading[j..<j + dj].joined()
                    )
                    if gap <= limit { offer(di, dj, gap + (di + dj > 2 ? 0.2 : 0)) }
                }
                pair(1, 1)
                pair(1, 2)
                pair(2, 1)
            }
        }
        var out = [Range<Int>?](repeating: nil, count: n)
        var i = n, j = m
        while i > 0 || j > 0 {
            let (di, dj) = step[i][j]
            guard di + dj > 0 else { break }
            if di > 0, dj > 0 {
                for k in 1...di { out[i - k] = (j - dj)..<j }
            }
            i -= di
            j -= dj
        }
        return out
    }

    /// 0 for the same word, 1 for words with nothing in common. In numbers,
    /// letters count as the digits they look like: "roo6" is close to 1906.
    static func difference(_ a: String, _ b: String) -> Double {
        if a == b { return 0 }
        let isNumber = a.contains(where: \.isNumber) || b.contains(where: \.isNumber)
        let a = isNumber ? digits(a) : Array(a)
        let b = isNumber ? digits(b) : Array(b)
        guard !a.isEmpty, !b.isEmpty else { return 1 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var corner = row[0]
            row[0] = i
            for j in 1...b.count {
                let next = min(row[j] + 1, row[j - 1] + 1, corner + (a[i - 1] == b[j - 1] ? 0 : 1))
                corner = row[j]
                row[j] = next
            }
        }
        return Double(row[b.count]) / Double(max(a.count, b.count))
    }

    /// The word as a number, if all of it could be one.
    private static func digits(_ word: String) -> [Character] {
        let digits = word.map { $0.isNumber ? $0 : digitLike[$0] }
        return digits.contains(nil) ? Array(word) : digits.compactMap(\.self)
    }

    private static let digitLike: [Character: Character] = [
        "o": "0", "i": "1", "l": "1", "r": "1", "j": "1", "s": "5",
        "z": "2", "g": "9", "q": "9", "b": "6",
    ]
}
