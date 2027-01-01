import Foundation

/// An earlier text of a section.
public struct SectionVersion: Identifiable, Equatable, Sendable {
    /// The file's name.
    public let id: String
    public let date: Date
    /// Kept by Humanist before the text was changed, and not by the user.
    public let isAutomatic: Bool
    public let name: String
    public let blocks: [DraftBlock]
}

/// Earlier versions of sections, and copies of whole projects.
extension ProjectStore {

    // MARK: - Versions of a section

    func versionFolder(_ item: UUID, in project: UUID) -> URL {
        folder(project).appendingPathComponent("Versions", isDirectory: true)
            .appendingPathComponent(item.uuidString, isDirectory: true)
    }

    /// The newest first. One that can't be read is left out.
    public func versions(of item: UUID, in project: UUID) -> [SectionVersion] {
        lock.withLock {
            let folder = versionFolder(item, in: project)
            return Self.names(in: folder).reversed().compactMap { name in
                guard let (time, isAutomatic) = Self.version(name),
                      let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                      let text = try? SectionText(page: data) else { return nil }
                return SectionVersion(
                    id: name, date: time, isAutomatic: isAutomatic,
                    name: SectionText.title(ofPage: data) ?? "", blocks: text.blocks
                )
            }
        }
    }

    /// Keep a text under a name.
    public func keep(
        _ blocks: [DraftBlock], name: String, of item: UUID, in project: UUID, at date: Date = .now
    ) throws {
        try lock.withLock {
            try writeVersion(
                SectionText(blocks).page(title: name), of: item, in: project, at: date,
                isAutomatic: false
            )
        }
    }

    /// Keep what a section has before it is changed: the first time in a
    /// day, and whenever much of it is about to go.
    func keepBefore(
        _ new: [DraftBlock], old: SectionText, of item: UUID, in project: UUID, now: Date = .now
    ) throws {
        guard !old.blocks.isEmpty else { return }
        let folder = versionFolder(item, in: project)
        let last = Self.names(in: folder).last { Self.version($0) != nil }
        if let last, let (date, _) = Self.version(last),
           Calendar.current.isDate(date, inSameDayAs: now) {
            guard old.blocks.wordCount - new.wordCount >= 40 else { return }
        }
        // Not the same text twice.
        if let last, let data = try? Data(contentsOf: folder.appendingPathComponent(last)),
           (try? SectionText(page: data))?.blocks == old.blocks { return }
        try writeVersion(
            old.page(title: ""), of: item, in: project, at: now, isAutomatic: true
        )
    }

    private func writeVersion(
        _ page: Data, of item: UUID, in project: UUID, at date: Date, isAutomatic: Bool
    ) throws {
        // Milliseconds since 1970 have 13 digits until the year 2286, so
        // names sort by time.
        let time = Int(date.timeIntervalSince1970 * 1000)
        let name = "\(time).\(mac).\(isAutomatic ? "auto" : "kept").xhtml"
        try Self.write(page, to: versionFolder(item, in: project).appendingPathComponent(name))
    }

    private static func version(_ name: String) -> (Date, isAutomatic: Bool)? {
        let parts = name.split(separator: ".")
        guard parts.count == 4, parts[3] == "xhtml", let time = Double(parts[0]) else { return nil }
        return (Date(timeIntervalSince1970: time / 1000), parts[2] == "auto")
    }

    /// Versions never change, so the two Macs only hand each other those
    /// that are missing.
    func exchangeVersions(
        of project: UUID, with shared: URL, isWaiting: (URL) -> Bool
    ) throws {
        let shared = shared.appendingPathComponent("Versions", isDirectory: true)
        let own = folder(project).appendingPathComponent("Versions", isDirectory: true)
        for item in Set(Self.names(in: shared) + Self.names(in: own)) where UUID(uuidString: item) != nil {
            let theirs = shared.appendingPathComponent(item, isDirectory: true)
            let ours = own.appendingPathComponent(item, isDirectory: true)
            let there = Set(Self.names(in: theirs)), here = Set(Self.names(in: ours))
            for name in there.subtracting(here) where Self.version(name) != nil {
                let file = theirs.appendingPathComponent(name)
                guard !isWaiting(file), let data = try? Data(contentsOf: file),
                      (try? SectionText(page: data)) != nil else { continue }
                try Self.write(data, to: ours.appendingPathComponent(name))
            }
            for name in here.subtracting(there) where Self.version(name) != nil {
                try Self.write(
                    Data(contentsOf: ours.appendingPathComponent(name)),
                    to: theirs.appendingPathComponent(name)
                )
            }
        }
    }

    // MARK: - Backups

    /// Beside the projects, so that nothing done to them reaches it.
    private func backupFolder(_ project: UUID) -> URL {
        directory.deletingLastPathComponent()
            .appendingPathComponent("\(directory.lastPathComponent) Backups", isDirectory: true)
            .appendingPathComponent(project.uuidString, isDirectory: true)
    }

    /// The days that have a copy of the project, the newest first, as
    /// "2026-12-31".
    public func backups(of project: UUID) -> [String] {
        Self.names(in: backupFolder(project)).filter { $0.count == 10 }.reversed()
    }

    /// Copy the project as it is, once a day, before the first change.
    func backUp(_ project: UUID, now: Date = .now, keeping count: Int = 30) throws {
        let day = now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let folder = backupFolder(project), new = folder.appendingPathComponent(day, isDirectory: true)
        let files = FileManager.default
        guard backedUp[project] != day else { return }
        if !files.fileExists(atPath: new.path), files.fileExists(atPath: outlineFile(project).path) {
            // Whole or not at all.
            let part = folder.appendingPathComponent(".new", isDirectory: true)
            try? files.removeItem(at: part)
            try files.createDirectory(at: part, withIntermediateDirectories: true)
            try files.copyItem(at: outlineFile(project), to: part.appendingPathComponent("Outline.json"))
            if files.fileExists(atPath: textFolder(project).path) {
                try files.copyItem(at: textFolder(project), to: part.appendingPathComponent("Text"))
            }
            try files.moveItem(at: part, to: new)
            for old in backups(of: project).dropFirst(count) {
                try? files.removeItem(at: folder.appendingPathComponent(old))
            }
        }
        backedUp[project] = day
    }

    /// Open a day's copy as a project of its own, beside the present one.
    public func openBackup(_ day: String, of project: UUID, title: (String) -> String) throws -> UUID {
        try lock.withLock {
            let folder = backupFolder(project).appendingPathComponent(day, isDirectory: true)
            guard let data = try Self.data(at: folder.appendingPathComponent("Outline.json")),
                  let outline = try? JSONDecoder().decode(WritingProject.self, from: data) else {
                throw Failure.unreadable("Outline.json")
            }
            var copy = outline.copy()
            copy.title.set(title(outline.title.value), by: mac)
            copy.isDeleted.set(false, by: mac)
            var texts: [UUID: [DraftBlock]] = [:]
            let from = folder.appendingPathComponent("Text", isDirectory: true)
            for name in Self.names(in: from) {
                guard name.hasSuffix(".xhtml"), let item = UUID(uuidString: String(name.dropLast(6)))
                else { continue }
                texts[item] = try Self.text(at: from.appendingPathComponent(name))?.blocks
            }
            try add(copy, texts: texts)
            return copy.id
        }
    }
}
