import Foundation

/// Pairs the paragraphs of two editions or translations of one work.
///
/// It needs no model. Editions in one language share their words.
/// Translations share names, numbers and words that look alike; from the
/// passages these pair, it learns which words stand for which, and pairs the
/// rest with those.
public struct EditionMatcher: Sendable {

    /// Paragraphs that say the same. Either side can have several, or none.
    public struct Row: Equatable, Sendable {
        public var left: Range<Int>
        public var right: Range<Int>
        /// False where only the order and the length of the paragraphs speak
        /// for the pair.
        public var isSure: Bool

        public init(left: Range<Int>, right: Range<Int>, isSure: Bool) {
            self.left = left
            self.right = right
            self.isSure = isSure
        }

        public var isPair: Bool { !left.isEmpty && !right.isEmpty }
    }

    /// Two paragraphs the user says belong together.
    public struct Point: Hashable, Codable, Sendable {
        public let left: Int
        public let right: Int

        public init(left: Int, right: Int) {
            self.left = left
            self.right = right
        }
    }

    /// Every paragraph of both, in order, in rows.
    ///
    /// - Parameter points: Pairs that are certain. The rest is fitted
    ///   between them.
    public static func match(_ left: [String], _ right: [String], points: [Point] = []) -> [Row] {
        let sides = Sides(left, right)
        // Points that cross can't both hold; the first ones given win.
        var fixed: [Point] = []
        for point in points where left.indices.contains(point.left) && right.indices.contains(point.right) {
            if fixed.allSatisfy({
                ($0.left < point.left && $0.right < point.right) || ($0.left > point.left && $0.right > point.right)
            }) { fixed.append(point) }
        }
        fixed.sort { $0.left < $1.left }

        var lexicon = sides.sameWords()
        var chain = sides.chain(lexicon, fixed)
        // Each round reads the pairs of the one before.
        for _ in 0..<3 where !sides.isOneLanguage {
            lexicon = sides.learned(from: chain)
            chain = sides.chain(lexicon, fixed)
        }
        return sides.rows(sides.withoutStrays(chain), fixed)
    }

    private struct Cell {
        let left: Int32
        let right: Int32
        let gain: Float
    }

    /// For each word of the left, the words of the right that stand for it
    /// and how surely.
    private typealias Lexicon = [[(word: Int32, trust: Float)]]

    private struct Side {
        /// The different words of each paragraph.
        var words: [[Int32]] = []
        var lengths: [Int] = []
        /// How many paragraphs have each word.
        var spread: [Int32] = []
        var names: [String] = []
        /// Characters before each paragraph, and in all.
        var starts: [Int] = [0]
        /// The different words of each paragraph, counted together.
        var size = 0

        init(_ paragraphs: [String]) {
            var ids: [String: Int32] = [:]
            for text in paragraphs {
                var seen: Set<Int32> = []
                for word in Side.words(of: text) {
                    let id = ids[word] ?? {
                        let new = Int32(names.count)
                        ids[word] = new
                        names.append(word)
                        spread.append(0)
                        return new
                    }()
                    if seen.insert(id).inserted { spread[Int(id)] += 1 }
                }
                words.append(seen.sorted())
                size += seen.count
                lengths.append(text.count)
                starts.append(starts.last! + text.count + 1)
            }
        }

        /// How much a word says: a rare one much, a common one little.
        func weight(_ word: Int32) -> Float {
            Float(log(Double(words.count + 1) / Double(spread[Int(word)])))
        }

        /// Many times as long as the others. Such a paragraph has the words
        /// of almost any passage.
        func isVeryLong(_ paragraph: Int) -> Bool {
            words[paragraph].count * words.count > 4 * size
        }

        /// How likely this many words of the book have this one among them.
        func chance(of word: Int32, among count: Int) -> Float {
            1 - exp(-Float(count) * Float(spread[Int(word)]) / Float(size))
        }

        /// What these words are expected to share with so many others.
        func shared(_ words: [Int32], among count: Int, _ most: Int32) -> Float {
            words.reduce(0) {
                spread[Int($1)] > most ? $0 : $0 + chance(of: $1, among: count) * weight($1, among: count)
            }
        }

        /// What the word says when it is found among this many.
        func weight(_ word: Int32, among count: Int) -> Float {
            min(weight(word), -log(chance(of: word, among: count)))
        }

        /// Words by their beginning, which most forms of a word share, and
        /// in Latin letters, so that Τηλέμαχος can meet Telemachus.
        static func words(of text: String) -> [String] {
            var plain = text
            if text.unicodeScalars.contains(where: { $0.value > 0x24F && $0.properties.isAlphabetic }) {
                plain = text.applyingTransform(.toLatin, reverse: false) ?? text
            }
            plain = plain.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            return plain.split { !$0.isLetter && !$0.isNumber }.map { String($0.prefix(6)) }
        }
    }

