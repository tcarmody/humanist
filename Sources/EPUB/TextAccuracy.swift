import Foundation

/// How closely a converted text matches a reference text.
///
/// `CorpusMetrics.uniqueWords` only asks "do the same words occur
/// somewhere?". That can't see scrambled reading order, repeated
/// passages, or most small errors. This type compares the two texts
/// as sequences instead.
///
/// Error rates are edits divided by reference length, so 0 is perfect
/// and values above 1 are possible when a lot of text was added.
public struct TextAccuracy: Sendable, Equatable {
    public var referenceCharacters: Int
    public var referenceWords: Int
    public var actualWords: Int
    /// Fewest single-character insertions, deletions and substitutions
    /// that turn the actual text into the reference.
    public var characterEdits: Int
    /// The same, counted in whole words.
    public var wordEdits: Int
    /// Reference words with no counterpart anywhere in the actual text.
    /// Ignores order, so moved text doesn't count.
    public var missingWords: Int
    /// Actual words with no counterpart anywhere in the reference.
    public var extraWords: Int
    /// Words inside passages that occur more often than in the reference.
    public var repeatedWords: Int
    /// Short word sequences that occur exactly once on each side.
    public var orderAnchors: Int
    /// How many of `orderAnchors` can be read in the reference's order.
    public var orderAnchorsInOrder: Int

    public init(
        referenceCharacters: Int = 0,
        referenceWords: Int = 0,
        actualWords: Int = 0,
        characterEdits: Int = 0,
        wordEdits: Int = 0,
        missingWords: Int = 0,
        extraWords: Int = 0,
        repeatedWords: Int = 0,
        orderAnchors: Int = 0,
        orderAnchorsInOrder: Int = 0
    ) {
        self.referenceCharacters = referenceCharacters
        self.referenceWords = referenceWords
        self.actualWords = actualWords
        self.characterEdits = characterEdits
        self.wordEdits = wordEdits
        self.missingWords = missingWords
        self.extraWords = extraWords
        self.repeatedWords = repeatedWords
        self.orderAnchors = orderAnchors
        self.orderAnchorsInOrder = orderAnchorsInOrder
    }

    /// CER. Nil when the reference is empty.
    public var characterErrorRate: Double? {
        Self.ratio(characterEdits, referenceCharacters)
    }
    /// WER. Nil when the reference is empty.
    public var wordErrorRate: Double? {
        Self.ratio(wordEdits, referenceWords)
    }
    public var missingWordRate: Double? {
        Self.ratio(missingWords, referenceWords)
    }
    public var extraWordRate: Double? {
        Self.ratio(extraWords, actualWords)
    }
    public var repeatedWordRate: Double? {
        Self.ratio(repeatedWords, actualWords)
    }
    /// 1 when every shared passage is in the reference's order. Two
    /// swapped halves score 0.5. Nil when no passage is shared.
    public var readingOrderScore: Double? {
        Self.ratio(orderAnchorsInOrder, orderAnchors)
    }

    private static func ratio(_ part: Int, _ whole: Int) -> Double? {
        whole > 0 ? Double(part) / Double(whole) : nil
    }

    /// Pool counts across books, so long books weigh more than short
    /// ones (the usual way to report CER and WER over a corpus).
    public static func + (a: TextAccuracy, b: TextAccuracy) -> TextAccuracy {
        TextAccuracy(
            referenceCharacters: a.referenceCharacters + b.referenceCharacters,
            referenceWords: a.referenceWords + b.referenceWords,
            actualWords: a.actualWords + b.actualWords,
            characterEdits: a.characterEdits + b.characterEdits,
            wordEdits: a.wordEdits + b.wordEdits,
            missingWords: a.missingWords + b.missingWords,
            extraWords: a.extraWords + b.extraWords,
            repeatedWords: a.repeatedWords + b.repeatedWords,
            orderAnchors: a.orderAnchors + b.orderAnchors,
            orderAnchorsInOrder: a.orderAnchorsInOrder + b.orderAnchorsInOrder
        )
    }
}

