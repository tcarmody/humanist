import Foundation

/// Contents of `library.json`: entries + collections + rejected-
/// source set + in-flight claims. The two newest fields are optional
/// in the wire shape so pre-feature catalogs decode cleanly.
struct LibraryCatalog: Codable, Equatable {
    var entries: [LibraryEntry] = []
    var collections: [BookCollection] = []
    var rejectedSourceHashes: [String]?
    var claims: [ClaimMarker]?

    /// Decode a catalog file, including the pre-collections shape (a
    /// bare array of entries). Nil when the bytes are neither.
    static func decode(_ data: Data) -> LibraryCatalog? {
        let decoder = JSONDecoder()
        if let catalog = try? decoder.decode(LibraryCatalog.self, from: data) {
            return catalog
        }
        if let legacy = try? decoder.decode([LibraryEntry].self, from: data) {
            return LibraryCatalog(entries: legacy)
        }
        return nil
    }

    /// Canonical form, so two catalogs with the same contents compare
    /// equal: no collection member without an entry, one auto-
    /// collection per source, sorted hashes, nil instead of empty.
    func tidied() -> LibraryCatalog {
        var copy = self
        let known = Set(entries.map(\.id))
        var sources = Set<AutoCollectionSource>()
        copy.collections = collections.compactMap { collection in
            // Two Macs that each generate auto-collections mint
            // different ids for the same one.
            if let source = collection.autoSource,
               !sources.insert(source).inserted { return nil }
            var c = collection
            c.bookIDs = c.bookIDs.filter { known.contains($0) }
            return c
        }
        let rejected = Set(rejectedSourceHashes ?? []).sorted()
        copy.rejectedSourceHashes = rejected.isEmpty ? nil : rejected
        copy.claims = (claims ?? []).isEmpty ? nil : claims
        return copy
    }

    /// Three-way merge. `base` is the catalog both sides started from,
    /// `ours` is in memory, `theirs` is what another Mac (or the CLI)
    /// left on disk. Additions, edits and removals from both sides are
    /// kept; where both changed the same field, ours wins. An item one
    /// side removed and the other edited is kept if the edit is ours.
    static func merge(
        base: LibraryCatalog, ours: LibraryCatalog, theirs: LibraryCatalog
    ) -> LibraryCatalog {
        LibraryCatalog(
            entries: mergeByID(
                base: base.entries, ours: ours.entries, theirs: theirs.entries,
                bothChanged: LibraryEntry.merge
            ),
            collections: mergeByID(
                base: base.collections, ours: ours.collections,
                theirs: theirs.collections,
                bothChanged: BookCollection.merge
            ),
            rejectedSourceHashes: mergeList(
                base: base.rejectedSourceHashes ?? [],
                ours: ours.rejectedSourceHashes ?? [],
                theirs: theirs.rejectedSourceHashes ?? []
            ),
            claims: mergeList(
                base: base.claims ?? [], ours: ours.claims ?? [],
                theirs: theirs.claims ?? []
            )
        ).tidied()
    }

    private static func mergeByID<T: Identifiable & Equatable>(
        base: [T], ours: [T], theirs: [T],
        bothChanged: (_ base: T, _ ours: T, _ theirs: T) -> T
    ) -> [T] {
        func index(_ items: [T]) -> [T.ID: T] {
            Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        let baseByID = index(base)
        let theirsByID = index(theirs)
        let ourIDs = Set(ours.map(\.id))

        var out: [T] = ours.compactMap { mine in
            let original = baseByID[mine.id]
            guard let other = theirsByID[mine.id] else {
                // Gone from disk: they removed it, unless it's new or
                // edited here.
                return mine == original ? nil : mine
            }
            guard let original else { return mine }
            return bothChanged(original, mine, other)
        }
        // Not in memory: new on their side, or removed on ours.
        out += theirs.filter { !ourIDs.contains($0.id) && baseByID[$0.id] == nil }
        return out
    }

    /// Their list, minus what we removed, plus what we added.
    fileprivate static func mergeList<T: Hashable>(
        base: [T], ours: [T], theirs: [T]
    ) -> [T] {
        let removed = Set(base).subtracting(ours)
        let present = Set(base).union(theirs)
        return theirs.filter { !removed.contains($0) }
            + ours.filter { !present.contains($0) }
    }
}

extension LibraryEntry {
    static func merge(
        base: LibraryEntry, ours: LibraryEntry, theirs: LibraryEntry
    ) -> LibraryEntry {
        var out = ours
        func take<V: Equatable>(_ field: WritableKeyPath<LibraryEntry, V>) {
            if ours[keyPath: field] == base[keyPath: field] {
                out[keyPath: field] = theirs[keyPath: field]
            }
        }
        take(\.epubURL)
        take(\.title)
        take(\.languages)
        take(\.addedAt)
        take(\.lastOpened)
        take(\.relativePath)
        take(\.conversionType)
        take(\.author)
        take(\.genre)
        take(\.linkedSourcePDFPath)
        take(\.epubContentHash)
        take(\.epubBookID)
        out.sourceContentHashes = LibraryCatalog.mergeList(
            base: base.sourceContentHashes, ours: ours.sourceContentHashes,
            theirs: theirs.sourceContentHashes
        )
        out.priorPaths = LibraryCatalog.mergeList(
            base: base.priorPaths, ours: ours.priorPaths, theirs: theirs.priorPaths
        )
        return out
    }
}

extension BookCollection {
    static func merge(
        base: BookCollection, ours: BookCollection, theirs: BookCollection
    ) -> BookCollection {
        var out = ours
        if ours.name == base.name { out.name = theirs.name }
        out.bookIDs = LibraryCatalog.mergeList(
            base: base.bookIDs, ours: ours.bookIDs, theirs: theirs.bookIDs
        )
        return out
    }
}