    private struct Sides {
        let left: Side
        let right: Side

        init(_ left: [String], _ right: [String]) {
            self.left = Side(left)
            self.right = Side(right)
        }

        /// Of all the words on the smaller side, most are on the other too.
        var isOneLanguage: Bool {
            let other = Set(right.names)
            var shared = 0.0, all = 0.0
            for (index, name) in left.names.enumerated() {
                let count = Double(left.spread[index])
                all += count
                if other.contains(name) { shared += count }
            }
            return all > 0 && shared / all > 0.8
        }

        func sameWords() -> Lexicon {
            let ids = Dictionary(uniqueKeysWithValues: right.names.enumerated().map { ($1, Int32($0)) })
            return left.names.map { name in ids[name].map { [(word: $0, trust: Float(1))] } ?? [] }
        }

        /// Words that turn up in the same pairs more than chance would have
        /// it.
        func learned(from chain: [Cell]) -> Lexicon {
            var together: [Int64: Int32] = [:]
            var leftCount = [Int32](repeating: 0, count: left.names.count)
            var rightCount = [Int32](repeating: 0, count: right.names.count)
            for row in groups(chain) where row.left.count + row.right.count <= 8 {
                let ours = Set(row.left.flatMap { left.words[$0] })
                let theirs = Set(row.right.flatMap { right.words[$0] })
                // A very long paragraph says little about single words.
                guard ours.count * theirs.count < 40_000 else { continue }
                for word in ours { leftCount[Int(word)] += 1 }
                for word in theirs { rightCount[Int(word)] += 1 }
                for a in ours { for b in theirs { together[Int64(a) << 32 | Int64(b), default: 0] += 1 } }
            }
            var out = sameWords().map { $0.map { ($0.word, $0.trust * 0.7) } }
            for (key, count) in together where count >= 2 {
                let a = Int(key >> 32), b = Int(key & 0xFFFF_FFFF)
                let trust = 2 * (Float(count) - 0.5) / Float(leftCount[a] + rightCount[b])
                guard trust > 0.3 else { continue }
                if let index = out[a].firstIndex(where: { $0.0 == Int32(b) }) {
                    out[a][index].1 = max(out[a][index].1, trust)
                } else {
                    out[a].append((Int32(b), trust))
                }
            }
            return out.map { Array($0.sorted { ($0.1, $1.0) > ($1.1, $0.0) }.prefix(4)).map { (word: $0.0, trust: $0.1) } }
        }

        /// The pairs, in order on both sides, that share the most.
        func chain(_ lexicon: Lexicon, _ fixed: [Point]) -> [Cell] {
            guard !left.words.isEmpty, !right.words.isEmpty else { return [] }
            var places = [[(at: Int32, weight: Float)]](repeating: [], count: right.names.count)
            for (index, words) in right.words.enumerated() {
                let isLong = right.isVeryLong(index)
                for word in words {
                    places[Int(word)].append((
                        Int32(index), isLong ? right.weight(word, among: words.count) : right.weight(word)
                    ))
                }
            }
            // Words on every tenth page say nothing of the place.
            let most = Int32(max(20, min(left.words.count, right.words.count) / 25))
            let rightWeights = right.words.map { $0.reduce(Float(0)) { $0 + right.weight($1) } }
            var cells: [Cell] = []
            var sums = [Float](repeating: 0, count: right.words.count)
            for (index, words) in left.words.enumerated() {
                var touched: [Int32] = []
                var own: Float = 0
                let isLong = left.isVeryLong(index)
                for word in words {
                    own += left.weight(word)
                    guard left.spread[Int(word)] <= most else { continue }
                    let weight = isLong ? left.weight(word, among: words.count) : left.weight(word)
                    for (other, trust) in lexicon[Int(word)] where right.spread[Int(other)] <= most {
                        for place in places[Int(other)] {
                            if sums[Int(place.at)] == 0 { touched.append(place.at) }
                            sums[Int(place.at)] += min(weight, place.weight) * trust
                        }
                    }
                }
                let allowed = window(of: index, fixed)
                for place in touched {
                    let shared = sums[Int(place)]
                    sums[Int(place)] = 0
                    guard allowed.contains(Int(place)) else { continue }
                    // Long paragraphs share more by chance.
                    var chance = 1.5 + 0.06 * min(own, rightWeights[Int(place)])
                    if shared > chance {
                        let other = right.words[Int(place)]
                        if isLong && words.count >= other.count {
                            chance += right.shared(other, among: words.count, most)
                        } else if right.isVeryLong(Int(place)) {
                            chance += left.shared(words, among: other.count, most)
                        }
                    }
                    if shared > chance {
                        cells.append(Cell(left: Int32(index), right: place, gain: shared - chance))
                    }
                }
            }
            for point in fixed { cells.append(Cell(left: Int32(point.left), right: Int32(point.right), gain: 100_000)) }
            return best(cells)
        }