public enum TextAccuracyScorer {

    /// Words per sequence when checking reading order.
    static let orderSequenceLength = 4
    /// Words per sequence when looking for repeated passages. Longer
    /// than the order check, so stock phrases don't count.
    static let repeatSequenceLength = 8

    /// Compare two word lists from `ComparableText.words(in:)`.
    public static func score(
        actual: [String], reference: [String]
    ) -> TextAccuracy {
        var wordIDs = SymbolTable<String>()
        let actualIDs = actual.map { wordIDs.id(for: $0) }
        let referenceIDs = reference.map { wordIDs.id(for: $0) }

        var characterIDs = SymbolTable<Character>()
        let actualCharacters = actual.joined(separator: " ")
            .map { characterIDs.id(for: $0) }
        let referenceCharacters = reference.joined(separator: " ")
            .map { characterIDs.id(for: $0) }

        // Signed count per word: positive = the reference has more.
        var balance = [Int](repeating: 0, count: wordIDs.count)
        for id in referenceIDs { balance[Int(id)] += 1 }
        for id in actualIDs { balance[Int(id)] -= 1 }

        let order = readingOrder(actual: actualIDs, reference: referenceIDs)
        return TextAccuracy(
            referenceCharacters: referenceCharacters.count,
            referenceWords: referenceIDs.count,
            actualWords: actualIDs.count,
            characterEdits: EditDistance.distance(
                actualCharacters, referenceCharacters,
                symbolCount: characterIDs.count
            ),
            wordEdits: EditDistance.distance(
                actualIDs, referenceIDs, symbolCount: wordIDs.count
            ),
            missingWords: balance.reduce(0) { $0 + max(0, $1) },
            extraWords: balance.reduce(0) { $0 + max(0, -$1) },
            repeatedWords: repeatedWords(
                actual: actualIDs, reference: referenceIDs
            ),
            orderAnchors: order.anchors,
            orderAnchorsInOrder: order.inOrder
        )
    }

    /// Where a page sample sits inside a whole book.
    public struct Location: Sendable, Equatable {
        public var range: Range<Int>
        /// Word edits between the sample and `range`, over sample length.
        public var errorRate: Double
    }

    /// Find the stretch of `reference` that best matches `sample`. Nil
    /// when nothing matches well enough to trust.
    public static func locate(
        sample: [String], in reference: [String],
        maximumErrorRate: Double = 0.6
    ) -> Location? {
        guard !sample.isEmpty, !reference.isEmpty else { return nil }
        var ids = SymbolTable<String>()
        let sampleIDs = sample.map { ids.id(for: $0) }
        let referenceIDs = reference.map { ids.id(for: $0) }
        let found = EditDistance.bestSubstring(
            of: referenceIDs, matching: sampleIDs, symbolCount: ids.count
        )
        let rate = Double(found.distance) / Double(sample.count)
        guard rate <= maximumErrorRate, !found.range.isEmpty else { return nil }
        return Location(range: found.range, errorRate: rate)
    }

    /// The stretch of the reference that a page sample should have
    /// produced, agreed between several readings of the same pages.
    ///
    /// Each reading alone would hide its own losses: a mode that drops
    /// the last page would be scored against a stretch without it. So
    /// start from the closest reading and widen to cover any other
    /// reading that overlaps it.
    public static func sharedRange(
        of readings: [[String]], in reference: [String]
    ) -> Range<Int>? {
        let located = readings
            .compactMap { locate(sample: $0, in: reference) }
            .sorted { $0.errorRate < $1.errorRate }
        guard var range = located.first?.range else { return nil }
        for other in located.dropFirst() where other.range.overlaps(range) {
            range = min(range.lowerBound, other.range.lowerBound)
                ..< max(range.upperBound, other.range.upperBound)
        }
        return range
    }

    // MARK: - Reading order

