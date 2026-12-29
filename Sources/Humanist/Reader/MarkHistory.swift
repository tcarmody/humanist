import Foundation

/// A book's marks with enough history to combine two Macs' copies.
///
/// Every change to a mark makes a new version and records which versions
/// it replaced. Combining two histories keeps each version that neither
/// side has replaced, so the result is the same in any order, and a
/// change made on one Mac without seeing the other's never overwrites it:
/// - Notes written on two Macs at once are both kept, one after the other.
/// - A color changed on one Mac while the note changes on another stays
///   changed. Of two new colors, the later one wins.
/// - A mark edited on one Mac while deleted on another stays.
/// - A mark missing from one copy is kept. Only a recorded deletion
///   removes a mark.
struct MarkHistory: Codable, Sendable {

    struct Version: Codable, Equatable, Sendable {
        /// Made from the contents, so that every Mac names the same
        /// version alike.
        let id: String
        /// nil once the mark is deleted.
        let mark: Annotation?
        let changedAt: Date
    }

    struct Entry: Codable, Equatable, Sendable {
        let id: UUID
        /// Versions that nothing has replaced, oldest first. More than
        /// one when Macs changed the mark without seeing each other.
        fileprivate(set) var versions: [Version]
        /// Ids of replaced versions, sorted.
        fileprivate(set) var replaced: [String]
    }

    private(set) var entries: [Entry] = []

    var isEmpty: Bool { entries.isEmpty }

    /// The marks to show, oldest first.
    var marks: [Annotation] {
        entries.compactMap(\.current).enumerated().sorted { a, b in
            a.element.createdAt != b.element.createdAt
                ? a.element.createdAt < b.element.createdAt : a.offset < b.offset
        }.map(\.element)
    }

    // MARK: - Changing marks

    mutating func add(_ mark: Annotation) {
        guard !entries.contains(where: { $0.id == mark.id }) else {
            update(mark, shown: nil)
            return
        }
        var entry = Entry(id: mark.id, versions: [], replaced: [])
        entry.insert(Version(mark.wholeSeconds), replacing: [])
        entries.append(entry)
    }

    /// Replace a mark. `shown` is the mark as it was when the user began
    /// the change: a version that arrived since then is kept as well. nil
    /// replaces whatever is there.
    mutating func update(_ mark: Annotation, shown: Annotation?) {
        guard let index = index(of: mark.id) else {
            if shown != nil { add(mark) }
            return
        }
        var changed = mark
        changed.updatedAt = entries[index].time(for: mark.updatedAt)
        if changed.color != (shown ?? entries[index].current)?.color {
            changed.colorChangedAt = changed.updatedAt
        }
        entries[index].replace(shown, with: Version(changed.wholeSeconds))
    }

    /// Delete a mark. `shown` is as for `update`.
    mutating func remove(id: UUID, shown: Annotation?, at date: Date = Date()) {
        guard let index = index(of: id), entries[index].current != nil else { return }
        let changedAt = entries[index].time(for: date)
        entries[index].replace(
            shown, with: Version(deleting: id, at: changedAt)
        )
    }

    /// Take in marks from a plain list, such as one written by a version
    /// of Humanist without histories. That app may have written a list it
    /// read before other changes arrived, so a mark missing from the list
    /// is not a deletion. If that app has no colors either, the marks in
    /// the list have lost theirs, and keep the ones they have here.
    mutating func adopt(_ marks: [Annotation]) {
        for var mark in marks {
            guard let index = index(of: mark.id) else {
                add(mark)
                continue
            }
            let entry = entries[index]
            if entry.knows(Version(mark.wholeSeconds).id) { continue }
            if mark.color == nil {
                mark.color = entry.current?.color
                mark.colorChangedAt = entry.current?.colorChangedAt
            }
            let version = Version(mark.wholeSeconds)
            entries[index].insert(version, replacing: entry.versions
                .filter { $0.changedAt < version.changedAt }.map(\.id))
        }
    }

    // MARK: - Combining

    mutating func merge(_ other: MarkHistory) {
        for theirs in other.entries {
            if let index = index(of: theirs.id) {
                entries[index].merge(theirs)
            } else {
                entries.append(theirs)
            }
        }
    }

    private func index(of id: UUID) -> Int? {
        entries.firstIndex { $0.id == id }
    }
}

extension MarkHistory: Equatable {
    /// The order of the entries doesn't matter: it differs between Macs.
    static func == (a: MarkHistory, b: MarkHistory) -> Bool {
        guard a.entries.count == b.entries.count else { return false }
        let byID = Dictionary(b.entries.map { ($0.id, $0) }) { first, _ in first }
        return a.entries.allSatisfy { byID[$0.id] == $0 }
    }
}

