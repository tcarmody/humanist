import AppKit
import Combine
import LibraryIndexing
import PDFIngest
import PDFKit

/// A PDF open for reading: finding text, highlights, notes, bookmarks
/// and the reading position.
///
/// Highlights are drawn over the page and stored with the marks for
/// EPUBs, in `AnnotationStore`. The PDF file itself is never changed.
@MainActor
final class PDFReaderModel: ObservableObject {
    /// A place where the find text appears.
    struct Match: Equatable, Sendable {
        let page: Int
        let range: NSRange
    }

    /// A highlight as it is on the page.
    private struct Drawing {
        let color: HighlightColor
        let parts: [(page: PDFPage, annotation: PDFAnnotation)]
    }

    let url: URL
    let controller: PDFViewerController

    /// In reading order.
    @Published private(set) var marks: [Annotation] = []
    /// False until the marks for this file have been loaded. Nothing is
    /// saved before then.
    @Published private(set) var isReady = false
    @Published private(set) var isInLibrary = false
    /// Page on screen, from 0.
    @Published private(set) var pageIndex = 0
    /// True for a scan: there is nothing for find or search to read.
    @Published private(set) var hasNoText = false
    @Published private(set) var matches: [Match] = []
    @Published private(set) var currentMatch: Int?
    @Published private(set) var isFinding = false
    @Published private(set) var toast: String?
    /// The highlight whose note is being written.
    @Published var editedMark: Annotation?
    let contents: [OutlineEntry]

    /// Where marks and position are stored.
    private var storageKey: String?
    private var drawn: [UUID: Drawing] = [:]
    private var pageTexts: Task<[PDFPageText], Never>?
    private var finding: Task<Void, Never>?
    private var savingPosition: Task<Void, Never>?
    /// The page the reader opened at. nil after going to a search result.
    private var openingPage: Int?
    /// The position that is saved, or that the reader opened at.
    private var settled: ReadingPosition?
    private var hasMoved = false
    private var observers: Set<AnyCancellable> = []
    private weak var library: LibraryStore?

    private var pdfView: PDFView { controller.pdfView }
    private var document: PDFDocument? { controller.document }

    init(url: URL) {
        self.url = url
        let view = MarkablePDFView()
        controller = PDFViewerController(pdfURL: url, view: view)
        contents = controller.document.map(PDFOutlineExtractor.extract) ?? []
        view.addMarkItems = { [weak self] menu, point in
            self?.addItems(to: menu, at: point)
        }
    }

    // MARK: - Opening

    func start(library: LibraryStore) async {
        guard storageKey == nil, document != nil else { return }
        self.library = library
        isInLibrary = library.readingKey(forPDF: url) != nil
        let url = url
        let key: String?
        if let stored = library.readingKey(forPDF: url) {
            key = stored
        } else {
            key = await Task.detached(priority: .userInitiated) {
                try? ContentHash.sha256(of: url)
            }.value
        }
        guard storageKey == nil, let key else { return }
        storageKey = key
        // Marks and position from the user's other Macs, if shared.
        await ReadingSync.shared.syncBeforeOpening([key])
        show(marks: AnnotationStore.load(forContentHash: key).annotations)
        // Let the view lay out first, or it returns to the first page.
        await Task.yield()
        if !takeJump() {
            openingPage = 0
            if let position = ReadingPositionStore.load(forContentHash: key) {
                restore(position)
            }
        }
        isReady = true
        pageChanged()
        observe()
        await checkForText()
    }