    static func readingOrder(
        actual: [Int32], reference: [Int32]
    ) -> (anchors: Int, inOrder: Int) {
        let n = orderSequenceLength
        let actualPositions = uniquePositions(sequenceHashes(actual, length: n))
        let referencePositions = uniquePositions(
            sequenceHashes(reference, length: n)
        )
        // Reference positions of shared sequences, in the actual order.
        let shared = actualPositions
            .compactMap { hash, position in
                referencePositions[hash].map { (position, $0) }
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
        return (shared.count, longestIncreasingRun(shared))
    }

    private static func uniquePositions(_ hashes: [UInt64]) -> [UInt64: Int] {
        var positions: [UInt64: Int] = [:]
        positions.reserveCapacity(hashes.count)
        for (i, hash) in hashes.enumerated() {
            // -1 marks a sequence seen more than once.
            positions[hash] = positions[hash] == nil ? i : -1
        }
        return positions.filter { $0.value >= 0 }
    }

    /// Length of the longest strictly increasing subsequence.
    static func longestIncreasingRun(_ values: [Int]) -> Int {
        // tails[k] = smallest last value of an increasing run of k + 1.
        var tails: [Int] = []
        for value in values {
            var low = 0
            var high = tails.count
            while low < high {
                let mid = (low + high) / 2
                if tails[mid] < value { low = mid + 1 } else { high = mid }
            }
            if low == tails.count { tails.append(value) } else { tails[low] = value }
        }
        return tails.count
    }

    // MARK: - Repeated passages

    static func repeatedWords(actual: [Int32], reference: [Int32]) -> Int {
        let n = repeatSequenceLength
        var allowed: [UInt64: Int] = [:]
        for hash in sequenceHashes(reference, length: n) {
            allowed[hash, default: 0] += 1
        }
        var seen: [UInt64: Int] = [:]
        var covered = 0
        var coveredUpTo = 0
        for (i, hash) in sequenceHashes(actual, length: n).enumerated() {
            // Text the reference lacks is an error, not a repeat, until
            // it appears a second time.
            let limit = max(1, allowed[hash] ?? 0)
            let count = (seen[hash] ?? 0) + 1
            seen[hash] = count
            if count > limit {
                covered += i + n - max(i, coveredUpTo)
                coveredUpTo = i + n
            }
        }
        return covered
    }

    /// 64-bit hash of every run of `length` words.
    private static func sequenceHashes(
        _ words: [Int32], length: Int
    ) -> [UInt64] {
        guard words.count >= length else { return [] }
        return (0...(words.count - length)).map { start in
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for i in start..<(start + length) {
                hash = (hash ^ UInt64(UInt32(bitPattern: words[i])))
                    &* 0x9e37_79b9_7f4a_7c15
                hash ^= hash >> 32
            }
            return hash
        }
    }
}

/// Numbers distinct symbols 0, 1, 2… so comparisons work on integers.
struct SymbolTable<Symbol: Hashable> {
    private var ids: [Symbol: Int32] = [:]
    var count: Int { ids.count }

    mutating func id(for symbol: Symbol) -> Int32 {
        if let id = ids[symbol] { return id }
        let id = Int32(ids.count)
        ids[symbol] = id
        return id
    }
}

/// Exact edit distance, fast enough for whole books.
///
/// Uses Myers' bit-parallel algorithm in Hyyrö's block form: 64 rows of
/// the usual table are handled per machine word. `distance` also limits
/// work to a band around the diagonal and widens it until the answer is
/// proven, so near-identical books cost very little.
enum EditDistance {

    static func distance(
        _ a: [Int32], _ b: [Int32], symbolCount: Int
    ) -> Int {
        // Shared ends never change the distance.
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] {
            start += 1
        }
        var endA = a.count
        var endB = b.count
        while endA > start, endB > start, a[endA - 1] == b[endB - 1] {
            endA -= 1
            endB -= 1
        }
        let rows = Array(a[start..<endA])
        let columns = Array(b[start..<endB])
        if rows.isEmpty { return columns.count }
        if columns.isEmpty { return rows.count }

