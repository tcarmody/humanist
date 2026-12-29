import EPUB
import Foundation

/// One book as library chat needs it: a small copy of its sidecar in a form
/// that can be searched where it lies on disk.
///
/// A library of 3,450 books has 6.5 million passages worth finding. Their
/// vectors take 10 GB in memory even at half precision, and reading the
/// sidecars takes minutes. A digest is memory-mapped, so its pages belong to
/// the system's file cache and are given back when memory is short, and a new
/// book adds one file and leaves the others alone.
///
/// Vectors are stored with one byte per dimension. Passages under
/// `BookEmbeddingIndex.scrapLength` are left out unless the book has nothing
/// longer.
///
/// Layout, all little-endian: magic, header length (u32), JSON header, then
/// the sections in the order of `Layout`. A digest can always be made again
/// from its sidecar, so any change to the format only needs a new magic.
public struct BookDigest: Sendable {

    private static let magic = Array("HUMDIG\u{0}\u{1}".utf8)

    private struct Header: Codable {
        var sidecarSize: Int
        var sidecarModified: Double
        var backendIdentifier: String
        var dimension: Int
        var headings: [String]
        var hasEntities: Bool
        var passages: Int
        var names: Int
        var anchors: Int
        var nameBytes: Int
        var displayBytes: Int
        var textBytes: Int
    }

    /// Where each section starts.
    private struct Layout: Sendable {
        let chapters, paragraphs, norms, textEnds, nameEnds, displayEnds, anchorEnds: Int
        let anchors, vectors, names, displays, texts, end: Int

        init(_ h: Header, start: Int) {
            chapters = start
            paragraphs = chapters + h.passages * 4
            norms = paragraphs + h.passages * 4
            textEnds = norms + h.passages * 4
            nameEnds = textEnds + h.passages * 4
            displayEnds = nameEnds + h.names * 4
            anchorEnds = displayEnds + h.names * 4
            anchors = anchorEnds + h.names * 4
            vectors = anchors + h.anchors * 8
            names = vectors + h.passages * h.dimension
            displays = names + h.nameBytes
            texts = displays + h.displayBytes
            end = texts + h.textBytes
        }
    }

    private let data: Data
    private let layout: Layout
    public let backendIdentifier: String
    public let dimension: Int
    /// Chapter and section titles.
    public let headings: [String]
    /// False when the sidecar has no names and topics.
    public let hasEntities: Bool
    public let passageCount: Int
    public let nameCount: Int
    let sidecarSize: Int
    let sidecarModified: Double

