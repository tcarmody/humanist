import AppKit
import Document
import EPUB
import Foundation
import PDFIngest
import Pipeline

/// Steps through a book's scanned pages and the words on each that may
/// have been misread. Backs `ProofreadingSheet`.
@MainActor
final class ProofreadingSession: ObservableObject {
    enum Phase: Equatable {
        case reading
        /// `current` is the word to look at.
        case word
        /// Nothing on this page is doubtful.
        case pageIsClean
        /// The last page has been checked.
        case finished
        case failed(String)
    }

    /// One word on the list and what became of it.
    struct Item: Identifiable, Equatable {
        var word: DoubtfulWord
        var isDecided = false
        var id: UUID { word.id }
    }

    /// A page's scan and what the readers made of it.
    struct Scan: Sendable {
        var image: CGImage
        var reading: Proofreader.PageReading
    }

    @Published private(set) var phase: Phase = .reading
    @Published private(set) var pageIndex: Int
    @Published private(set) var items: [Item] = []
    @Published private(set) var itemIndex = 0
    @Published private(set) var image: CGImage?
    /// Words changed since the sheet opened.
    @Published private(set) var replacedCount = 0
    /// Also stop at words that every reading agrees on but the dictionary
    /// lacks. On the test pages one in sixteen of these was an error, so
    /// it's off unless asked for.
    @Published var includesDictionaryWords: Bool {
        didSet {
            guard includesDictionaryWords != oldValue else { return }
            UserDefaults.standard.set(includesDictionaryWords, forKey: Self.dictionaryKey)
            if case .reading = phase { return }
            listWords()
        }
    }

    let pages: [PageMap.Entry]
    private let vm: EditorViewModel
    private let pdfURL: URL
    private let read: @Sendable (URL, Int, [BCP47]) async throws -> Scan
    private var scans: [Int: Task<Scan, Error>] = [:]
    private var work: Task<Void, Never>?
    private var checked: ProofreadPages
    private var kept: Set<String> = []

    private static let dictionaryKey = "proofreading.includesDictionaryWords"

    /// Nil when the book has no scan or no page markers to go with it.
    init?(
        vm: EditorViewModel, startingAt anchorId: String?,
        read: @escaping @Sendable (URL, Int, [BCP47]) async throws -> Scan = ProofreadingSession.readScan
    ) {
        guard let pdf = vm.sourcePDFURL, pdf.pathExtension.lowercased() == "pdf",
              let map = vm.pageMap, !map.entries.isEmpty, let book = vm.book
        else { return nil }
        self.vm = vm
        self.read = read
        pdfURL = pdf
        let entries = map.entries.sorted { $0.pdfPage < $1.pdfPage }
        pages = entries
        checked = ProofreadPages.read(workingDirectory: book.workingDirectory)
        includesDictionaryWords = UserDefaults.standard.bool(forKey: Self.dictionaryKey)
        pageIndex = entries.firstIndex { $0.anchorId == anchorId } ?? 0
    }

    deinit {
        work?.cancel()
        for scan in scans.values { scan.cancel() }
    }

    // MARK: - what the sheet shows

    var current: DoubtfulWord? {
        guard phase == .word, items.indices.contains(itemIndex) else { return nil }
        return items[itemIndex].word
    }

    /// Sets the zoom, so that it stays the same for the whole page.
    var wordHeight: CGFloat? { reading?.wordHeight }

    var pdfPageNumber: Int { pages[pageIndex].pdfPage + 1 }
    var checkedCount: Int {
        pages.filter { page in
            chapterText(page).map { checked.isChecked(page.anchorId, in: $0) } ?? false
        }.count
    }

    /// The text around the current word.
    var context: (before: String, after: String) {
        guard let word = current, let text = chapterText(pages[pageIndex]) else { return ("", "") }
        let markup = text as NSString
        guard NSMaxRange(word.range) <= markup.length else { return ("", "") }
        let from = max(0, word.range.location - 400)
        let end = min(markup.length, NSMaxRange(word.range) + 400)
        var before = Self.plain(markup.substring(
            with: NSRange(location: from, length: word.range.location - from)
        ), cutAtStart: true)
        var after = Self.plain(markup.substring(
            with: NSRange(location: NSMaxRange(word.range), length: end - NSMaxRange(word.range))
        ), cutAtStart: false)
        // Cut between words.
        if before.count > 90 {
            before = "… " + before.suffix(90).drop { $0 != " " }.dropFirst()
        }
        if after.count > 90, let space = after.prefix(90).lastIndex(of: " ") {
            after = after[..<space] + " …"
        }
        return (before, after)
    }

