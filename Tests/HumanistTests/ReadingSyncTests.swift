import os
import XCTest
@testable import Humanist

/// Two Macs sharing marks and reading positions through one folder.
final class ReadingSyncTests: XCTestCase {

    private struct Mac {
        let name: String
        let store: ReadingStore
        let sync: ReadingSync
    }

    private var tempDir: URL!
    private var folder: URL { tempDir.appendingPathComponent("Shared") }
    private var marksFolder: URL { folder.appendingPathComponent("Marks") }
    private let book = "id-abc"
    /// Names of files that are in iCloud but not downloaded.
    private let inCloud = OSAllocatedUnfairLock(initialState: Set<String>())

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReadingSyncTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tempDir, withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: tempDir)
    }

    private func makeMac(_ name: String, sharing: Bool = true) -> Mac {
        let store = ReadingStore(directory: tempDir.appendingPathComponent(name))
        let folder = folder, inCloud = inCloud
        return Mac(name: name, store: store, sync: ReadingSync(
            store: store, mac: name, folder: { sharing ? folder : nil },
            isDataless: { url in inCloud.withLock { $0.contains(url.lastPathComponent) } }
        ))
    }

    private func highlight(_ text: String, note: String? = nil) -> Annotation {
        Annotation(
            chapterIdx: 1, selectedText: text, note: note,
            kind: note == nil ? .highlight : .passage,
            createdAt: Date(timeIntervalSince1970: 1000),
            updatedAt: Date(timeIntervalSince1970: 1000)
        )
    }

    private func add(_ mark: Annotation, on mac: Mac) {
        mac.store.changeMarks(for: book) { $0.add(mark) }
        mac.sync.changed(book)
    }

    private func setNote(_ note: String, on mark: Annotation, _ mac: Mac) {
        var changed = mark
        changed.note = note
        changed.kind = .passage
        changed.updatedAt = Date()
        mac.store.changeMarks(for: book) { $0.update(changed, shown: mark) }
        mac.sync.changed(book)
    }

    private func setColor(_ color: HighlightColor, on mark: Annotation, _ mac: Mac) {
        var changed = mark
        changed.color = color
        changed.updatedAt = Date()
        mac.store.changeMarks(for: book) { $0.update(changed, shown: mark) }
        mac.sync.changed(book)
    }

    private func colors(_ mac: Mac) -> [HighlightColor?] {
        mac.store.marks(for: book).map(\.color)
    }

    private func remove(_ mark: Annotation, on mac: Mac) {
        mac.store.changeMarks(for: book) { $0.remove(id: mark.id, shown: mark) }
        mac.sync.changed(book)
    }

    private func notes(_ mac: Mac) -> [String?] {
        mac.store.marks(for: book).map(\.note)
    }

    /// Enough rounds for every Mac to see what the others have.
    private func syncAll(_ macs: Mac...) async {
        for _ in 0..<2 { for mac in macs { await mac.sync.sync() } }
    }

    private func sharedFile(_ mac: Mac) -> URL {
        marksFolder.appendingPathComponent("\(book).\(mac.name).json")
    }

    // MARK: - Marks

    func test_marksMadeOnBothMacsReachBoth() async {
        let a = makeMac("a"), b = makeMac("b")
        add(highlight("one"), on: a)
        add(highlight("two"), on: b)
        await syncAll(a, b)
        for mac in [a, b] {
            XCTAssertEqual(
                Set(mac.store.marks(for: book).compactMap(\.selectedText)), ["one", "two"]
            )
        }
    }

    func test_marksFromBeforeSyncAreSent() async throws {
        let a = makeMac("a"), b = makeMac("b")
        // Only the plain list, as older versions wrote it.
        try ReadingFile.write(
            AnnotationsBundle(contentHash: book, annotations: [highlight("old", note: "n")]),
            to: a.store.fileURL(.marks, book)
        )
        await syncAll(a, b)
        XCTAssertEqual(notes(b), ["n"])
    }

    func test_editsAndDeletionsReachTheOtherMac() async {
        let a = makeMac("a"), b = makeMac("b")
        let edited = highlight("one"), deleted = highlight("two")
        add(edited, on: a)
        add(deleted, on: a)
        await syncAll(a, b)
        setNote("from b", on: edited, b)
        remove(deleted, on: b)
        await syncAll(b, a)
        XCTAssertEqual(notes(a), ["from b"])
        // It doesn't come back from a's older copy.
        await syncAll(a, b)
        XCTAssertEqual(notes(b), ["from b"])
    }

    func test_notesWrittenOnBothMacsAreBothKept() async {
        let a = makeMac("a"), b = makeMac("b"), c = makeMac("c")
        let mark = highlight("one")
        add(mark, on: a)
        await syncAll(a, b, c)
        setNote("from a", on: mark, a)
        setNote("from b", on: mark, b)
        setNote("from c", on: mark, c)
        await syncAll(a, b, c)
        let note = notes(a).first??.components(separatedBy: "\n\n")
        XCTAssertEqual(note?.sorted(), ["from a", "from b", "from c"])
        XCTAssertEqual(notes(b), notes(a))
        XCTAssertEqual(notes(c), notes(a))

        // Tidying up the combined note settles it everywhere.
        setNote("tidy", on: b.store.marks(for: book)[0], b)
        await syncAll(b, a, c)
        for mac in [a, b, c] { XCTAssertEqual(notes(mac), ["tidy"]) }
    }

    func test_editWinsOverDeletionMadeWithoutSeeingIt() async {
        let a = makeMac("a"), b = makeMac("b")
        let mark = highlight("one")
        add(mark, on: a)
        await syncAll(a, b)
        setNote("keep me", on: mark, a)
        remove(mark, on: b)
        await syncAll(a, b)
        XCTAssertEqual(notes(a), ["keep me"])
        XCTAssertEqual(notes(b), ["keep me"])
    }

    func test_noteBegunBeforeAnotherMacsNoteArrivedKeepsBoth() async {
        let a = makeMac("a"), b = makeMac("b")
        let mark = highlight("one")
        add(mark, on: a)
        await syncAll(a, b)
        setNote("from b", on: mark, b)
        await syncAll(b, a)
        // The note editor on a was opened before the sync.
        setNote("from a", on: mark, a)
        let note = notes(a).first??.components(separatedBy: "\n\n")
        XCTAssertEqual(note?.sorted(), ["from a", "from b"])
    }

    func test_wrongClockDoesNotHideALaterEdit() async {
        let a = makeMac("a"), b = makeMac("b")
        var mark = highlight("one", note: "from the future")
        mark.updatedAt = Date(timeIntervalSinceNow: 86_400)
        add(mark, on: a)
        await syncAll(a, b)
        setNote("later", on: b.store.marks(for: book)[0], b)
        await syncAll(b, a)
        XCTAssertEqual(notes(a), ["later"])
    }

    // MARK: - Colors

    func test_colorReachesTheOtherMac() async {
        let a = makeMac("a"), b = makeMac("b")
        let mark = highlight("one")
        add(mark, on: a)
        await syncAll(a, b)
        setColor(.green, on: mark, a)
        await syncAll(a, b)
        XCTAssertEqual(colors(b), [.green])
        // And back to yellow.
        setColor(.yellow, on: b.store.marks(for: book)[0], b)
        await syncAll(b, a)
        XCTAssertEqual(colors(a), [.yellow])
    }

    func test_newColorAndNewNoteFromTwoMacsAreBothKept() async {
        for colorFirst in [true, false] {
            let id = colorFirst ? "1" : "2"
            let a = makeMac("a\(id)"), b = makeMac("b\(id)")
            var mark = highlight("one")
            mark.color = .pink
            add(mark, on: a)
            await syncAll(a, b)
            // The color changed before or after the note was written.
            var recolored = mark, noted = mark
            recolored.color = .blue
            recolored.updatedAt = Date(timeIntervalSince1970: colorFirst ? 2000 : 3000)
            noted.note = "from b"
            noted.kind = .passage
            noted.updatedAt = Date(timeIntervalSince1970: colorFirst ? 3000 : 2000)
            a.store.changeMarks(for: book) { $0.update(recolored, shown: mark) }
            b.store.changeMarks(for: book) { $0.update(noted, shown: mark) }
            a.sync.changed(book)
            b.sync.changed(book)
            await syncAll(a, b)
            for mac in [a, b] {
                XCTAssertEqual(colors(mac), [.blue])
                XCTAssertEqual(notes(mac), ["from b"])
            }
            XCTAssertEqual(a.store.marks(for: book), b.store.marks(for: book))
            try? FileManager.default.removeItem(at: folder)
        }
    }

    func test_colorFromALaterVersionIsKept() async {
        let a = makeMac("a"), b = makeMac("b")
        var mark = highlight("one")
        mark.color = HighlightColor(rawValue: "teal")
        add(mark, on: a)
        await syncAll(a, b)
        XCTAssertEqual(colors(b), [HighlightColor(rawValue: "teal")])
        XCTAssertEqual(b.store.marks(for: book)[0].shownColor, .yellow)
    }

    // MARK: - Files that are missing, damaged or not downloaded

    func test_missingFilesDeleteNothing() async throws {
        let a = makeMac("a"), b = makeMac("b")
        add(highlight("one"), on: a)
        await syncAll(a, b)
        try FileManager.default.removeItem(at: folder)
        await syncAll(a, b)
        XCTAssertEqual(a.store.marks(for: book).count, 1)
        XCTAssertEqual(b.store.marks(for: book).count, 1)
    }

    func test_macThatLostItsOwnCopyGetsItBack() async throws {
        let a = makeMac("a")
        add(highlight("one"), on: a)
        await syncAll(a)
        try FileManager.default.removeItem(at: tempDir.appendingPathComponent("a"))

        let again = makeMac("a")
        let shared = sharedFile(a).lastPathComponent
        inCloud.withLock { _ = $0.insert(shared) }
        add(highlight("two"), on: again)
        let before = try Data(contentsOf: sharedFile(a))
        await syncAll(again)
        // Not written over while it can't be read.
        XCTAssertEqual(try Data(contentsOf: sharedFile(a)), before)

        inCloud.withLock { $0 = [] }
        await syncAll(again)
        XCTAssertEqual(again.store.marks(for: book).count, 2)
    }

    func test_marksArriveOnceDownloaded() async {
        let a = makeMac("a"), b = makeMac("b")
        add(highlight("one"), on: a)
        await syncAll(a)
        let shared = sharedFile(a).lastPathComponent
        inCloud.withLock { _ = $0.insert(shared) }
        await syncAll(b)
        XCTAssertTrue(b.store.marks(for: book).isEmpty)
        inCloud.withLock { $0 = [] }
        await syncAll(b)
        XCTAssertEqual(b.store.marks(for: book).count, 1)
    }

    func test_damagedSharedFilesAreKeptAndChangeNothing() async throws {
        let a = makeMac("a"), b = makeMac("b")
        add(highlight("one"), on: a)
        await syncAll(a, b)
        try Data("{ half".utf8).write(to: sharedFile(a))
        await syncAll(b, a)
        XCTAssertEqual(b.store.marks(for: book).count, 1)
        XCTAssertEqual(a.store.marks(for: book).count, 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: marksFolder.path)
        XCTAssertTrue(names.contains { $0.contains("damaged") })
        XCTAssertTrue(names.contains(sharedFile(a).lastPathComponent))
    }

    func test_damagedLocalFileIsRebuiltAndKept() throws {
        let a = makeMac("a")
        add(highlight("one"), on: a)
        let list = a.store.fileURL(.marks, book)
        try Data("{ half".utf8).write(to: list)
        add(highlight("two"), on: a)
        XCTAssertEqual(a.store.marks(for: book).count, 2)
        let names = try FileManager.default.contentsOfDirectory(
            atPath: list.deletingLastPathComponent().path
        )
        XCTAssertTrue(names.contains { $0.contains("damaged") })
    }

    func test_conflictCopiesAreRead() async throws {
        let a = makeMac("a"), b = makeMac("b")
        add(highlight("one"), on: a)
        await syncAll(a)
        try FileManager.default.moveItem(
            at: sharedFile(a), to: marksFolder.appendingPathComponent("\(book).a 2.json")
        )
        await syncAll(b)
        XCTAssertEqual(b.store.marks(for: book).count, 1)
    }

    func test_nothingIsWrittenWhenNotSharing() async {
        let a = makeMac("a", sharing: false)
        add(highlight("one"), on: a)
        await syncAll(a)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: - Alongside older versions of the app

    func test_changesByAnOlderVersionAreTakenIn() throws {
        let a = makeMac("a")
        let edited = highlight("one", note: "first"), dropped = highlight("two")
        add(edited, on: a)
        add(dropped, on: a)
        var changed = edited
        changed.note = "second"
        changed.updatedAt = Date()
        try ReadingFile.write(
            AnnotationsBundle(contentHash: book, annotations: [changed, highlight("three")]),
            to: a.store.fileURL(.marks, book)
        )
        let marks = a.store.marks(for: book)
        XCTAssertEqual(marks.first { $0.id == edited.id }?.note, "second")
        // Missing from the list isn't proof that the user deleted it.
        XCTAssertEqual(Set(marks.compactMap(\.selectedText)), ["one", "two", "three"])
    }

    /// The plain list as a version without colors writes it.
    private func writeWithoutColors(_ marks: [Annotation], on mac: Mac) throws {
        try ReadingFile.write(
            AnnotationsBundle(contentHash: book, annotations: marks.map {
                var mark = $0
                mark.color = nil
                mark.colorChangedAt = nil
                return mark
            }),
            to: mac.store.fileURL(.marks, book)
        )
    }

    func test_olderVersionDoesNotRemoveColors() throws {
        let a = makeMac("a")
        let mark = highlight("one", note: "first")
        add(mark, on: a)
        setColor(.green, on: mark, a)
        let green = a.store.marks(for: book)[0]

        // It saves the list, having changed nothing in this mark.
        try writeWithoutColors([green], on: a)
        XCTAssertEqual(a.store.marks(for: book), [green])

        // It changes the note.
        var changed = green
        changed.note = "second"
        changed.updatedAt = green.updatedAt.addingTimeInterval(60)
        try writeWithoutColors([changed], on: a)
        XCTAssertEqual(colors(a), [.green])
        XCTAssertEqual(notes(a), ["second"])

        // A list from before the last changes brings nothing back.
        setNote("third", on: a.store.marks(for: book)[0], a)
        for old in [mark, green, changed] {
            try writeWithoutColors([old], on: a)
            XCTAssertEqual(notes(a), ["third"])
            XCTAssertEqual(colors(a), [.green])
        }
    }

    func test_deletedMarkStaysDeletedWhenAnOldListReturns() throws {
        let a = makeMac("a")
        let mark = highlight("one")
        add(mark, on: a)
        remove(mark, on: a)
        try ReadingFile.write(
            AnnotationsBundle(contentHash: book, annotations: [mark]),
            to: a.store.fileURL(.marks, book)
        )
        XCTAssertTrue(a.store.marks(for: book).isEmpty)
    }

    func test_marksUnderAnEarlierKeyJoinThoseUnderTheNewOne() {
        let store = makeMac("a").store
        store.changeMarks(for: "hash") { $0.add(highlight("old")) }
        store.changeMarks(for: book) { $0.add(highlight("new")) }
        store.adopt(from: "hash", into: book)
        store.adopt(from: "hash", into: book)
        XCTAssertEqual(store.marks(for: book).count, 2)
    }

    // MARK: - Positions

    private func save(_ page: Int, at time: TimeInterval, on mac: Mac) {
        mac.store.savePosition(ReadingPosition(
            contentHash: book, spineIndex: page,
            updatedAt: Date(timeIntervalSince1970: time)
        ))
        mac.sync.changed(book)
    }

    func test_latestPositionWins() async {
        let a = makeMac("a"), b = makeMac("b")
        save(10, at: 2000, on: a)
        save(3, at: 1000, on: b)
        await syncAll(b, a)
        XCTAssertEqual(a.store.position(for: book)?.spineIndex, 10)
        XCTAssertEqual(b.store.position(for: book)?.spineIndex, 10)
        // Going back to an earlier page counts too, even if b's clock is
        // behind.
        save(4, at: 1500, on: b)
        await syncAll(b, a)
        XCTAssertEqual(a.store.position(for: book)?.spineIndex, 4)
    }

    func test_syncSettles() async throws {
        let a = makeMac("a"), b = makeMac("b")
        add(highlight("one"), on: a)
        save(10, at: 2000, on: a)
        await syncAll(a, b)
        func contents() throws -> [String: Date?] {
            var out: [String: Date?] = [:]
            for name in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
                let url = folder.appendingPathComponent(name)
                out[name] = try url.resourceValues(
                    forKeys: [.contentModificationDateKey]
                ).contentModificationDate
            }
            return out
        }
        let before = try contents()
        await syncAll(a, b)
        XCTAssertEqual(try contents(), before)
    }
}
