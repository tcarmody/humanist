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
                    Array(text[start..<end]), Array(reading[gap])
                ).enumerated() {
                    out[start + offset] = range.map {
                        gap.lowerBound + $0.lowerBound..<gap.lowerBound + $0.upperBound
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

    /// The unused words of the reading that stand where the gap is.
    private static func gap(
        after: Int?, before: Int?, length: Int, used: [Bool]
    ) -> Range<Int>? {
        if let after, let before, after < before,
           !used[(after + 1)..<before].contains(true),
           before - after - 1 <= length * 2 + 4 {
            return after + 1..<before
        }
        let reach = length + 2
        if let after {
            var end = after + 1
            while end < used.count, !used[end], end - after <= reach { end += 1 }
            if end > after + 1 { return after + 1..<end }
        }
        if let before {
            var start = before
            while start > 0, !used[start - 1], before - start < reach { start -= 1 }
            if start < before { return start..<before }
        }
        return after == nil && before == nil && used.count <= length * 2 + 4
            && !used.contains(true) && !used.isEmpty ? 0..<used.count : nil
    }

    /// Compares two short stretches, cheapest pairing first. One word may
    /// stand for two on the other side ("some thing" for "something").
    private static func fill(_ text: [String], _ reading: [String]) -> [Range<Int>?] {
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
                if i < n, j < m { offer(1, 1, difference(text[i], reading[j])) }
                if i < n, j + 1 < m {
                    offer(1, 2, 0.2 + difference(text[i], reading[j] + reading[j + 1]))
                }
                if i + 1 < n, j < m {
                    offer(2, 1, 0.2 + difference(text[i] + text[i + 1], reading[j]))
                }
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

    /// 0 for the same word, 1 for words with nothing in common.
    static func difference(_ a: String, _ b: String) -> Double {
        if a == b { return 0 }
        let a = Array(a), b = Array(b)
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
}