    /// Nil when `data` isn't a complete digest.
    public init?(data: Data) {
        let data = data.startIndex == 0 ? data : Data(data)
        let prefix = Self.magic.count + 4
        guard data.count >= prefix, data.prefix(Self.magic.count).elementsEqual(Self.magic)
        else { return nil }
        let length = Int(data.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: Self.magic.count, as: UInt32.self))
        })
        guard data.count >= prefix + length,
              let header = try? JSONDecoder().decode(
                  Header.self, from: data.subdata(in: prefix..<(prefix + length))
              ),
              [header.dimension, header.passages, header.names, header.anchors,
               header.nameBytes, header.displayBytes, header.textBytes]
                  .allSatisfy({ (0...Int(UInt32.max)).contains($0) })
        else { return nil }
        let layout = Layout(header, start: prefix + length)
        guard layout.end == data.count else { return nil }
        self.data = data
        self.layout = layout
        backendIdentifier = header.backendIdentifier
        dimension = header.dimension
        headings = header.headings
        hasEntities = header.hasEntities
        passageCount = header.passages
        nameCount = header.names
        sidecarSize = header.sidecarSize
        sidecarModified = header.sidecarModified
    }

    // MARK: - Writing

    /// `size` and `modified` describe the sidecar's file, to notice later
    /// that it has changed.
    public static func encode(
        _ sidecar: EmbeddingsSidecar, size: Int = 0, modified: Double = 0
    ) throws -> Data {
        let dimension = sidecar.dimension
        func isScrap(_ entry: EmbeddingsSidecar.Entry) -> Bool {
            entry.text.map { $0.count < BookEmbeddingIndex.scrapLength } ?? false
        }
        let usable = sidecar.paragraphs.filter { $0.vector.count == dimension }
        let long = usable.filter { !isScrap($0) }
        let entries = (long.isEmpty ? usable : long).sorted {
            ($0.chapterIdx, $0.paragraphIdx) < ($1.chapterIdx, $1.paragraphIdx)
        }

        var chapters = Data(), paragraphs = Data(), norms = Data(), textEnds = Data()
        var texts = Data()
        var vectors = Data(capacity: entries.count * dimension)
        for entry in entries {
            chapters.append(UInt32(entry.chapterIdx))
            paragraphs.append(UInt32(entry.paragraphIdx))
            let largest = entry.vector.reduce(Float(0)) { max($0, abs($1)) }
            let scale = largest > 0 && largest.isFinite ? 127 / largest : 0
            var squares = 0
            let bytes = entry.vector.map { value -> UInt8 in
                let small = value.isFinite ? Int8((value * scale).rounded()) : 0
                squares += Int(small) * Int(small)
                return UInt8(bitPattern: small)
            }
            vectors.append(contentsOf: bytes)
            norms.append(squares > 0 ? (1 / Float(squares).squareRoot()).bitPattern : 0)
            texts.append(contentsOf: (entry.text ?? "").utf8)
            textEnds.append(UInt32(texts.count))
        }

        var names = Data(), displays = Data(), anchors = Data()
        var nameEnds = Data(), displayEnds = Data(), anchorEnds = Data()
        var anchorCount = 0
        let mentions = (sidecar.entities?.mentions ?? [:])
            .map { (name: Array($0.key.utf8), key: $0.key, anchors: $0.value) }
            .sorted { $0.name.lexicographicallyPrecedes($1.name) }
        for mention in mentions {
            names.append(contentsOf: mention.name)
            nameEnds.append(UInt32(names.count))
            displays.append(contentsOf: (sidecar.entities?.displayNames[mention.key] ?? "").utf8)
            displayEnds.append(UInt32(displays.count))
            for anchor in mention.anchors {
                anchors.append(UInt32(anchor.chapterIdx))
                anchors.append(UInt32(anchor.paragraphIdx))
            }
            anchorCount += mention.anchors.count
            anchorEnds.append(UInt32(anchorCount))
        }

        let header = try JSONEncoder().encode(Header(
            sidecarSize: size, sidecarModified: modified,
            backendIdentifier: sidecar.backendIdentifier, dimension: dimension,
            headings: sidecar.hierarchy?.flatNodes.map(\.title) ?? [],
            hasEntities: sidecar.entities != nil,
            passages: entries.count, names: mentions.count, anchors: anchorCount,
            nameBytes: names.count, displayBytes: displays.count, textBytes: texts.count
        ))
        var out = Data(magic)
        out.append(UInt32(header.count))
        for part in [header, chapters, paragraphs, norms, textEnds, nameEnds, displayEnds,
                     anchorEnds, anchors, vectors, names, displays, texts] {
            out.append(part)
        }
        return out
    }

    // MARK: - Passages

    public func position(of passage: Int) -> (chapterIdx: Int, paragraphIdx: Int) {
        data.withUnsafeBytes {
            (Self.number($0, layout.chapters, passage), Self.number($0, layout.paragraphs, passage))
        }
    }

    /// Nil when the sidecar has no text for it.
    public func text(of passage: Int) -> String? {
        let text = string(passage, ends: layout.textEnds, start: layout.texts)
        return text.isEmpty ? nil : text
    }

    /// How close every passage is to the question, as cosines in the order
    /// of the passages.
    public func scores(for query: Query) -> [Float] {
        guard query.values.count == dimension, passageCount > 0 else {
            return [Float](repeating: 0, count: passageCount)
        }
        let dimension = dimension
        return data.withUnsafeBytes { bytes -> [Float] in
            query.values.withUnsafeBufferPointer { q -> [Float] in
                guard let base = bytes.baseAddress, let q = q.baseAddress else { return [] }
                let vectors = base.advanced(by: layout.vectors)
                    .assumingMemoryBound(to: Int8.self)
                return (0..<passageCount).map { passage -> Float in
                    let vector = vectors.advanced(by: passage * dimension)
                    var sum: Int32 = 0
                    for i in 0..<dimension {
                        sum &+= Int32(vector[i]) &* Int32(q[i])
                    }
                    let norm = Float(bitPattern: UInt32(Self.number(bytes, layout.norms, passage)))
                    return Float(sum) * norm * query.inverseNorm
                }
            }
        }
    }

    /// A question's vector, ready to compare with digests.
    public struct Query: Sendable {
        let values: [Int16]
        let inverseNorm: Float

        public init(_ vector: [Float]) {
            // Small enough that a sum over the dimensions fits in 32 bits.
            let limit = min(Float(Int16.max), Float(Int32.max) / 127 / Float(max(vector.count, 1)))
            let largest = vector.reduce(Float(0)) { max($0, abs($1)) }
            let scale = largest > 0 && largest.isFinite ? limit.rounded(.down) / largest : 0
            values = vector.map { $0.isFinite ? Int16(($0 * scale).rounded()) : 0 }
            let squares = values.reduce(0) { $0 + Int($1) * Int($1) }
            inverseNorm = squares > 0 ? 1 / Float(squares).squareRoot() : 0
        }
    }

    // MARK: - Names and topics

    /// The place of `name`, a lowercase name as `BookEntityIndex` writes it.
    public func index(ofName name: String) -> Int? {
        let wanted = Array(name.utf8)
        var low = 0, high = nameCount
        while low < high {
            let middle = (low + high) / 2
            let order = withName(middle) { found -> Int in
                if found.elementsEqual(wanted) { return 0 }
                return found.lexicographicallyPrecedes(wanted) ? -1 : 1
            }
            if order == 0 { return middle }
            if order < 0 { low = middle + 1 } else { high = middle }
        }
        return nil
    }

    public func name(_ index: Int) -> String {
        string(index, ends: layout.nameEnds, start: layout.names)
    }

    /// The name as the book writes it, or nil.
    public func displayName(_ index: Int) -> String? {
        let name = string(index, ends: layout.displayEnds, start: layout.displays)
        return name.isEmpty ? nil : name
    }

    /// The name's UTF-8, without making a string of it.
    public func withName<T>(_ index: Int, _ body: (Slice<UnsafeRawBufferPointer>) -> T) -> T {
        data.withUnsafeBytes {
            body($0[Self.range($0, index, ends: layout.nameEnds, start: layout.names)])
        }
    }

    public func withDisplayName<T>(
        _ index: Int, _ body: (Slice<UnsafeRawBufferPointer>) -> T
    ) -> T {
        data.withUnsafeBytes {
            body($0[Self.range($0, index, ends: layout.displayEnds, start: layout.displays)])
        }
    }

    public func mentionCount(ofName index: Int) -> Int {
        data.withUnsafeBytes { Self.range($0, index, ends: layout.anchorEnds, start: 0).count }
    }

    /// Where the name occurs. Each place is `place(chapter, paragraph)`.
    public func places(ofName index: Int) -> [UInt64] {
        data.withUnsafeBytes { bytes -> [UInt64] in
            Self.range(bytes, index, ends: layout.anchorEnds, start: 0).map {
                Self.place(
                    Self.number(bytes, layout.anchors, $0 * 2),
                    Self.number(bytes, layout.anchors, $0 * 2 + 1)
                )
            }
        }
    }

    public static func place(_ chapterIdx: Int, _ paragraphIdx: Int) -> UInt64 {
        UInt64(UInt32(truncatingIfNeeded: chapterIdx)) << 32
            | UInt64(UInt32(truncatingIfNeeded: paragraphIdx))
    }

    /// The passage at a place, or nil when it was left out.
    public func passage(at place: UInt64) -> Int? {
        data.withUnsafeBytes { bytes -> Int? in
            var low = 0, high = passageCount
            while low < high {
                let middle = (low + high) / 2
                let found = Self.place(
                    Self.number(bytes, layout.chapters, middle),
                    Self.number(bytes, layout.paragraphs, middle)
                )
                if found == place { return middle }
                if found < place { low = middle + 1 } else { high = middle }
            }
            return nil
        }
    }

    // MARK: - Reading

    private static func number(_ bytes: UnsafeRawBufferPointer, _ section: Int, _ index: Int) -> Int {
        Int(UInt32(littleEndian: bytes.loadUnaligned(
            fromByteOffset: section + index * 4, as: UInt32.self
        )))
    }

    /// Items are stored end to end, with a table of where each one ends.
    private static func range(
        _ bytes: UnsafeRawBufferPointer, _ index: Int, ends: Int, start: Int
    ) -> Range<Int> {
        let from = index == 0 ? 0 : number(bytes, ends, index - 1)
        return (start + from)..<(start + max(from, number(bytes, ends, index)))
    }

    private func string(_ index: Int, ends: Int, start: Int) -> String {
        data.withUnsafeBytes {
            String(decoding: $0[Self.range($0, index, ends: ends, start: start)], as: UTF8.self)
        }
    }
}

