import AppKit
import LibraryIndexing
import SwiftUI
import Writing

extension SourceForms {
    /// A library book in Chicago style.
    init(_ book: BookReference) {
        func people(_ names: [BookReference.Name]) -> [Person] {
            names.map { Person(full: $0.full, inverted: $0.inverted, family: $0.family) }
        }
        self.init(
            title: book.title, authors: people(book.authors), editors: people(book.editors),
            translators: people(book.translators),
            made: [book.publisher, book.year].compactMap(\.self).joined(separator: ", ")
        )
    }
}

/// How the sources of a project are written, from the references that were
/// imported and from the books' own files.
private struct SourceLookup: Sendable {
    let id: UUID
    var reference: String?
    var title = ""
    var author: String?
    /// The book, if it is an EPUB in the library.
    var file: URL?

    /// `isSure` is false when the book's file can't be read now.
    @concurrent
    static func forms(_ all: [SourceLookup]) async -> [(id: UUID, forms: SourceForms, isSure: Bool)] {
        all.map { one in
            // A reference from the user's own bibliography says which
            // edition, and an e-book's file often doesn't.
            if let reference = one.reference { return (one.id, SourceForms(reference: reference), true) }
            let known = one.file.flatMap(CitableBook.reference(epubURL:))
            return (
                one.id,
                SourceForms(known?.corrected(title: one.title, author: one.author)
                    ?? BookReference(title: one.title, author: one.author)),
                one.file == nil || known != nil
            )
        }
    }
}

extension WritingDesk {

    private func lookup(_ entry: LibraryEntry) -> SourceLookup {
        SourceLookup(
            id: entry.id, title: entry.title, author: entry.author,
            file: entry.isPDF ? nil : entry.epubURL
        )
    }

    /// Work out how everything gathered for a project is written, and what
    /// is cited.
    func updateSources(of id: UUID, onlyMissing: Bool = false) async {
        guard let project = project(id) else { return }
        let entries = Dictionary(
            (OpenRouter.library?.entries ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }
        )
        var wanted: [UUID: SourceLookup] = [:]
        for material in project.allMaterials {
            guard let source = material.sourceID else { continue }
            var one = wanted[source] ?? entries[source].map(lookup)
                ?? SourceLookup(id: source, title: material.title ?? "", author: material.author)
            if material.kind == .source, let quote = material.quote, !quote.isEmpty { one.reference = quote }
            wanted[source] = one
        }
        for citation in citations(in: id) where wanted[citation.source] == nil {
            wanted[citation.source] = entries[citation.source].map(lookup)
        }
        if onlyMissing { wanted = wanted.filter { project.sources[$0.key] == nil } }
        keep(await SourceLookup.forms(wanted.values.filter { $0.reference != nil || !$0.title.isEmpty }), in: id)
    }

    private func keep(_ found: [(id: UUID, forms: SourceForms, isSure: Bool)], in id: UUID) {
        guard let project = project(id) else { return }
        let new = found.filter { one in
            guard let known = project.sources[one.id] else { return true }
            return one.isSure && known.found.value != one.forms
        }
        guard !new.isEmpty else { return }
        change(id) { project in
            for one in new { project.setForms(one.forms, of: one.id, by: mac) }
        }
    }

    /// Have a library book ready to be cited. It joins the project's books.
    func prepare(_ entry: LibraryEntry, for id: UUID) async {
        guard let project = project(id) else { return }
        if !project.bookIDs.contains(entry.id) { gather([.book(entry, for: nil)], in: id) }
        if project.sources[entry.id] == nil {
            keep(await SourceLookup.forms([lookup(entry)]), in: id)
        }
    }

    /// Text pasted from another project can cite what this one doesn't have.
    func adoptSources(for citations: [Citation], in id: UUID) {
        guard let project = project(id) else { return }
        let missing = Set(citations.map(\.source)).filter { project.sources[$0] == nil }
        guard !missing.isEmpty else { return }
        let known = missing.compactMap { source in projects.lazy.compactMap { $0.sources[source] }.first }
        if !known.isEmpty {
            change(id) { project in for source in known { project.add(source) } }
        }
        if known.count < missing.count { Task { await updateSources(of: id, onlyMissing: true) } }
    }

    /// Open a source at the page a citation names, if the book says where
    /// its pages are.
    func openSource(_ id: UUID, pages: String, openWindow: OpenWindowAction) {
        guard let entry = OpenRouter.library?.entries.first(where: { $0.id == id }) else {
            failure = "This source isn\u{2019}t a book in your library."
            return
        }
        let url = entry.epubURL, isPDF = entry.isPDF
        Task {
            let place = await Self.place(of: pages, in: url, isPDF: isPDF)
            guard let place else { return OpenRouter.open(url, openWindow: openWindow) }
            OpenRouter.openInReader(
                url: url, chapterIdx: place.chapter, paragraphIdx: place.paragraph, openWindow: openWindow
            )
        }
    }

    @concurrent
    private static func place(
        of pages: String, in url: URL, isPDF: Bool
    ) async -> (chapter: Int, paragraph: Int)? {
        if isPDF {
            return pages.firstMatch(of: /^PDF pp?\. (\d+)/).flatMap { Int($0.1) }
                .flatMap { $0 > 0 ? ($0 - 1, 0) : nil }
        }
        return (try? CitableBook(epubURL: url))?.passage(onPage: pages)
    }

    /// The page of a mark, as a citation has it. Empty if the book doesn't
    /// say.
    func pages(of mark: UUID, in entry: LibraryEntry) async -> String {
        guard let source = NotesModel.Source(entry),
              let mark = await NotesModel.read([source], from: .shared)
                  .first(where: { $0.entryID == entry.id })?.marks.first(where: { $0.id == mark })
        else { return "" }
        if entry.isPDF { return "PDF p. \(mark.chapterIdx + 1)" }
        return await Self.pages(of: mark, in: entry.epubURL)
    }

    @concurrent
    private static func pages(of mark: Annotation, in url: URL) async -> String {
        guard let book = try? CitableBook(epubURL: url) else { return "" }
        let place = book.place(
            chapter: mark.chapterIdx, elementID: mark.paragraphAnchorId,
            offset: mark.selectionRange?.startOffset ?? 0
        )
        return switch place {
        case .pages(let text), .other(let text): text
        case nil: ""
        }
    }
}

extension AttributedString {
    /// A reference with its italics.
    init(_ spans: [DraftSpan]) {
        self.init()
        for span in spans { self += DraftTextView.styled(span) }
    }
}