    /// Other readings first, then the dictionary's guesses.
    var suggestions: [String] {
        guard let word = current else { return [] }
        var all = word.readings
        if !lexicon.isKnown(word.text) {
            for guess in lexicon.guesses(for: word.text).prefix(3) where !all.contains(guess) {
                all.append(guess)
            }
        }
        return Array(all.filter { $0 != word.text }.prefix(4))
    }

    // MARK: - moving about

    func start() { open(page: pageIndex) }

    /// Leaves the word as it is.
    func keep() {
        guard current != nil else { return }
        items[itemIndex].isDecided = true
        advance()
    }

    /// Leaves this word alone wherever it turns up, until the sheet closes.
    func keepEverywhere() {
        guard let word = current else { return }
        kept.insert(word.text)
        for i in items.indices where items[i].word.text == word.text { items[i].isDecided = true }
        advance()
    }

    func replace(with replacement: String) {
        guard let word = current, word.canReplace else { return }
        let new = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != word.text else { return keep() }
        let page = pages[pageIndex]
        guard let text = chapterText(page) else { return }
        let markup = text as NSString
        // The text can't change under the sheet, but a wrong range would
        // write over something else.
        guard NSMaxRange(word.range) <= markup.length,
              Self.plain(markup.substring(with: word.range), cutAtStart: false) == word.text
        else { return listWords() }
        let escaped = new.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        vm.writeChapterText(
            markup.replacingCharacters(in: word.range, with: escaped), to: url(of: page)
        )
        let change = (escaped as NSString).length - word.range.length
        for i in items.indices where items[i].word.range.location > word.range.location {
            items[i].word.range.location += change
        }
        items[itemIndex].word.text = new
        items[itemIndex].word.range.length += change
        items[itemIndex].isDecided = true
        replacedCount += 1
        advance()
    }

    var canGoBack: Bool { itemIndex > 0 || pageIndex > 0 }

    /// The word before, or the page before when this is the first.
    func back() {
        if phase == .word, itemIndex > 0 {
            itemIndex -= 1
        } else if pageIndex > 0 {
            open(page: pageIndex - 1)
        }
    }

    /// On to the next page that hasn't been checked.
    func nextPage() {
        let next = pages.indices.first { i in
            guard i > pageIndex, let text = chapterText(pages[i]) else { return false }
            return !checked.isChecked(pages[i].anchorId, in: text)
        }
        if let next { open(page: next) } else { phase = .finished }
    }

