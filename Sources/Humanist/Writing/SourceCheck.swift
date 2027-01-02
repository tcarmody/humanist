import LibraryIndexing
import SwiftUI
import Writing

/// Compares the draft's quotations with the books they are from. It reads
/// the books themselves and asks no model, so it is never a guess.
struct QuotationCheck: Sendable {

    struct Item: Identifiable, Equatable, Sendable {
        let id: Int
        let section: UUID
        let quotation: DraftQuotation
        var result = Result.unknown
        /// The book it was found in.
        var book: UUID?
        /// Where to open that book.
        var chapter = 0
        var paragraph = 0
        /// The page it is on, if another one is cited, or none.
        var page: String?
        /// A page is cited, and not that one.
        var isPageWrong = false

        /// Word for word in the book it cites, and on the page.
        var isRight: Bool {
            result == .exact && !isPageWrong && book == quotation.citation?.source
        }
    }

    enum Result: Equatable, Sendable {
        case exact
        case differs([QuotableText.Difference])
        case missing
        /// The cited book can't be read, for this reason.
        case unreadable(String)
        /// Nothing is cited, and no book of the project has it.
        case unknown
    }

    struct Book: Sendable {
        let id: UUID
        let url: URL
    }

    private struct Opened {
        let book: CitableBook
        let text: QuotableText
        /// Chapter and paragraph of each paragraph in `text`.
        let places: [(chapter: Int, paragraph: Int)]

        init(_ url: URL) throws {
            book = try CitableBook(epubURL: url)
            var all: [String] = [], places: [(Int, Int)] = []
            for (chapter, paragraphs) in book.paragraphs().enumerated() {
                for (index, text) in paragraphs.enumerated() {
                    all.append(text)
                    places.append((chapter, index))
                }
            }
            text = QuotableText(paragraphs: all)
            self.places = places
        }
    }

    /// What was found, in the order of the draft.
    ///
    /// - Parameter books: The project's books that are in the library.
    @concurrent
    static func run(
        _ quotations: [(section: UUID, quotation: DraftQuotation)], in books: [Book],
        progress: @Sendable (Int, Int) async -> Void = { _, _ in }
    ) async throws -> [Item] {
        var items = quotations.enumerated().map {
            Item(id: $0, section: $1.section, quotation: $1.quotation)
        }
        let known = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // One book at a time, because a whole book's words take memory.
        let cited = Dictionary(grouping: items.indices) { items[$0].quotation.citation?.source }
        var done = 0
        let first = books.filter { cited[$0.id] != nil }
        for (source, indices) in cited {
            guard let source, known[source] == nil else { continue }
            for index in indices { items[index].result = .unreadable("The source isn\u{2019}t a book in your library.") }
        }
        for book in first {
            try Task.checkCancellation()
            await progress(done, first.count)
            done += 1
            switch read(book.url) {
            case .failure(let problem):
                for index in cited[book.id] ?? [] { items[index].result = .unreadable(problem.text) }
            case .success(let opened):
                for index in cited[book.id] ?? [] { look(for: &items[index], in: opened, id: book.id) }
            }
        }
        // What has no source, or isn't in the one it cites, may be from
        // another book of the project.
        var open = items.indices.filter { [.missing, .unknown].contains(items[$0].result) }
        guard !open.isEmpty else { return items }
        for (number, book) in books.enumerated() where !open.isEmpty {
            try Task.checkCancellation()
            await progress(number, books.count)
            guard case .success(let opened) = read(book.url) else { continue }
            open.removeAll { index in
                guard items[index].quotation.citation?.source != book.id else { return false }
                var found = items[index]
                look(for: &found, in: opened, id: book.id)
                switch found.result {
                case .exact: break
                // A few words alike are no sign of the same passage.
                case .differs(let parts) where found.quotation.text.split(separator: " ").count >= 10 * parts.count: break
                default: return false
                }
                items[index] = found
                return true
            }
        }
        return items
    }

    private struct Problem: Error { let text: String }

    private static func read(_ url: URL) -> Swift.Result<Opened, Problem> {
        if url.pathExtension.lowercased() == "pdf" {
            return .failure(Problem(text: "This book is a PDF, which can\u{2019}t be checked."))
        }
        let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            .ubiquitousItemDownloadingStatus
        if let status, status == .notDownloaded {
            return .failure(Problem(text: "This book isn\u{2019}t on this Mac. Open it once to fetch it from iCloud."))
        }
        do { return .success(try Opened(url)) } catch {
            return .failure(Problem(text: "This book couldn\u{2019}t be opened."))
        }
    }

