import Foundation

/// This Mac's marks and reading positions, one file per book:
///
/// - `Annotations/<key>.json`: the marks as a plain list, in the format
///   every version of Humanist reads.
/// - `MarkHistory/<key>.json`: the same marks with their `MarkHistory`.
/// - `ReadingPositions/<key>.json`
/// - `ReadingStatus/<book>.json`, `SmartCollections/<id>.json`,
///   `Papers/<book>.json`, `Editions/<book>_<book>.json`,
///   `PaperFeeds/<list>.json` and `ProjectCovers/<project>.json`: see `SharedRecord`.
///
/// A file that can't be read is never written over, and one that is
/// damaged is moved aside, not replaced.
final class ReadingStore: Sendable {

    static let shared = ReadingStore(directory: defaultDirectory())

    let directory: URL
    /// Held while a file is read, changed and written back.
    private let lock = NSLock()

    init(directory: URL) {
        self.directory = directory
    }

    private static func defaultDirectory() -> URL {
        let fm = FileManager.default
        // Tests must not touch the user's own marks.
        if NSClassFromString("XCTestCase") != nil {
            return fm.temporaryDirectory
                .appendingPathComponent("HumanistReading-\(UUID().uuidString)")
        }
        let support = fm.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? fm.temporaryDirectory
        return support.appendingPathComponent("Humanist", isDirectory: true)
    }

    // MARK: - Files

    enum Folder: String, CaseIterable {
        case marks = "Annotations"
        case history = "MarkHistory"
        case positions = "ReadingPositions"
        case statuses = "ReadingStatus"
        case smartCollections = "SmartCollections"
        case papers = "Papers"
        case editions = "Editions"
        case paperFeeds = "PaperFeeds"
        case covers = "ProjectCovers"
    }

    func fileURL(_ folder: Folder, _ key: String) -> URL {
        let url = directory.appendingPathComponent(folder.rawValue, isDirectory: true)
        try? FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true
        )
        return url.appendingPathComponent(key).appendingPathExtension("json")
    }

    /// Everything that has a file: books with a mark or a position, books
    /// with a status, smart collections, papers and editions.
    func keys() -> Set<String> { keys(in: Folder.allCases) }

    /// Every book that has, or had, a mark.
    func keysWithMarks() -> Set<String> { keys(in: [.marks, .history]) }

    func keysWithPositions() -> Set<String> { keys(in: [.positions]) }

    private func keys(in folders: [Folder]) -> Set<String> {
        Set(folders.flatMap { folder in
            let names = try? FileManager.default.contentsOfDirectory(
                atPath: directory.appendingPathComponent(folder.rawValue).path
            )
            return (names ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }
                .map { String($0.dropLast(5)) }
        })
    }

    // MARK: - Marks

    func marks(for key: String) -> [Annotation] {
        lock.withLock { (try? history(at: key).marks) ?? [] }
    }

    /// nil when this Mac's file can't be read at the moment.
    func history(for key: String) -> MarkHistory? {
        lock.withLock { try? history(at: key) }
    }

    /// Change a book's marks. Returns the marks afterwards, or nil if
    /// they couldn't be saved.
    @discardableResult
    func changeMarks(
        for key: String, _ change: (inout MarkHistory) -> Void
    ) -> [Annotation]? {
        lock.withLock {
            do {
                var history = try history(at: key)
                change(&history)
                try write(history, for: key)
                return history.marks
            } catch {
                NSLog(
                    "Humanist: marks not saved for %@: %@",
                    key, error.localizedDescription
                )
                return nil
            }
        }
    }

    /// Take in another copy of a book's marks. Returns whether the marks
    /// to show changed, or nil if the result couldn't be saved.
    func merge(_ other: MarkHistory, for key: String) -> Bool? {
        lock.withLock {
            do {
                let before = try history(at: key)
                var merged = before
                merged.merge(other)
                guard merged != before else { return false }
                try write(merged, for: key)
                return merged.marks != before.marks
            } catch {
                NSLog(
                    "Humanist: synced marks not saved for %@: %@",
                    key, error.localizedDescription
                )
                return nil
            }
        }
    }

    /// Both files as one history. Call with the lock held.
    private func history(at key: String) throws -> MarkHistory {
        var history: MarkHistory = try read(.history, key) ?? MarkHistory()
        if let list: AnnotationsBundle = try read(.marks, key) {
            history.adopt(list.annotations)
        }
        return history
    }

    private func write(_ history: MarkHistory, for key: String) throws {
        guard !history.isEmpty else { return }
        // History first. If the app stops before the list is written, the
        // next read still has everything.
        try ReadingFile.write(history, to: fileURL(.history, key))
        try ReadingFile.write(
            AnnotationsBundle(contentHash: key, annotations: history.marks),
            to: fileURL(.marks, key)
        )
    }

    private func read<T: Decodable>(_ folder: Folder, _ key: String) throws -> T? {
        let url = fileURL(folder, key)
        switch ReadingFile.read(T.self, at: url) {
        case .value(let value): return value
        case .missing: return nil
        case .unreadable(let error): throw error
        case .damaged:
            try ReadingFile.setAside(url)
            return nil
        }
    }

    // MARK: - Positions

    func position(for key: String) -> ReadingPosition? {
        lock.withLock { storedPosition(key) }
    }

    /// Record where the user is now.
    func savePosition(_ position: ReadingPosition) {
        lock.withLock {
            var position = position
            // Later than any place seen before, even one from a Mac whose
            // clock is ahead.
            if let stored = storedPosition(position.contentHash) {
                position.updatedAt = max(
                    position.updatedAt, stored.updatedAt.addingTimeInterval(1)
                )
            }
            writePosition(position)
        }
    }

    /// Take in another copy of a position. The latest one wins. Returns
    /// whether it was the other one.
    @discardableResult
    func mergePosition(_ other: ReadingPosition, for key: String) -> Bool {
        lock.withLock {
            if let stored = storedPosition(key), !other.isLater(than: stored) {
                return false
            }
            return writePosition(ReadingPosition(
                contentHash: key, spineIndex: other.spineIndex,
                scrollFraction: other.scrollFraction, updatedAt: other.updatedAt
            ))
        }
    }

    private func storedPosition(_ key: String) -> ReadingPosition? {
        guard case .value(let position) = ReadingFile.read(
            ReadingPosition.self, at: fileURL(.positions, key)
        ) else { return nil }
        return position
    }

    @discardableResult
    private func writePosition(_ position: ReadingPosition) -> Bool {
        do {
            try ReadingFile.write(
                position, to: fileURL(.positions, position.contentHash)
            )
            return true
        } catch {
            NSLog(
                "Humanist: reading position not saved for %@: %@",
                position.contentHash, error.localizedDescription
            )
            return false
        }
    }

    // MARK: - Statuses, smart collections, papers and editions

    func records<T: SharedRecord>(_ type: T.Type) -> [T] {
        keys(in: [T.folder]).compactMap { record(type, for: $0) }
    }

    func record<T: SharedRecord>(_ type: T.Type, for key: String) -> T? {
        lock.withLock { stored(type, key) }
    }

    /// Record the user's choice. Returns false if it couldn't be saved.
    @discardableResult
    func save<T: SharedRecord>(_ record: T) -> Bool {
        lock.withLock {
            var record = record
            if let stored = stored(T.self, record.key) {
                record.updatedAt = max(
                    record.updatedAt, stored.updatedAt.addingTimeInterval(1)
                )
            }
            return write(record)
        }
    }

    /// Take in another copy. The latest one wins. Returns whether it was
    /// the other one.
    @discardableResult
    func merge<T: SharedRecord>(_ other: T) -> Bool {
        lock.withLock {
            if let stored = stored(T.self, other.key), !other.isLater(than: stored) {
                return false
            }
            return write(other)
        }
    }

    private func stored<T: SharedRecord>(_ type: T.Type, _ key: String) -> T? {
        guard case .value(let record) = ReadingFile.read(
            type, at: fileURL(T.folder, key)
        ) else { return nil }
        return record
    }

    private func write<T: SharedRecord>(_ record: T) -> Bool {
        do {
            try ReadingFile.write(record, to: fileURL(T.folder, record.key))
            return true
        } catch {
            NSLog(
                "Humanist: %@ not saved for %@: %@", T.folder.rawValue,
                record.key, error.localizedDescription
            )
            return false
        }
    }

    // MARK: - Books that changed key

    /// Take in what was stored under a book's earlier key. The earlier
    /// files stay where they are.
    func adopt(from oldKey: String, into key: String) {
        guard oldKey != key else { return }
        if let old = history(for: oldKey), !old.isEmpty {
            _ = merge(old, for: key)
        }
        if let old = position(for: oldKey) {
            mergePosition(old, for: key)
        }
    }
}