    func open(page index: Int) {
        guard pages.indices.contains(index) else { return }
        work?.cancel()
        pageIndex = index
        phase = .reading
        items = []
        itemIndex = 0
        image = nil
        // Read ahead, and let go of pages left behind.
        for (key, scan) in scans where !(index - 1...index + 2).contains(key) {
            scan.cancel()
            scans[key] = nil
        }
        let scan = scan(of: index)
        work = Task { [weak self] in
            do {
                let result = try await scan.value
                guard let self, !Task.isCancelled else { return }
                self.image = result.image
                self.reading = result.reading
                self.listWords()
                if index + 1 < self.pages.count { _ = self.scan(of: index + 1) }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.scans[index] = nil
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Call when the sheet closes.
    func finish() {
        work?.cancel()
        for scan in scans.values { scan.cancel() }
        scans = [:]
        vm.didFinishProofreading(changedText: replacedCount > 0)
    }

    // MARK: - the words

    private var reading: Proofreader.PageReading?
    private lazy var lexicon = ProofreadingLexicon(language: vm.languageForReOCR)

    private func listWords() {
        let page = pages[pageIndex]
        guard let reading, let text = chapterText(page),
              let where_ = PageText(anchorId: page.anchorId, pageIndex: page.pdfPage, in: text)
        else {
            phase = .failed("This page's marker is missing from the text.")
            return
        }
        items = Proofreader.doubts(
            in: text, page: where_, reading: reading, isKnown: lexicon.isKnown
        ).filter {
            !kept.contains($0.text)
                && ($0.reason == .readDifferently || includesDictionaryWords)
        }.map { Item(word: $0) }
        itemIndex = 0
        if items.isEmpty {
            markChecked()
            phase = .pageIsClean
        } else {
            phase = .word
        }
    }

    private func advance() {
        if let next = items.indices.first(where: { $0 > itemIndex && !items[$0].isDecided }) {
            itemIndex = next
            return
        }
        markChecked()
        nextPage()
    }

    private func markChecked() {
        let page = pages[pageIndex]
        guard let text = chapterText(page), let book = vm.book else { return }
        checked.markChecked(page.anchorId, in: text)
        try? checked.write(workingDirectory: book.workingDirectory)
        vm.didRecordProofreading()
    }

    // MARK: - reading

    private func scan(of index: Int) -> Task<Scan, Error> {
        if let running = scans[index] { return running }
        let page = pages[index].pdfPage, url = pdfURL
        let languages = vm.languagesForReOCR(), read = read
        // One page at a time: two at once can leave Vision with no words.
        let earlier = scans.values
        let task = Task.detached(priority: .userInitiated) {
            for other in earlier { _ = try? await other.value }
            try Task.checkCancellation()
            return try await read(url, page, languages)
        }
        scans[index] = task
        return task
    }

    nonisolated static func readScan(
        _ url: URL, page: Int, languages: [BCP47]
    ) async throws -> Scan {
        let image = try PDFRenderer(dpi: 400).renderPage(at: page, of: PDFLoader().load(url))
        return Scan(
            image: image,
            reading: try await Proofreader().read(image, languages: languages)
        )
    }

    private func url(of page: PageMap.Entry) -> URL {
        (vm.book?.workingDirectory ?? URL(fileURLWithPath: "/"))
            .appendingPathComponent(page.xhtmlFile).canonicalForFile
    }

    private func chapterText(_ page: PageMap.Entry) -> String? {
        vm.readChapterText(url(of: page))
    }

    /// Markup as a reader sees it. The start may be cut inside a tag.
    static func plain(_ markup: String, cutAtStart: Bool) -> String {
        var text = markup
        if cutAtStart, let close = text.firstIndex(of: ">"),
           text[..<close].firstIndex(of: "<") == nil {
            text = String(text[text.index(after: close)...])
        }
        text = text
            .replacingOccurrences(of: #"<[^>]*(>|$)"#, with: "\u{1}", options: .regularExpression)
            .replacingOccurrences(of: "\u{1}+", with: "\u{1}", options: .regularExpression)
        for (name, character) in [
            ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"),
            ("&#39;", "'"), ("&#160;", " "), ("&amp;", "&"),
        ] {
            text = text.replacingOccurrences(of: name, with: character)
        }
        return text.replacingOccurrences(of: "\u{1}", with: "")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }
}

/// The Mac's spelling dictionary in the book's language.
@MainActor
final class ProofreadingLexicon {
    private let language: String?
    private var known: [String: Bool] = [:]

    init(language: BCP47) {
        let checker = NSSpellChecker.shared
        let base = language.rawValue.split(separator: "-").first.map(String.init) ?? ""
        let short = Locale.LanguageCode(base).identifier(.alpha2) ?? base
        self.language = checker.availableLanguages.first { $0 == short }
            ?? checker.availableLanguages.first { $0.hasPrefix(short + "_") }
    }

    /// Without a dictionary for the language, no word counts as unknown.
    func isKnown(_ word: String) -> Bool {
        guard let language else { return true }
        if let answer = known[word] { return answer }
        let answer = NSSpellChecker.shared.checkSpelling(
            of: word, startingAt: 0, language: language, wrap: false,
            inSpellDocumentWithTag: 0, wordCount: nil
        ).location == NSNotFound
        known[word] = answer
        return answer
    }

    func guesses(for word: String) -> [String] {
        guard let language else { return [] }
        return NSSpellChecker.shared.guesses(
            forWordRange: NSRange(location: 0, length: (word as NSString).length),
            in: word, language: language, inSpellDocumentWithTag: 0
        ) ?? []
    }
}