        var band = max(64, abs(rows.count - columns.count))
        while true {
            // Every value is the cost of a real alignment, so the
            // result is never too low, and it is exact once it fits
            // inside the band.
            let result = sweep(
                rows: rows, columns: columns, symbolCount: symbolCount,
                band: band, freeStart: false
            ).total
            if result <= band { return result }
            band = min(result, band * 4)
        }
    }

    /// The part of `text` with the smallest edit distance to `pattern`.
    /// Ties go to the longer part.
    static func bestSubstring(
        of text: [Int32], matching pattern: [Int32], symbolCount: Int
    ) -> (range: Range<Int>, distance: Int) {
        let forward = bestEnd(
            text: text, pattern: pattern, symbolCount: symbolCount,
            freeStart: true
        )
        // Read back from that end, which is now fixed, to find where
        // the match starts.
        let backward = bestEnd(
            text: Array(text[0..<forward.end].reversed()),
            pattern: Array(pattern.reversed()),
            symbolCount: symbolCount, freeStart: false
        )
        return ((forward.end - backward.end)..<forward.end, forward.distance)
    }

    private static func bestEnd(
        text: [Int32], pattern: [Int32], symbolCount: Int, freeStart: Bool
    ) -> (end: Int, distance: Int) {
        let steps = sweep(
            rows: pattern, columns: text, symbolCount: symbolCount,
            band: pattern.count + text.count, freeStart: freeStart
        ).lastRowSteps
        var value = pattern.count
        var best = (end: 0, distance: value)
        for (column, step) in steps.enumerated() {
            value += Int(step)
            if value <= best.distance { best = (column + 1, value) }
        }
        return best
    }

    /// Fill the edit table 64 rows at a time, left to right.
    ///
    /// `steps[j]` is the change between column j and j + 1 along the
    /// bottom edge of the rows done so far. Cells outside the band are
    /// treated as pure insertions or deletions.
    private static func sweep(
        rows: [Int32], columns: [Int32], symbolCount: Int,
        band: Int, freeStart: Bool
    ) -> (total: Int, lastRowSteps: [Int8]) {
        var steps = [Int8](repeating: freeStart ? 0 : 1, count: columns.count)
        var matches = [UInt64](repeating: 0, count: symbolCount)
        // Table value at the bottom edge, at the band's first column.
        var edge = 0
        var first = 0

        rows.withUnsafeBufferPointer { rows in
        columns.withUnsafeBufferPointer { columns in
        steps.withUnsafeMutableBufferPointer { steps in
        matches.withUnsafeMutableBufferPointer { matches in
            var top = 0
            while top < rows.count {
                let height = min(64, rows.count - top)
                let newFirst = min(columns.count, max(0, top - band))
                while first < newFirst {
                    edge += Int(steps[first])
                    first += 1
                }
                let end = min(columns.count, top + height + band)

                for bit in 0..<height {
                    matches[Int(rows[top + bit])] |= 1 << UInt64(bit)
                }
                let bottomBit: UInt64 = 1 << UInt64(height - 1)
                var plus = ~UInt64(0)
                var minus: UInt64 = 0
                var column = first
                while column < end {
                    var equal = matches[Int(columns[column])]
                    let stepIn = steps[column]
                    let vertical = equal | minus
                    if stepIn < 0 { equal |= 1 }
                    let horizontal =
                        (((equal & plus) &+ plus) ^ plus) | equal
                    var up = minus | ~(horizontal | plus)
                    var down = plus & horizontal
                    steps[column] = up & bottomBit != 0
                        ? 1 : (down & bottomBit != 0 ? -1 : 0)
                    up <<= 1
                    down <<= 1
                    if stepIn < 0 { down |= 1 } else if stepIn > 0 { up |= 1 }
                    plus = down | ~(vertical | up)
                    minus = up & vertical
                    column += 1
                }
                for bit in 0..<height { matches[Int(rows[top + bit])] = 0 }
                edge += height
                top += height
            }
        }}}}

        let total = steps[first...].reduce(edge) { $0 + Int($1) }
        return (total, steps)
    }
}
