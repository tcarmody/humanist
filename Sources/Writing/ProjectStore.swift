import Foundation

/// The writing projects on this Mac, in a folder for each:
///
///     <project>/Outline.json
///     <project>/Text/<section>.xhtml
///     <project>/Text/<section>.<Mac>.other.xhtml
///
/// The last kind is a text from another Mac that was written without
/// knowing of this one. Both are kept until the user decides.
///
/// Projects are shared between Macs through a folder in which each Mac
/// writes only files of its own, `Outline.<Mac>.json` and
/// `Text/<section>.<Mac>.xhtml`, and reads everyone's.
///
/// Earlier texts of a section are in `Versions/<section>/`, and a copy of
/// the whole project for each of the last days in a folder beside this one.
///
/// A file that can't be read is never written over.
public final class ProjectStore: Sendable {

    public enum Failure: Error, LocalizedError {
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let name):
                "\(name) can't be read, so nothing was changed. The file is still there."
            }
        }
    }

    public let directory: URL
    /// This Mac's name in stamps and shared files.
    public let mac: String
    /// Held while a file is read, changed and written back.
    let lock = NSRecursiveLock()
    /// The day each project was last copied, so that files aren't looked at
    /// with every save. Used only while `lock` is held.
    nonisolated(unsafe) var backedUp: [UUID: String] = [:]

    public init(directory: URL, mac: String) {
        self.directory = directory
        self.mac = mac
    }

    // MARK: - Projects

    func folder(_ project: UUID) -> URL {
        directory.appendingPathComponent(project.uuidString, isDirectory: true)
    }

    func outlineFile(_ project: UUID) -> URL {
        folder(project).appendingPathComponent("Outline.json")
    }

    /// Every project's id, also those deleted.
    private func ids() -> [UUID] { Self.names(in: directory).compactMap(UUID.init) }

    /// By name, without those deleted.
    public func projects() -> [WritingProject] {
        lock.withLock {
            ids().compactMap { try? stored($0) }
                .filter { !$0.isDeleted.value }
                .sorted { $0.title.value.localizedStandardCompare($1.title.value) == .orderedAscending }
        }
    }

    public func project(_ id: UUID) -> WritingProject? {
        lock.withLock { try? stored(id) }
    }

    /// Nil when there is none. Throws when there is one that can't be read.
    private func stored(_ id: UUID) throws -> WritingProject? {
        let file = outlineFile(id)
        guard let data = try Self.data(at: file) else { return nil }
        guard let project = try? JSONDecoder().decode(WritingProject.self, from: data) else {
            throw Failure.unreadable(file.lastPathComponent)
        }
        return project
    }

    /// Save a new project, with the texts of its sections.
    public func add(_ project: WritingProject, texts: [UUID: [DraftBlock]] = [:]) throws {
        try lock.withLock {
            // The texts first, so that no outline is without its text.
            for (item, blocks) in texts where !blocks.isEmpty {
                try save(blocks, for: item, in: project.id, title: project.items[item]?.title.value ?? "")
            }
            try write(project)
        }
    }

    /// Change a project as it is now, with what came from other Macs since
    /// it was read. Returns it afterwards.
    @discardableResult
    public func change(
        _ id: UUID, _ change: (inout WritingProject) -> Void
    ) throws -> WritingProject? {
        try lock.withLock {
            guard var project = try stored(id) else { return nil }
            let before = project
            change(&project)
            if project != before {
                try? backUp(id)
                try write(project)
            }
            return project
        }
    }

    private func write(_ project: WritingProject) throws {
        try Self.write(Self.encoded(project), to: outlineFile(project.id))
    }

    private static func encoded(_ project: WritingProject) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(project)
    }

    // MARK: - Text

    func textFolder(_ project: UUID) -> URL {
        folder(project).appendingPathComponent("Text", isDirectory: true)
    }

    private func textFile(_ item: UUID, in project: UUID) -> URL {
        textFolder(project).appendingPathComponent("\(item.uuidString).xhtml")
    }

    /// Nil when the section has no text yet.
    public func text(of item: UUID, in project: UUID) throws -> SectionText? {
        try lock.withLock { try Self.text(at: textFile(item, in: project)) }
    }

    /// Returns the text as it is stored now. `known` are the saves the writer
    /// had seen. If a text that came from another Mac since then isn't among
    /// them, it is put beside this one, as when two Macs wrote at once.
    @discardableResult
    public func save(
        _ blocks: [DraftBlock], for item: UUID, in project: UUID, title: String,
        knowing known: [String: Int]? = nil
    ) throws -> SectionText {
        try lock.withLock {
            let stored = try text(of: item, in: project)
            var text = stored ?? SectionText()
            guard text.blocks != blocks else { return text }
            if let stored {
                try? backUp(project)
                if let known, let writer = stored.unknownWriter(knowing: known, besides: mac) {
                    try Self.write(stored.page(title: title), to: otherFile(item, writer, in: project))
                    text.saves = known
                    text.saves[mac] = max(known[mac] ?? 0, stored.saves[mac] ?? 0)
                } else {
                    try keepBefore(blocks, old: stored, of: item, in: project)
                }
            }
            text.blocks = blocks
            text.saves[mac, default: 0] += 1
            try Self.write(text.page(title: title), to: textFile(item, in: project))
            return text
        }
    }

    /// The texts of all sections that have one, in no order. A text that
    /// can't be read is reported, not skipped.
    public func texts(in project: UUID) throws -> [UUID: SectionText] {
        try lock.withLock {
            var out: [UUID: SectionText] = [:]
            for name in Self.names(in: textFolder(project)) where name.hasSuffix(".xhtml") {
                guard let item = UUID(uuidString: String(name.dropLast(6))) else { continue }
                out[item] = try text(of: item, in: project)
            }
            return out
        }
    }

    // MARK: - Two versions of a section

    /// Texts that another Mac wrote for a section without knowing of ours,
    /// by the Mac's name.
    public func otherTexts(of item: UUID, in project: UUID) -> [String: SectionText] {
        lock.withLock {
            var out: [String: SectionText] = [:]
            for (mac, file) in otherFiles(of: item, in: project) {
                out[mac] = try? Self.text(at: file)
            }
            return out
        }
    }

    /// The sections with more than one text.
    public func itemsWithOtherTexts(in project: UUID) -> Set<UUID> {
        lock.withLock {
            Set(Self.names(in: textFolder(project)).compactMap { name in
                name.hasSuffix(".other.xhtml")
                    ? UUID(uuidString: String(name.prefix(36))) : nil
            })
        }
    }

    private func otherFile(_ item: UUID, _ mac: String, in project: UUID) -> URL {
        textFolder(project).appendingPathComponent("\(item.uuidString).\(mac).other.xhtml")
    }

    private func otherFiles(of item: UUID, in project: UUID) -> [(mac: String, file: URL)] {
        let start = item.uuidString + ".", end = ".other.xhtml"
        return Self.names(in: textFolder(project)).compactMap { name in
            guard name.hasPrefix(start), name.hasSuffix(end) else { return nil }
            let mac = String(name.dropFirst(start.count).dropLast(end.count))
            return (mac, textFolder(project).appendingPathComponent(name))
        }
    }

    /// Settle on one text. It counts as newer than all there were, here and
    /// on the other Macs.
    public func settle(
        on blocks: [DraftBlock], for item: UUID, in project: UUID, title: String
    ) throws {
        try lock.withLock {
            var saves = try text(of: item, in: project)?.saves ?? [:]
            let others = otherFiles(of: item, in: project)
            for other in others {
                if let text = try Self.text(at: other.file) {
                    saves = SectionText.union(saves, text.saves)
                }
            }
            saves[mac, default: 0] += 1
            try Self.write(
                SectionText(blocks, saves: saves).page(title: title),
                to: textFile(item, in: project)
            )
            for other in others { try FileManager.default.removeItem(at: other.file) }
        }
    }

    // MARK: - Sharing

    /// Exchange everything with the shared folder. Returns the projects that
    /// changed here. `isWaiting` says that a file is still in iCloud; asking
    /// for it is up to the caller.
    public func exchange(with shared: URL, isWaiting: (URL) -> Bool = { _ in false }) -> Set<UUID> {
        let all = Set(ids()).union(Self.names(in: shared).compactMap(UUID.init))
        var changed: Set<UUID> = []
        for id in all {
            let folder = shared.appendingPathComponent(id.uuidString, isDirectory: true)
            lock.withLock {
                do {
                    // Texts first, on the way in and out: an outline should
                    // never name a section whose text is missing.
                    if try exchangeTexts(of: id, with: folder, isWaiting: isWaiting) {
                        changed.insert(id)
                    }
                    if try exchangeOutline(of: id, with: folder, isWaiting: isWaiting) {
                        changed.insert(id)
                    }
                    try exchangeVersions(of: id, with: folder, isWaiting: isWaiting)
                } catch {
                    // Tried again next time.
                    NSLog("Humanist: project not shared: %@", error.localizedDescription)
                }
            }
        }
        return changed
    }

    private func exchangeOutline(
        of id: UUID, with folder: URL, isWaiting: (URL) -> Bool
    ) throws -> Bool {
        let own = "Outline.\(mac).json"
        let before = try stored(id)
        var merged = before
        var isOwnReadable = true
        for name in Self.names(in: folder)
        where name.hasPrefix("Outline.") && name.hasSuffix(".json") {
            let file = folder.appendingPathComponent(name)
            guard !isWaiting(file), let data = try? Self.data(at: file),
                  let project = try? JSONDecoder().decode(WritingProject.self, from: data),
                  project.id == id
            else {
                if name == own { isOwnReadable = false }
                continue
            }
            if merged == nil { merged = project } else { merged?.merge(project) }
        }
        guard let merged else { return false }
        if merged != before { try write(merged) }
        // Ours may hold something this Mac has lost, so it is replaced only
        // when it could be read.
        let file = folder.appendingPathComponent(own)
        let data = try Self.encoded(merged)
        if isOwnReadable, (try? Self.data(at: file)) != data { try Self.write(data, to: file) }
        return merged != before
    }

    private func exchangeTexts(
        of id: UUID, with folder: URL, isWaiting: (URL) -> Bool
    ) throws -> Bool {
        let folder = folder.appendingPathComponent("Text", isDirectory: true)
        var hasChanged = false
        var unreadable: Set<UUID> = []
        for name in Self.names(in: folder) where name.hasSuffix(".xhtml") {
            guard let item = UUID(uuidString: String(name.prefix(36))),
                  name.dropFirst(36).first == "." else { continue }
            // Cloud services add " 2" to a copy they make.
            let writer = String(name.dropFirst(37).dropLast(6))
            let file = folder.appendingPathComponent(name)
            guard !isWaiting(file), let data = try? Self.data(at: file),
                  let text = try? SectionText(page: data) else {
                if writer == mac { unreadable.insert(item) }
                continue
            }
            if try take(text, data, from: writer, for: item, in: id) { hasChanged = true }
        }
        for name in Self.names(in: textFolder(id)) where name.hasSuffix(".xhtml") {
            guard let item = UUID(uuidString: String(name.dropLast(6))),
                  !unreadable.contains(item),
                  let data = try Self.data(at: textFolder(id).appendingPathComponent(name))
            else { continue }
            let file = folder.appendingPathComponent("\(item.uuidString).\(mac).xhtml")
            if (try? Self.data(at: file)) != data { try Self.write(data, to: file) }
        }
        return hasChanged
    }

    /// Take in another Mac's text: in place of ours if it is newer, beside it
    /// if neither knew of the other.
    private func take(
        _ text: SectionText, _ page: Data, from writer: String, for item: UUID, in project: UUID
    ) throws -> Bool {
        let own = try self.text(of: item, in: project)
        let other = otherFile(item, writer, in: project)
        if let own, own.includes(text) || own.blocks == text.blocks {
            // The same words need no decision, only the knowledge that both
            // are included.
            var hasChanged = false
            if !own.includes(text) {
                var both = own
                both.saves = SectionText.union(own.saves, text.saves)
                let title = try stored(project)?.items[item]?.title.value ?? ""
                try Self.write(both.page(title: title), to: textFile(item, in: project))
                hasChanged = true
            }
            if FileManager.default.fileExists(atPath: other.path) {
                try FileManager.default.removeItem(at: other)
                hasChanged = true
            }
            return hasChanged
        }
        guard let own, !text.includes(own) else {
            try Self.write(page, to: textFile(item, in: project))
            // It may settle what was undecided here too.
            for (_, file) in otherFiles(of: item, in: project) {
                if let undecided = try Self.text(at: file), text.includes(undecided) {
                    try FileManager.default.removeItem(at: file)
                }
            }
            return true
        }
        guard try Self.data(at: other) != page else { return false }
        try Self.write(page, to: other)
        return true
    }

    // MARK: - Files

    static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Nil when there is no file.
    static func data(at url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    static func text(at url: URL) throws -> SectionText? {
        guard let data = try data(at: url) else { return nil }
        guard let text = try? SectionText(page: data) else {
            throw Failure.unreadable(url.lastPathComponent)
        }
        return text
    }

    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }
}