    private static func look(for item: inout Item, in opened: Opened, id: UUID) {
        let places: [QuotableText.Place]
        switch opened.text.find(item.quotation.text) {
        case .missing:
            item.result = .missing
            return
        case .exact(let all): (item.result, places) = (.exact, all)
        case .differs(let place, let parts): (item.result, places) = (.differs(parts), [place])
        }
        item.book = id
        (item.chapter, item.paragraph) = opened.places[places[0].lowerBound]
        // On another book's page numbers the citation says nothing.
        let pages = item.quotation.citation.flatMap { $0.source == id ? $0.pages : nil } ?? ""
        var isRight = false, label: String?, canTell = true
        for place in places {
            guard let found = opened.book.pages(
                from: opened.places[place.lowerBound], to: opened.places[place.upperBound]
            ) else { canTell = false; continue }
            if label == nil {
                let numbers = found.first.label == found.last.label
                    ? found.first.label : "\(found.first.label)\u{2013}\(found.last.label)"
                label = found.first.isOfScan ? "PDF p. \(numbers)" : numbers
            }
            // Pages of a scan count otherwise than printed ones.
            let cited = found.first.isOfScan
                ? pages.firstMatch(of: /^PDF pp?\. (.+)/).map { String($0.1) }
                : pages.hasPrefix("PDF") ? nil : pages
            switch cited.flatMap({ QuotableText.isCited($0, from: found.first.label, to: found.last.label) }) {
            case true?: isRight = true
            case false?: break
            case nil: canTell = canTell && pages.isEmpty
            }
        }
        if !isRight, let label, pages.isEmpty || canTell {
            item.page = label
            item.isPageWrong = !pages.isEmpty
        }
    }
}

/// Runs the check for the Writing window, and keeps what it found while the
/// text is corrected.
@MainActor
@Observable
final class SourceChecker {
    struct Report {
        let project: UUID
        /// Nil for the whole draft.
        let part: UUID?
        let items: [QuotationCheck.Item]
        let gathered: [GatheredMaterial]
    }

    private(set) var report: Report?
    /// Shown while it runs.
    private(set) var progress: String?
    @ObservationIgnored private unowned let desk: WritingDesk
    @ObservationIgnored private var running: Task<Void, Never>?

    init(desk: WritingDesk) { self.desk = desk }

    func stop() {
        running?.cancel()
        running = nil
        progress = nil
    }

    func check(_ project: WritingProject, part: UUID?) {
        stop()
        desk.savePending()
        report = nil
        progress = "Looking for quotations\u{2026}"
        let sections = part.map { project.below($0) } ?? project.itemsInOrder.map(\.id)
        let texts = desk.texts.mapValues(\.blocks)
        let books = desk.libraryBooks(of: project).map { QuotationCheck.Book(id: $0.id, url: $0.epubURL) }
        var quotations: [(section: UUID, quotation: DraftQuotation)] = []
        for id in sections {
            for one in (texts[id] ?? []).quotations { quotations.append((section: id, quotation: one)) }
        }
        running = Task { [weak self, quotations] in
            let items = try? await QuotationCheck.run(
                quotations, in: books
            ) { [weak self] done, count in
                await self?.show(done, of: count)
            }
            let gathered = await Self.gathered(for: part, in: project, texts: texts)
            guard let self, !Task.isCancelled, let items else { return }
            report = Report(project: project.id, part: part, items: items, gathered: gathered)
            progress = nil
            running = nil
        }
    }

    private func show(_ done: Int, of count: Int) {
        guard running != nil else { return }
        progress = "Reading book \(done + 1) of \(count)\u{2026}"
    }

    @concurrent
    private static func gathered(
        for part: UUID?, in project: WritingProject, texts: [UUID: [DraftBlock]]
    ) async -> [GatheredMaterial] {
        project.gathered(for: part, texts: texts)
    }
}