        /// The right paragraphs that this one may stand beside.
        private func window(of index: Int, _ fixed: [Point]) -> Range<Int> {
            var low = 0, high = right.words.count
            for point in fixed {
                if point.left <= index { low = max(low, point.right) }
                if point.left >= index { high = min(high, point.right + 1) }
            }
            return low..<max(low, high)
        }

        /// The chain of pairs with the highest gain. A paragraph may be
        /// divided over neighbors, but not over places far apart.
        private func best(_ cells: [Cell]) -> [Cell] {
            let cells = cells.sorted { ($0.left, $0.right) < ($1.left, $1.right) }
            // Passing over a paragraph costs a little, so that of a text that
            // is there several times, one copy is followed.
            func way(_ cell: Cell) -> Float { 0.01 * Float(cell.left + cell.right) }
            // The best chain that ends at or before each right paragraph.
            var tree = [(gain: Float, cell: Int)](repeating: (-.infinity, -1), count: right.words.count + 1)
            var totals = [Float](repeating: 0, count: cells.count)
            var before = [Int](repeating: -1, count: cells.count)
            /// The last pair of each right paragraph.
            var latest = [Int](repeating: -1, count: right.words.count)
            var final = (gain: Float(0), cell: -1)
            var start = 0
            while start < cells.count {
                var end = start
                while end < cells.count, cells[end].left == cells[start].left {
                    let cell = cells[end]
                    var found = (gain: Float(0), cell: -1)
                    func consider(_ gain: Float, _ number: Int) {
                        if gain > found.gain { found = (gain, number) }
                    }
                    var at = Int(cell.right)
                    while at > 0 {
                        consider(tree[at].gain - way(cell), tree[at].cell)
                        at &= at - 1
                    }
                    var near = end - 1
                    while near >= start, cell.right - cells[near].right <= 4 {
                        consider(totals[near] + way(cells[near]) - way(cell), near)
                        near -= 1
                    }
                    // Of lines that are the same, the one that comes next.
                    if cell.right > 0, case let last = latest[Int(cell.right) - 1], last >= 0,
                       cells[last].left == cell.left - 1 {
                        consider(totals[last] + way(cells[last]) - way(cell) + 0.5, last)
                    }
                    let above = latest[Int(cell.right)]
                    if above >= 0, cell.left - cells[above].left <= 4 {
                        consider(totals[above] + way(cells[above]) - way(cell), above)
                    }
                    before[end] = found.cell
                    totals[end] = found.gain + cell.gain
                    if totals[end] > final.gain { final = (totals[end], end) }
                    end += 1
                }
                for number in start..<end {
                    let cell = cells[number], gain = totals[number] + way(cell)
                    latest[Int(cell.right)] = number
                    var at = Int(cell.right) + 1
                    while at < tree.count {
                        if gain > tree[at].gain { tree[at] = (gain, number) }
                        at += at & -at
                    }
                }
                start = end
            }
            var out: [Cell] = []
            var at = final.cell
            while at >= 0 {
                out.append(cells[at])
                at = before[at]
            }
            return withoutBridges(out.reversed())
        }

        /// A weak pair between two paragraphs that each have a strong one
        /// elsewhere is chance, and would join two rows into one.
        private func withoutBridges(_ chain: [Cell]) -> [Cell] {
            var ours: [Int32: Float] = [:], theirs: [Int32: Float] = [:]
            for cell in chain {
                ours[cell.left] = max(ours[cell.left] ?? 0, cell.gain)
                theirs[cell.right] = max(theirs[cell.right] ?? 0, cell.gain)
            }
            return chain.filter { $0.gain >= 0.4 * min(ours[$0.left]!, theirs[$0.right]!) }
        }