private extension Data {
    mutating func append(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

// MARK: - Digests on disk

extension EmbeddingsSidecarStore {
    /// Digests lie next to the sidecars, so clearing the indexes clears them too.
    var digestDirectory: URL {
        baseDirectory.appendingPathComponent("Digests", isDirectory: true)
    }

    private func digestURL(forSidecar url: URL) -> URL {
        digestDirectory.appendingPathComponent(
            url.deletingPathExtension().lastPathComponent + ".digest"
        )
    }

    /// The book's digest, made from its sidecar if it is missing or older
    /// than the sidecar. Nil without a readable sidecar.
    public func digest(
        for epubURL: URL, libraryID: UUID?, makesMissing: Bool = true
    ) -> BookDigest? {
        for url in readCandidateURLs(for: epubURL, libraryID: libraryID) {
            guard Self.stamp(of: url) != nil else { continue }
            if let digest = currentDigest(ofSidecar: url) { return digest }
            break
        }
        guard makesMissing, let sidecar = read(for: epubURL, libraryID: libraryID)
        else { return nil }
        return writeDigest(of: sidecar, for: epubURL, libraryID: libraryID)
    }

    /// The digest of the sidecar at `url`, unless the sidecar has changed.
    func currentDigest(ofSidecar url: URL) -> BookDigest? {
        guard let stamp = Self.stamp(of: url),
              let data = try? Data(contentsOf: digestURL(forSidecar: url), options: .alwaysMapped),
              let digest = BookDigest(data: data),
              digest.sidecarSize == stamp.size,
              abs(digest.sidecarModified - stamp.modified) < 0.001
        else { return nil }
        return digest
    }

    @discardableResult
    func writeDigest(
        of sidecar: EmbeddingsSidecar, for epubURL: URL, libraryID: UUID?
    ) -> BookDigest? {
        for url in readCandidateURLs(for: epubURL, libraryID: libraryID) {
            guard let stamp = Self.stamp(of: url) else { continue }
            guard let data = try? BookDigest.encode(
                sidecar, size: stamp.size, modified: stamp.modified
            ) else { return nil }
            let target = digestURL(forSidecar: url)
            try? FileManager.default.createDirectory(
                at: digestDirectory, withIntermediateDirectories: true
            )
            // Map the file rather than keep what was just written in memory.
            if (try? data.write(to: target, options: .atomic)) != nil,
               let mapped = try? Data(contentsOf: target, options: .alwaysMapped) {
                return BookDigest(data: mapped)
            }
            return BookDigest(data: data)
        }
        return nil
    }

    func removeDigest(forSidecar url: URL) {
        try? FileManager.default.removeItem(at: digestURL(forSidecar: url))
    }

    /// The digests of many books, in the same order. Works on several books
    /// at once.
    public func digests(
        for books: [(epubURL: URL, libraryID: UUID?)], makesMissing: Bool = true
    ) -> [BookDigest?] {
        let results = Slots<BookDigest>(count: books.count)
        DispatchQueue.concurrentPerform(iterations: books.count) { index in
            autoreleasepool {
                results[index] = digest(
                    for: books[index].epubURL, libraryID: books[index].libraryID,
                    makesMissing: makesMissing
                )
            }
        }
        return results.values
    }

    private static func stamp(of url: URL) -> (size: Int, modified: Double)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        else { return nil }
        return (
            (attributes[.size] as? NSNumber)?.intValue ?? 0,
            (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        )
    }
}

/// Results of work done on several threads, one place for each piece.
public final class Slots<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value?]

    public init(count: Int) { storage = Array(repeating: nil, count: count) }

    public subscript(index: Int) -> Value? {
        get { lock.withLock { storage[index] } }
        set { lock.withLock { storage[index] = newValue } }
    }

    public var values: [Value?] { lock.withLock { storage } }
}