/// What is wrong with the quotations, and what was gathered and isn't used.
struct SourceCheckView: View {
    let checker: SourceChecker
    let project: WritingProject
    /// What is checked. Nil for the whole draft.
    let part: UUID?
    /// Show a section of the draft.
    let onShow: (UUID) -> Void
    @State private var showsExact = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Compares the quotations with the books they are from, and lists what you gathered but haven\u{2019}t used.")
                        .foregroundStyle(.secondary)
                    if let progress = checker.progress {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(progress)
                            Spacer()
                            Button("Stop") { checker.stop() }
                        }
                    } else {
                        Button(part == nil ? "Check the Whole Draft" : "Check \u{201C}\(name(part))\u{201D}") {
                            checker.check(project, part: part)
                        }
                        .lineLimit(1)
                    }
                }
                if let report = checker.report, report.project == project.id { results(report) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func name(_ section: UUID?) -> String {
        guard let section, let title = project.items[section]?.title.value else { return "the whole draft" }
        return title.isEmpty ? "Untitled" : title
    }

    @ViewBuilder
    private func results(_ report: SourceChecker.Report) -> some View {
        let wrong = report.items.filter { !$0.isRight }
        let right = report.items.filter { $0.isRight }
        Divider()
        Text("Quotations in \(report.part == nil ? "the whole draft" : "\u{201C}\(name(report.part))\u{201D}")").font(.headline)
        if report.items.isEmpty {
            Text("There are none of four words or more.").foregroundStyle(.secondary)
        } else {
            Text("\(right.count.formatted()) of \(report.items.count.formatted()) are word for word as in the book.")
            ForEach(wrong) { row($0) }
            if !right.isEmpty {
                DisclosureGroup("Word for Word", isExpanded: $showsExact) {
                    VStack(alignment: .leading, spacing: 12) { ForEach(right) { row($0) } }.padding(.top, 8)
                }
            }
        }
        unused(report)
    }

    private func row(_ item: QuotationCheck.Item) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon(item)).foregroundStyle(color(item)).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("\u{201C}\(item.quotation.text)\u{201D}").lineLimit(4).textSelection(.enabled)
                ForEach(explanations(item), id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                HStack(spacing: 12) {
                    Button(name(item.section)) { onShow(item.section) }
                        .lineLimit(1)
                        .help("Show this section")
                    if let book = entry(item.book) {
                        Button("Open Book") {
                            OpenRouter.openInReader(
                                url: book.epubURL, chapterIdx: item.chapter, paragraphIdx: item.paragraph,
                                openWindow: openWindow
                            )
                        }
                        .help("Open \u{201C}\(book.title)\u{201D} at this passage")
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
    }

    private func entry(_ id: UUID?) -> LibraryEntry? {
        id.flatMap { id in OpenRouter.library?.entries.first { $0.id == id } }
    }

    private func explanations(_ item: QuotationCheck.Item) -> [String] {
        Self.explanations(item, bookTitle: entry(item.book)?.title)
    }

    static func explanations(_ item: QuotationCheck.Item, bookTitle: String?) -> [String] {
        let cited = item.quotation.citation
        var out: [String] = []
        switch item.result {
        case .exact: break
        case .differs(let parts):
            out += parts.prefix(6).map { part in
                if part.quoted.isEmpty { return "The book also has \u{201C}\(part.source)\u{201D}." }
                if part.source.isEmpty { return "The book doesn\u{2019}t have \u{201C}\(part.quoted)\u{201D}." }
                return "The book has \u{201C}\(part.source)\u{201D}, not \u{201C}\(part.quoted)\u{201D}."
            }
            if parts.count > 6 { out.append("And \(parts.count - 6) more differences.") }
        case .missing: out.append("Not found in the book it cites.")
        case .unreadable(let reason): out.append(reason)
        case .unknown: out.append("Nothing is cited, and it isn\u{2019}t in the project\u{2019}s books.")
        }
        if let book = item.book, book != cited?.source, let bookTitle {
            out.append(cited == nil
                ? "From \u{201C}\(bookTitle)\u{201D}, which isn\u{2019}t cited here."
                : "From \u{201C}\(bookTitle)\u{201D}, and another source is cited.")
        }
        if let page = item.page {
            let place = page.hasPrefix("PDF") ? page : "\(page.contains("\u{2013}") ? "pp." : "p.") \(page)"
            out.append(item.isPageWrong
                ? "It is on \(place), and the note says \(cited?.pages ?? "")."
                : "It is on \(place).")
        }
        return out
    }

    private func icon(_ item: QuotationCheck.Item) -> String {
        switch item.result {
        case .exact: item.isRight ? "checkmark.circle" : "book.pages"
        case .differs: "exclamationmark.triangle"
        case .missing: "xmark.circle"
        case .unreadable, .unknown: "questionmark.circle"
        }
    }

    private func color(_ item: QuotationCheck.Item) -> Color {
        switch item.result {
        case .exact: item.isRight ? .green : .orange
        case .differs: .orange
        case .missing: .red
        case .unreadable, .unknown: .secondary
        }
    }

    // MARK: - Gathered

    @ViewBuilder
    private func unused(_ report: SourceChecker.Report) -> some View {
        let open = report.gathered.filter { !$0.isUsed }.map(\.material)
        let marks = open.filter { $0.kind == .mark }
        let sources = open.filter { $0.kind == .book || $0.kind == .source }
        if !marks.isEmpty {
            Divider()
            Text("Highlights Not Quoted").font(.headline)
            Text("You may have used them in your own words.").foregroundStyle(.secondary)
            ForEach(marks) { mark in
                VStack(alignment: .leading, spacing: 2) {
                    Text(mark.quote ?? "").lineLimit(3)
                    Text([mark.title, mark.author].compactMap(\.self).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        if !sources.isEmpty {
            Divider()
            Text("Sources Not Cited").font(.headline)
            ForEach(sources) { source in
                Text(source.quote ?? [source.title, source.author].compactMap(\.self).joined(separator: ", "))
                    .lineLimit(3)
            }
        }
        if open.allSatisfy({ $0.kind == .note }), !report.gathered.isEmpty {
            Divider()
            Text("Every source and highlight gathered here is used.")
        }
    }
}