        /// Where one book has what the other hasn't, some paragraphs still share
        /// a few words. Such pairs are weak and stand alone or among others
        /// as weak.
        func withoutStrays(_ chain: [Cell]) -> [Cell] {
            let most = log(Float(min(left.words.count, right.words.count) + 1))
            /// What the pairs nearby share, and how many there are at least
            /// before and after.
            func support(_ index: Int) -> (gain: Float, pairs: Int) {
                var sum: Float = 0, pairs = Int.max
                for step in [-1, 1] {
                    var at = index + step, count = 0
                    while chain.indices.contains(at),
                          abs(chain[at].left - chain[index].left) <= 12, abs(chain[at].right - chain[index].right) <= 12 {
                        sum += chain[at].gain
                        count += 1
                        at += step
                    }
                    pairs = min(pairs, count)
                }
                return (sum, pairs)
            }
            return chain.indices.filter { index in
                guard chain[index].gain < 4 * most else { return true }
                let nearby = support(index)
                if nearby.gain < 2 * most { return false }
                // Short lines share little, but one after another.
                guard chain[index].gain < 2 * most, nearby.pairs < 6 else { return true }
                let around = chain[max(0, index - 8)..<min(chain.count, index + 9)].map(\.gain).sorted()
                return around[around.count / 2] >= 0.4 * most
            }.map { chain[$0] }
        }

        /// Pairs that have a paragraph in common are one row.
        private func groups(_ chain: [Cell]) -> [Row] {
            var out: [Row] = []
            for cell in chain {
                let a = Int(cell.left), b = Int(cell.right)
                if let last = out.last, a < last.left.upperBound || b < last.right.upperBound {
                    out[out.count - 1].left = last.left.lowerBound..<max(a + 1, last.left.upperBound)
                    out[out.count - 1].right = last.right.lowerBound..<max(b + 1, last.right.upperBound)
                } else {
                    out.append(Row(left: a..<(a + 1), right: b..<(b + 1), isSure: true))
                }
            }
            return out
        }

        func rows(_ chain: [Cell], _ fixed: [Point]) -> [Row] {
            var out: [Row] = []
            var a = 0, b = 0
            for row in groups(chain) {
                out += between(a..<row.left.lowerBound, b..<row.right.lowerBound)
                out.append(row)
                (a, b) = (row.left.upperBound, row.right.upperBound)
            }
            return out + between(a..<left.words.count, b..<right.words.count)
        }

        /// What lies between two sure pairs: fitted by length, if there is
        /// about as much of it on both sides.
        private func between(_ ours: Range<Int>, _ theirs: Range<Int>) -> [Row] {
            if ours.isEmpty && theirs.isEmpty { return [] }
            let apart = [
                Row(left: ours, right: theirs.lowerBound..<theirs.lowerBound, isSure: true),
                Row(left: ours.upperBound..<ours.upperBound, right: theirs, isSure: true),
            ].filter { !$0.left.isEmpty || !$0.right.isEmpty }
            guard !ours.isEmpty, !theirs.isEmpty, ours.count * theirs.count <= 250_000,
                  max(ours.count, theirs.count) <= 20 + 4 * min(ours.count, theirs.count) else { return apart }
            let scale = Double(right.starts.last!) / Double(max(1, left.starts.last!))
            /// How badly two stretches fit, as in Gale and Church's method.
            func misfit(_ one: Range<Int>, _ other: Range<Int>) -> Double {
                let a = Double(left.starts[one.upperBound] - left.starts[one.lowerBound]) * scale
                let b = Double(right.starts[other.upperBound] - right.starts[other.lowerBound])
                return abs(a - b) / (6.8 * (a + b)).squareRoot()
            }
            let width = theirs.count + 1
            var costs = [Double](repeating: .infinity, count: (ours.count + 1) * width)
            var steps = [(Int, Int)](repeating: (0, 0), count: costs.count)
            costs[0] = 0
            let moves: [(Int, Int, Double)] = [(1, 1, 0), (1, 2, 1.5), (2, 1, 1.5), (1, 0, 3), (0, 1, 3)]
            for i in 0...ours.count {
                for j in 0...theirs.count where i + j > 0 {
                    for (di, dj, extra) in moves where i >= di && j >= dj {
                        let from = costs[(i - di) * width + j - dj]
                        guard from < .infinity else { continue }
                        let one = (ours.lowerBound + i - di)..<(ours.lowerBound + i)
                        let other = (theirs.lowerBound + j - dj)..<(theirs.lowerBound + j)
                        let cost = from + extra + (di > 0 && dj > 0 ? misfit(one, other) : 0)
                        if cost < costs[i * width + j] {
                            costs[i * width + j] = cost
                            steps[i * width + j] = (di, dj)
                        }
                    }
                }
            }
            var i = ours.count, j = theirs.count, out: [Row] = []
            while i + j > 0 {
                let (di, dj) = steps[i * width + j]
                out.append(Row(
                    left: (ours.lowerBound + i - di)..<(ours.lowerBound + i),
                    right: (theirs.lowerBound + j - dj)..<(theirs.lowerBound + j),
                    isSure: di == 0 || dj == 0
                ))
                (i, j) = (i - di, j - dj)
            }
            return out.reversed()
        }
    }
}