/// Something the user chose that is the same on all their Macs. The latest
/// choice wins as a whole.
protocol SharedRecord: Codable, Equatable, Sendable {
    static var folder: ReadingStore.Folder { get }
    var key: String { get }
    var updatedAt: Date { get set }
}

extension SharedRecord {
    /// Two Macs always agree on which of two records is later.
    func isLater(than other: Self) -> Bool {
        let a = updatedAt.wholeSeconds, b = other.updatedAt.wholeSeconds
        return a == b ? contents.lexicographicallyPrecedes(other.contents) : a > b
    }

    private var contents: Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)) ?? Data()
    }
}

extension ReadingPosition {
    /// Two Macs always agree on which of two positions is later.
    func isLater(than other: ReadingPosition) -> Bool {
        let a = updatedAt.wholeSeconds, b = other.updatedAt.wholeSeconds
        return (a, spineIndex, scrollFraction) > (b, other.spineIndex, other.scrollFraction)
    }
}

/// Reading and writing one JSON file, telling apart the ways it can fail.
enum ReadingFile {
    enum Contents<T> {
        case value(T)
        case missing
        /// The file is there but its bytes can't be read now.
        case unreadable(any Error)
        /// The bytes were read but make no sense.
        case damaged
    }

    static func read<T: Decodable>(_ type: T.Type, at url: URL) -> Contents<T> {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            return .unreadable(error)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let value = try? decoder.decode(type, from: data) else { return .damaged }
        return .value(value)
    }

    static func write(_ value: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    /// Rename a damaged file so that a new one can take its place.
    static func setAside(_ url: URL) throws {
        let name = "\(url.lastPathComponent).damaged-\(UUID().uuidString.prefix(8))"
        NSLog("Humanist: keeping damaged file as %@", name)
        try FileManager.default.moveItem(
            at: url, to: url.deletingLastPathComponent().appendingPathComponent(name)
        )
    }
}