    private func observe() {
        let center = NotificationCenter.default
        center.publisher(for: .PDFViewPageChanged, object: pdfView)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.pageChanged() }
            }
            .store(in: &observers)
        center.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.savePosition()
                    ReadingSync.shared.sendBeforeQuitting()
                }
            }
            .store(in: &observers)
        center.publisher(for: .humanistReadingDataSynced)
            .compactMap { $0.userInfo?["keys"] as? Set<String> }
            .sink { [weak self] keys in
                MainActor.assumeIsolated { self?.takeSyncedData(keys) }
            }
            .store(in: &observers)
        center.publisher(for: .humanistOpenAtParagraph)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // Taking a jump that isn't for this file does nothing.
                MainActor.assumeIsolated { _ = self?.takeJump() }
            }
            .store(in: &observers)
    }

    private func checkForText() async {
        let texts = await loadPageTexts().value
        hasNoText = !texts.isEmpty && texts.allSatisfy(\.isEmpty)
    }

    /// Every page's text, read once in the background from a second
    /// copy of the document, so that reading it doesn't hold up the
    /// view.
    private func loadPageTexts() -> Task<[PDFPageText], Never> {
        if let pageTexts { return pageTexts }
        let url = url
        let count = document?.pageCount ?? 0
        let task = Task.detached(priority: .utility) {
            var texts = [PDFPageText](repeating: PDFPageText(""), count: count)
            try? PDFFile.forEachPageText(of: url) { page, text in
                try Task.checkCancellation()
                if texts.indices.contains(page) { texts[page] = PDFPageText(text) }
            }
            return texts
        }
        pageTexts = task
        return task
    }

    // MARK: - Position

    private func pageChanged() {
        if let page = pdfView.currentPage, let document {
            pageIndex = document.index(for: page)
        }
        guard isReady else { return }
        savingPosition?.cancel()
        savingPosition = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.savePosition()
        }
    }

    /// Also called as the window closes, because scrolling within a
    /// page isn't reported.
    ///
    /// Does nothing until the user moves: just opening a PDF mustn't
    /// replace a later position from another Mac.
    func savePosition() {
        guard isReady, let place = currentPosition() else { return }
        if let settled {
            guard place.spineIndex != settled.spineIndex
                    || abs(place.scrollFraction - settled.scrollFraction) > 0.02
            else { return }
        } else if place.spineIndex == openingPage {
            settled = place
            return
        }
        settled = place
        hasMoved = true
        ReadingPositionStore.save(place)
    }

    private func currentPosition() -> ReadingPosition? {
        guard let storageKey, let document,
              let place = pdfView.currentDestination, let page = place.page
        else { return nil }
        let bounds = page.bounds(for: pdfView.displayBox)
        let fraction = bounds.height > 0
            ? (bounds.maxY - place.point.y) / bounds.height : 0
        return ReadingPosition(
            contentHash: storageKey, spineIndex: document.index(for: page),
            scrollFraction: min(max(fraction, 0), 1)
        )
    }

    /// Show what has arrived from another Mac.
    private func takeSyncedData(_ keys: Set<String>) {
        guard isReady, let storageKey, keys.contains(storageKey) else { return }
        show(marks: AnnotationStore.load(forContentHash: storageKey).annotations)
        // Don't pull the page away from someone who is reading.
        savePosition()
        if !hasMoved, openingPage != nil,
           let position = ReadingPositionStore.load(forContentHash: storageKey) {
            restore(position)
        }
    }

    private func restore(_ position: ReadingPosition) {
        guard let page = document?.page(at: position.spineIndex) else { return }
        openingPage = position.spineIndex
        settled = nil
        let bounds = page.bounds(for: pdfView.displayBox)
        pdfView.go(to: PDFDestination(page: page, at: CGPoint(
            x: kPDFDestinationUnspecifiedValue,
            y: bounds.maxY - position.scrollFraction * bounds.height
        )))
    }

    func go(toPage index: Int) {
        guard let page = document?.page(at: index) else { return }
        pdfView.go(to: page)
    }

    /// Go where a library search result points, if one is waiting.
    private func takeJump() -> Bool {
        guard let jump = OpenRouter.takeJump(for: url) else { return false }
        if let mark = jump.mark {
            go(to: mark)
            return true
        }
        guard let page = document?.page(at: jump.chapterIdx) else { return false }
        pdfView.go(to: page)
        let text = page.string ?? ""
        let passages = PDFPassages.split(text)
        guard passages.indices.contains(jump.paragraphIdx) else { return true }
        let passage = passages[jump.paragraphIdx].range
        let pageText = PDFPageText(text)
        let ranges = jump.highlights.flatMap {
            pageText.ranges(of: $0, wholeWords: true, within: passage)
        }.sorted { $0.location < $1.location }
        let selections = ranges.compactMap { page.selection(for: $0) }
        selections.forEach { $0.color = .findHighlightColor }
        pdfView.highlightedSelections = selections
        if let target = selections.first ?? page.selection(for: passage) {
            pdfView.go(to: target)
        }
        return true
    }

    // MARK: - Finding

    func find(_ query: String) {
        finding?.cancel()
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            endFind()
            return
        }
        isFinding = true
        let texts = loadPageTexts()
        let start = pageIndex
        finding = Task { [weak self] in
            // Wait for a pause in typing.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let pages = await texts.value
            let found = await Self.matches(of: query, in: pages)
            guard !Task.isCancelled, let self else { return }
            self.matches = found
            self.isFinding = false
            self.highlightMatches()
            self.show(match: found.firstIndex { $0.page >= start } ?? 0)
        }
    }

    @concurrent
    private nonisolated static func matches(
        of query: String, in pages: [PDFPageText]
    ) async -> [Match] {
        var out: [Match] = []
        for (page, text) in pages.enumerated() {
            if Task.isCancelled { return [] }
            out += text.ranges(of: query).map { Match(page: page, range: $0) }
        }
        return out
    }

    func findNext() { step(by: 1) }
    func findPrevious() { step(by: -1) }

    private func step(by offset: Int) {
        guard let currentMatch, !matches.isEmpty else { return }
        show(match: (currentMatch + offset + matches.count) % matches.count)
    }

    private func show(match index: Int) {
        guard matches.indices.contains(index), let selection = selection(matches[index])
        else {
            currentMatch = nil
            return
        }
        currentMatch = index
        pdfView.setCurrentSelection(selection, animate: true)
        pdfView.scrollSelectionToVisible(nil)
    }

    func endFind() {
        finding?.cancel()
        matches = []
        currentMatch = nil
        isFinding = false
        pdfView.highlightedSelections = nil
        pdfView.clearSelection()
    }

    /// Mark every match, up to a number that stays quick to draw.
    private func highlightMatches() {
        let selections = matches.prefix(500).compactMap(selection)
        selections.forEach { $0.color = .findHighlightColor }
        pdfView.highlightedSelections = selections
    }

    private func selection(_ match: Match) -> PDFSelection? {
        document?.page(at: match.page)?.selection(for: match.range)
    }

    // MARK: - Marks

    /// Highlight the selected text, then open its note if asked.
    /// A color given here is used for the next highlights too.
    func highlightSelection(
        in color: HighlightColor? = nil, addingNote: Bool = false
    ) {
        guard isReady else {
            show(toast: "Your marks are still loading. Try again in a moment.")
            return
        }
        guard let document, let selection = pdfView.currentSelection,
              let text = selection.string?
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else {
            show(toast: "Select some text first.")
            return
        }
        let regions = selection.selectionsByLine().flatMap { line in
            line.pages.compactMap { page -> Annotation.PageRegion? in
                let rect = line.bounds(for: page)
                guard rect.width > 0, rect.height > 0 else { return nil }
                return Annotation.PageRegion(page: document.index(for: page), rect: rect)
            }
        }
        guard let first = regions.first else { return }
        if let color { HighlightColor.latest = color }
        let mark = Annotation(
            chapterIdx: first.page, selectedText: text, kind: .highlight,
            pageRegions: regions, color: color ?? .latest
        )
        add(mark)
        pdfView.clearSelection()
        if addingNote { editedMark = mark }
    }

    /// Bookmark the page on screen, or remove its bookmark.
    func toggleBookmark() {
        guard isReady else { return }
        if let bookmark = marks.first(where: {
            $0.kind == .bookmark && $0.chapterIdx == pageIndex
        }) {
            remove(bookmark)
        } else {
            add(Annotation(chapterIdx: pageIndex, kind: .bookmark))
        }
    }

    var isPageBookmarked: Bool {
        marks.contains { $0.kind == .bookmark && $0.chapterIdx == pageIndex }
    }

    private func add(_ mark: Annotation) {
        guard let storageKey else { return }
        show(marks: AnnotationStore.add(mark, forContentHash: storageKey)
            ?? marks + [mark])
    }

    func remove(_ mark: Annotation) {
        guard let storageKey else { return }
        show(marks: AnnotationStore.remove(
            id: mark.id, shown: mark, forContentHash: storageKey
        ) ?? marks.filter { $0.id != mark.id })
    }

    /// `mark` is the mark as it was when the user began the note: another
    /// Mac may have changed or deleted it since.
    func setNote(_ note: String, on mark: Annotation) {
        guard let storageKey else { return }
        let changed = mark.withNote(note)
        guard changed.note != mark.note else { return }
        save(changed, shown: mark, key: storageKey)
    }

    func setColor(_ color: HighlightColor, on mark: Annotation) {
        guard let storageKey, mark.shownColor != color else { return }
        var changed = mark
        changed.color = color
        save(changed, shown: mark, key: storageKey)
    }

    private func save(_ changed: Annotation, shown: Annotation, key: String) {
        var changed = changed
        changed.updatedAt = Date()
        show(marks: AnnotationStore.update(
            changed, shown: shown, forContentHash: key
        ) ?? marks.map { $0.id == changed.id ? changed : $0 })
    }

    private func show(marks new: [Annotation]) {
        let colors = Dictionary(new.map { ($0.id, $0.shownColor) }) { first, _ in first }
        for (id, drawing) in drawn where colors[id] != drawing.color {
            drawn[id] = nil
            for (page, annotation) in drawing.parts {
                page.removeAnnotation(annotation)
            }
        }
        for mark in new where drawn[mark.id] == nil { draw(mark) }
        marks = Self.sorted(new)
    }

    func go(to mark: Annotation) {
        guard let region = mark.pageRegions?.first,
              let page = document?.page(at: region.page) else {
            go(toPage: mark.chapterIdx)
            return
        }
        // A little above the highlight, so it isn't against the edge.
        pdfView.go(to: region.rect.insetBy(dx: 0, dy: -40), on: page)
    }

    private func draw(_ mark: Annotation) {
        guard let document, let regions = mark.pageRegions else { return }
        let color = mark.shownColor
        drawn[mark.id] = Drawing(color: color, parts: regions.compactMap { region in
            guard let page = document.page(at: region.page) else { return nil }
            let annotation = PDFAnnotation(
                bounds: region.rect, forType: .highlight, withProperties: nil
            )
            annotation.color = color.pdfColor
            page.addAnnotation(annotation)
            return (page, annotation)
        })
    }

    private func mark(at point: CGPoint) -> Annotation? {
        guard let document, let page = pdfView.page(for: point, nearest: false)
        else { return nil }
        let place = pdfView.convert(point, to: page)
        let index = document.index(for: page)
        return marks.last { mark in
            mark.pageRegions?.contains { $0.page == index && $0.rect.contains(place) } == true
        }
    }

    private func addItems(to menu: NSMenu, at point: CGPoint) {
        var items: [NSMenuItem] = []
        if let mark = mark(at: point) {
            items = [
                ActionMenuItem.colors(selected: mark.shownColor) { [weak self] color in
                    self?.setColor(color, on: mark)
                },
                ActionMenuItem(mark.note == nil ? "Add Note…" : "Edit Note…") { [weak self] in
                    self?.editedMark = mark
                },
                ActionMenuItem("Remove Highlight") { [weak self] in self?.remove(mark) },
            ]
        } else if pdfView.currentSelection?.string?.isEmpty == false {
            items = [
                ActionMenuItem("Highlight") { [weak self] in self?.highlightSelection() },
                ActionMenuItem.colors(selected: .latest) { [weak self] color in
                    self?.highlightSelection(in: color)
                },
                ActionMenuItem("Highlight and Add Note…") { [weak self] in
                    self?.highlightSelection(addingNote: true)
                },
                ActionMenuItem("Copy with Citation") { [weak self] in self?.copyCitation() },
            ]
        }
        guard !items.isEmpty else { return }
        items.append(.separator())
        for (position, item) in items.enumerated() {
            menu.insertItem(item, at: position)
        }
    }

    /// By page, then down the page.
    nonisolated static func sorted(_ marks: [Annotation]) -> [Annotation] {
        marks.sorted { a, b in
            if a.chapterIdx != b.chapterIdx { return a.chapterIdx < b.chapterIdx }
            // Bookmarks are for the whole page, so they come first.
            let aTop = a.pageRegions?.first?.rect.maxY ?? .infinity
            let bTop = b.pageRegions?.first?.rect.maxY ?? .infinity
            return aTop != bTop ? aTop > bTop : a.createdAt < b.createdAt
        }
    }

    // MARK: - Taking text elsewhere

    var title: String {
        let canonical = url.canonicalForFile
        return library?.entries.first {
            $0.epubURL.canonicalForFile == canonical
        }?.title ?? url.deletingPathExtension().lastPathComponent
    }

    func copyCitation() {
        guard let selection = pdfView.currentSelection,
              let text = selection.string, !text.isEmpty else {
            show(toast: "Select some text first.")
            return
        }
        // The number printed on the page, where the PDF says what it is.
        let page = selection.pages.first?.label ?? "\(pageIndex + 1)"
        let book = LibraryReferences.reference(
            for: url, from: nil, title: title, author: PDFFile.info(of: url)?.author
        )
        CitationClipboard.copy(
            quotation: PDFPageText.flowing(text),
            from: CitationStyle.current.cite(book, at: .pages(page))
        )
        show(toast: "Copied with citation.")
    }

    var marksAsMarkdown: String {
        AnnotationMarkdownExporter.markdown(
            bookTitle: title,
            author: PDFFile.info(of: url)?.author,
            annotations: marks,
            chapterTitles: Dictionary(
                marks.map { ($0.chapterIdx, "Page \($0.chapterIdx + 1)") },
                uniquingKeysWith: { first, _ in first }
            )
        )
    }

    func copyMarks() {
        copy(marksAsMarkdown)
        show(toast: "Copied marks to clipboard.")
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func show(toast message: String) {
        toast = message
        Task {
            try? await Task.sleep(for: .seconds(2))
            if toast == message { toast = nil }
        }
    }

    // MARK: - Library

    func addToLibrary() async {
        guard let library else { return }
        let summary = await PDFLibraryImporter.add([url], to: library)
        isInLibrary = summary.failures.isEmpty
        show(toast: isInLibrary
            ? "Added to your library." : summary.message ?? "Couldn\u{2019}t add this PDF.")
    }
}

/// Adds items for highlights to PDFKit's own context menu.
private final class MarkablePDFView: PDFView {
    var addMarkItems: ((NSMenu, CGPoint) -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        addMarkItems?(menu, convert(event.locationInWindow, from: nil))
        return menu
    }
}
