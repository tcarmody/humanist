import AppKit
import EPUB
import os

extension Notification.Name {
    /// Something arrived from another Mac. `userInfo["keys"]` is the
    /// `Set<String>` of books, or smart collections, it belongs to.
    static let humanistReadingDataSynced = Notification.Name(
        "humanistReadingDataSynced"
    )
    /// Marks were changed on this Mac.
    static let humanistMarksChanged = Notification.Name("humanistMarksChanged")
}

/// Shares marks, reading positions, reading statuses and smart collections
/// between Macs through the shared
/// library folder, when *Share library across machines* is on.
///
/// Each Mac writes only files of its own, `<book key>.<Mac>.json`, and
/// reads everyone's, so two Macs never write the same file:
///
///     <output folder>/.humanist/Reading/Marks/
///     <output folder>/.humanist/Reading/Positions/
///     <output folder>/.humanist/Reading/Statuses/
///     <output folder>/.humanist/Reading/SmartCollections/
///     <output folder>/.humanist/Reading/Papers/
///     <output folder>/.humanist/Reading/Editions/
///     <output folder>/.humanist/Reading/PaperFeeds/
///     <output folder>/.humanist/Reading/ProjectCovers/
///
/// The reader works from this Mac's own copy, in `ReadingStore`; nothing
/// waits on the shared folder for long. A file that is missing, damaged
/// or not downloaded yet changes nothing here.
actor ReadingSync {

    static let shared = ReadingSync(
        store: .shared, mac: thisMac(), folder: sharedFolder
    )

    private let store: ReadingStore
    private let mac: String
    private let folder: @Sendable () -> URL?
    private let isDataless: @Sendable (URL) -> Bool

    /// Books changed here since they were last sent.
    private let unsent = OSAllocatedUnfairLock(initialState: Set<String>())
    /// What each shared file looked like when it was last read.
    private var seen: [URL: Stamp] = [:]
    /// The folder that `seen` is about.
    private var lastFolder: URL?
    private var sending: Task<Void, Never>?

    /// File access can block, so it gets a queue of its own.
    private let queue = DispatchSerialQueue(label: "Humanist.ReadingSync", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    init(
        store: ReadingStore, mac: String,
        folder: @escaping @Sendable () -> URL?,
        isDataless: @escaping @Sendable (URL) -> Bool = { $0.isDatalessFile }
    ) {
        self.store = store
        self.mac = mac
        self.folder = folder
        self.isDataless = isDataless
    }

    // MARK: - Where

    @Sendable
    private static func sharedFolder() -> URL? {
        guard UserDefaults.standard.bool(
            forKey: ConversionSettingsKeys.shareLibraryAcrossMachines
        ), let root = ConversionOutputResolver.currentRoot() else { return nil }
        return root
            .appendingPathComponent(".humanist", isDirectory: true)
            .appendingPathComponent("Reading", isDirectory: true)
    }

    /// A name for this Mac. It comes from the hardware, because a setting
    /// would be copied along when a new Mac is set up from an old one.
    static func thisMac() -> String {
        var id = [UInt8](repeating: 0, count: 16)
        var wait = timespec(tv_sec: 1, tv_nsec: 0)
        if gethostuuid(&id, &wait) == 0 {
            return String(ContentHash.sha256(of: Data(id)).prefix(12))
        }
        let setting = "humanist.readingSync.macID"
        if let stored = UserDefaults.standard.string(forKey: setting) { return stored }
        let new = String(ContentHash.sha256(of: Data(UUID().uuidString.utf8)).prefix(12))
        UserDefaults.standard.set(new, forKey: setting)
        return new
    }

    // MARK: - When

    /// Sync now, every minute, and when the app comes forward.
    @MainActor
    func start() {
        let center = NotificationCenter.default
        center.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { _ in Task { await self.sync() } }
        center.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { _ in self.sendBeforeQuitting() }
        Task.detached(priority: .utility) {
            while true {
                await self.sync()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// Send a book's changes shortly. Page turns come in quick
    /// succession, so wait and send them together.
    nonisolated func changed(_ key: String) {
        unsent.withLock { _ = $0.insert(key) }
        Task { await sendSoon() }
    }

    private func sendSoon() {
        guard sending == nil else { return }
        sending = Task {
            try? await Task.sleep(for: .seconds(3))
            sending = nil
            sendChanges()
        }
    }

    private func sendChanges() {
        guard folder() != nil else { return }
        sync(unsent.withLock { $0 })
    }

    /// Wait briefly for changes to be sent. Anything left is sent the
    /// next time the app opens.
    nonisolated func sendBeforeQuitting() {
        guard unsent.withLock({ !$0.isEmpty }) else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await self.sendChanges()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    /// Get the latest for books about to be opened, giving up after a
    /// moment if the folder doesn't answer. What arrives later is
    /// announced by `humanistReadingDataSynced`.
    nonisolated func syncBeforeOpening(_ keys: Set<String>) async {
        guard folder() != nil else { return }
        let once = OSAllocatedUnfairLock(initialState: false)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let finish: @Sendable () -> Void = {
                let isFirst = once.withLock { done in
                    defer { done = true }
                    return !done
                }
                if isFirst { continuation.resume() }
            }
            Task {
                await self.sync(keys)
                finish()
            }
            Task {
                try? await Task.sleep(for: .seconds(2))
                finish()
            }
        }
    }

    // MARK: - Syncing

    private enum Kind: String, CaseIterable {
        case marks = "Marks"
        case positions = "Positions"
        case statuses = "Statuses"
        case smartCollections = "SmartCollections"
        case papers = "Papers"
        case editions = "Editions"
        case paperFeeds = "PaperFeeds"
        case covers = "ProjectCovers"
    }

    private struct Stamp: Equatable {
        let modified: timespec
        let size: off_t

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            modified = info.st_mtimespec
            size = info.st_size
        }

        static func == (a: Stamp, b: Stamp) -> Bool {
            a.size == b.size && a.modified.tv_sec == b.modified.tv_sec
                && a.modified.tv_nsec == b.modified.tv_nsec
        }
    }

    /// Exchange marks and positions with the shared folder: for `keys`,
    /// or for every book that changed on either side.
    func sync(_ keys: Set<String>? = nil) {
        guard let folder = folder() else { return }
        if folder != lastFolder {
            lastFolder = folder
            seen = [:]
            // This folder may have none of our books.
            let all = store.keys()
            unsent.withLock { $0.formUnion(all) }
        }
        // Taken now, so that a change made meanwhile is sent next time.
        let toSend = unsent.withLock { unsent in
            var taken = unsent
            if let keys { taken.formIntersection(keys) }
            unsent.subtract(taken)
            return taken
        }
        var failed: Set<String> = []
        var arrived: Set<String> = []
        for kind in Kind.allCases {
            let directory = folder.appendingPathComponent(kind.rawValue, isDirectory: true)
            var shared = files(in: directory)
            if let keys { shared = shared.filter { keys.contains($0.key) } }
            for key in toSend.union(shared.keys) {
                let files = shared[key] ?? []
                guard toSend.contains(key)
                        || files.contains(where: { seen[$0] == nil || seen[$0] != Stamp($0) })
                else { continue }
                let own = directory.appendingPathComponent("\(key).\(mac).json")
                let isDone = switch kind {
                case .marks: syncMarks(key, files: files, own: own, arrived: &arrived)
                case .positions: syncPosition(key, files: files, own: own, arrived: &arrived)
                case .statuses: syncRecord(
                    ReadingStatusRecord.self, key, files: files, own: own, arrived: &arrived
                )
                case .smartCollections: syncRecord(
                    SmartCollection.self, key, files: files, own: own, arrived: &arrived
                )
                case .papers: syncRecord(
                    PaperRecord.self, key, files: files, own: own, arrived: &arrived
                )
                case .editions: syncRecord(
                    EditionPair.self, key, files: files, own: own, arrived: &arrived
                )
                case .paperFeeds: syncRecord(
                    PaperFeed.self, key, files: files, own: own, arrived: &arrived
                )
                case .covers: syncRecord(
                    ProjectCover.self, key, files: files, own: own, arrived: &arrived
                )
                }
                if !isDone { failed.insert(key) }
            }
        }
        unsent.withLock { [failed] in $0.formUnion(failed) }
        guard !arrived.isEmpty else { return }
        Task { @MainActor [arrived] in
            NotificationCenter.default.post(
                name: .humanistReadingDataSynced, object: nil,
                userInfo: ["keys": arrived]
            )
        }
    }

    /// The shared files by book. Includes the copies that cloud services
    /// make when they see a conflict, such as `<key>.<Mac> 2.json`.
    private func files(in directory: URL) -> [String: [URL]] {
        let names = (try? FileManager.default.contentsOfDirectory(
            atPath: directory.path
        )) ?? []
        var out: [String: [URL]] = [:]
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            guard let dot = name.firstIndex(of: "."),
                  name[dot...] != ".json" else { continue }
            out[String(name[..<dot]), default: []]
                .append(directory.appendingPathComponent(name))
        }
        return out
    }

    /// Returns false if our file still has to be written.
    private func syncMarks(
        _ key: String, files: [URL], own: URL, arrived: inout Set<String>
    ) -> Bool {
        var published: MarkHistory?
        let canWrite = read(files, own: own) { (history: MarkHistory, isOwn: Bool) in
            if isOwn { published = history }
            guard let changed = store.merge(history, for: key) else { return false }
            if changed { arrived.insert(key) }
            return true
        }
        guard canWrite, let history = store.history(for: key) else { return false }
        if history.isEmpty || history == published { return true }
        return write(history, to: own)
    }

    private func syncPosition(
        _ key: String, files: [URL], own: URL, arrived: inout Set<String>
    ) -> Bool {
        var published: ReadingPosition?
        let canWrite = read(files, own: own) { (position: ReadingPosition, isOwn: Bool) in
            if isOwn { published = position }
            if store.mergePosition(position, for: key) { arrived.insert(key) }
            return true
        }
        guard canWrite else { return false }
        guard let position = store.position(for: key) else { return true }
        if let published, !position.isLater(than: published) { return true }
        return write(position, to: own)
    }

    private func syncRecord<T: SharedRecord>(
        _ type: T.Type, _ key: String, files: [URL], own: URL,
        arrived: inout Set<String>
    ) -> Bool {
        var published: T?
        let canWrite = read(files, own: own) { (record: T, isOwn: Bool) in
            guard record.key == key else { return true }
            if isOwn { published = record }
            if store.merge(record) { arrived.insert(key) }
            return true
        }
        guard canWrite else { return false }
        guard let record = store.record(type, for: key) else { return true }
        if let published, !record.isLater(than: published) { return true }
        return write(record, to: own)
    }

    /// Read each file that is here and take it in. Returns whether our own
    /// may be written: it must not replace one that couldn't be read,
    /// which can hold marks this Mac has lost.
    private func read<T: Decodable>(
        _ files: [URL], own: URL, take: (T, _ isOwn: Bool) -> Bool
    ) -> Bool {
        var canWrite = true
        for file in files {
            let isOwn = file.lastPathComponent == own.lastPathComponent
            let stamp = Stamp(file)
            if !isOwn, let stamp, seen[file] == stamp { continue }
            if isDataless(file) {
                // Reading would wait for the download. Ask for it, and
                // read it in a later round.
                try? FileManager.default.startDownloadingUbiquitousItem(at: file)
                if isOwn { canWrite = false }
                continue
            }
            switch ReadingFile.read(T.self, at: file) {
            case .value(let value):
                if take(value, isOwn) { seen[file] = stamp }
            case .missing:
                continue
            case .unreadable:
                if isOwn { canWrite = false }
            case .damaged:
                if isOwn {
                    if (try? ReadingFile.setAside(file)) == nil { canWrite = false }
                } else {
                    // Perhaps half downloaded, or from a newer version of
                    // Humanist. Look again when it changes.
                    seen[file] = stamp
                }
            }
        }
        return canWrite
    }

    private func write(_ value: some Encodable, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try ReadingFile.write(value, to: url)
            seen[url] = Stamp(url)
            return true
        } catch {
            NSLog("Humanist: reading sync couldn't write: %@", error.localizedDescription)
            return false
        }
    }
}