extension MarkHistory.Version {
    init(_ mark: Annotation) {
        // Only what can change after the mark is made.
        var look = mark.kind.rawValue
        // Marks without a color keep the ids they had before colors.
        if let color = mark.color {
            let changedAt = mark.colorChangedAt?.timeIntervalSince1970 ?? 0
            look += "/\(color.rawValue)/\(Int(changedAt))"
        }
        let contents = [
            mark.id.uuidString, "\(Int(mark.updatedAt.timeIntervalSince1970))",
            look, mark.note ?? "",
        ]
        self.init(
            id: Self.id(contents), mark: mark, changedAt: mark.updatedAt
        )
    }

    init(deleting id: UUID, at date: Date) {
        self.init(
            id: Self.id([
                id.uuidString, "\(Int(date.timeIntervalSince1970))", "deleted",
            ]),
            mark: nil, changedAt: date
        )
    }

    /// The id of `mark`, and the id it has in a list written by a version
    /// of Humanist that drops the color.
    fileprivate static func ids(of mark: Annotation) -> [String] {
        guard mark.color != nil else { return [Self(mark).id] }
        var colorless = mark
        colorless.color = nil
        colorless.colorChangedAt = nil
        return [Self(mark).id, Self(colorless).id]
    }

    private static func id(_ contents: [String]) -> String {
        String(ContentHash.sha256(
            of: Data(contents.joined(separator: "\n").utf8)
        ).prefix(32))
    }
}

extension MarkHistory.Entry {
    /// The mark to show, or nil if it's deleted.
    var current: Annotation? {
        let live = versions.compactMap(\.mark)
        guard var mark = live.last, live.count > 1 else { return live.first }
        var notes: [String] = []
        for note in live.compactMap(\.note) where !note.isEmpty && !notes.contains(note) {
            notes.append(note)
        }
        mark.note = notes.isEmpty ? nil : notes.joined(separator: "\n\n")
        if mark.kind != .bookmark {
            mark.kind = notes.isEmpty ? .highlight : .passage
        }
        for other in live
        where (other.colorChangedAt ?? .distantPast) > (mark.colorChangedAt ?? .distantPast) {
            mark.color = other.color
            mark.colorChangedAt = other.colorChangedAt
        }
        return mark
    }

    /// True for a version this entry already accounts for.
    fileprivate func knows(_ id: String) -> Bool {
        replaced.contains(id) || versions.contains { $0.id == id }
            || current.map(MarkHistory.Version.ids)?.contains(id) == true
    }

    /// A time later than every version here, so that a change is never
    /// taken for an earlier one even when a Mac's clock is wrong.
    fileprivate func time(for date: Date) -> Date {
        guard let last = versions.map(\.changedAt).max() else { return date }
        return max(date, last.addingTimeInterval(1)).wholeSeconds
    }

    fileprivate mutating func replace(
        _ shown: Annotation?, with version: MarkHistory.Version
    ) {
        let currentID = current.map { MarkHistory.Version($0).id }
        let shownID = shown.map { MarkHistory.Version($0.wholeSeconds).id }
        if shownID == nil || shownID == currentID {
            // The combined text of several versions has an id too.
            insert(version, replacing: versions.map(\.id)
                + (current.map(MarkHistory.Version.ids) ?? []))
        } else {
            insert(version, replacing: [shownID].compactMap(\.self))
        }
    }

    fileprivate mutating func insert(
        _ version: MarkHistory.Version, replacing ids: [String]
    ) {
        // Its colorless copy is no news either.
        let copies = version.mark.map(MarkHistory.Version.ids)?.dropFirst() ?? []
        combine(versions: [version], replaced: ids + copies)
    }

    fileprivate mutating func merge(_ other: MarkHistory.Entry) {
        combine(versions: other.versions, replaced: other.replaced)
    }

    private mutating func combine(
        versions more: [MarkHistory.Version], replaced ids: [String]
    ) {
        let gone = Set(replaced).union(ids)
        var seen = gone
        // A Mac whose Humanist has no colors passes versions on without
        // them, so of two copies take the one with a color.
        let all = versions + more
        versions = (all.filter { $0.mark?.color != nil } + all.filter { $0.mark?.color == nil })
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.changedAt, $0.id) < ($1.changedAt, $1.id) }
        replaced = gone.sorted()
    }
}

extension Date {
    /// Marks and positions are stored to the second.
    var wholeSeconds: Date {
        Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down))
    }
}

extension Annotation {
    /// As it will be once saved and read back.
    fileprivate var wholeSeconds: Annotation {
        var copy = self
        copy.createdAt = createdAt.wholeSeconds
        copy.updatedAt = updatedAt.wholeSeconds
        copy.colorChangedAt = colorChangedAt?.wholeSeconds
        return copy
    }
}
