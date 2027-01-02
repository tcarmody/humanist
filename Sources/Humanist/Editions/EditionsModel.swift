import Foundation
import LibraryIndexing
import Observation
import WebKit

/// Two books beside each other.
@MainActor
@Observable
final class EditionsModel: NSObject {

    enum Side: String {
        case left = "l", right = "r"
        var other: Side { self == .left ? .right : .left }
    }

    struct Spot: Equatable {
        let side: Side
        let at: Int
    }

    struct Books: Sendable {
        let left: EditionText
        let right: EditionText
        var rows: [EditionMatcher.Row] = []
        /// What the user matched, the latest first.
        var points: [EditionMatcher.Point] = []
        var leftTexts: [String] { left.paragraphs.map(\.text) }
        var rightTexts: [String] { right.paragraphs.map(\.text) }

        /// False if so little matches that they are hardly one work.
        var isOneWork = true

        /// The part of either book, from 0 to 1, that has a sure match of
        /// about its own length. Different books share under a fiftieth, and
        /// a novel and its translation nineteen twentieths.
        func overlap() -> Double {
            func size(_ text: EditionText, _ range: Range<Int>) -> Int {
                text.paragraphs[range].reduce(0) { $0 + $1.text.count }
            }
            var both = (left: 0, right: 0)
            for row in rows where row.isSure && row.isPair {
                let l = size(left, row.left), r = size(right, row.right)
                guard max(l, r) < 2 * min(l, r) + 40 else { continue }
                both.left += l
                both.right += r
            }
            return max(
                Double(both.left) / Double(max(1, size(left, left.paragraphs.indices))),
                Double(both.right) / Double(max(1, size(right, right.paragraphs.indices)))
            )
        }

        func row(of spot: Spot) -> EditionMatcher.Row? {
            rows.first { (spot.side == .left ? $0.left : $0.right).contains(spot.at) }
        }
    }

    let left: LibraryEntry
    let right: LibraryEntry
    private(set) var books: Books?
    private(set) var failure: String?
    private(set) var isMatching = false
    private(set) var selected: Spot?
    /// The user is choosing what belongs with the selected paragraph.
    private(set) var isPicking = false
    private(set) var notice: String?
    /// The entry of the left book's contents that is on screen.
    private(set) var part: Int?
    private(set) var contents: [EditionText.Heading] = []

    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private let store: ReadingStore
    @ObservationIgnored private let changed: (String) -> Void
    @ObservationIgnored private var tops: [Side: Int] = [:]
    @ObservationIgnored private var afterLoading: String?

    init(
        left: LibraryEntry, right: LibraryEntry, store: ReadingStore = .shared,
        changed: @escaping (String) -> Void = { ReadingSync.shared.changed($0) }
    ) {
        self.left = left
        self.right = right
        self.store = store
        self.changed = changed
        let configuration = WKWebViewConfiguration()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        configuration.userContentController.add(Receiver(self), name: "editions")
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
    }

    func entry(_ side: Side) -> LibraryEntry { side == .left ? left : right }

    // MARK: - Reading and matching

    private var pair: EditionPair {
        let new = EditionPair(left.id, right.id)
        return store.record(EditionPair.self, for: new.key) ?? new
    }

    func load() async {
        guard books == nil, failure == nil else { return }
        isMatching = true
        defer { isMatching = false }
        do {
            var books = try await Self.read(left.epubURL, right.epubURL)
            let pair = pair
            books.points = pair.points(left: left.id, books.leftTexts, books.rightTexts)
            guard !books.left.paragraphs.isEmpty, !books.right.paragraphs.isEmpty else {
                let empty = books.left.paragraphs.isEmpty ? left : right
                failure = "There is no text to compare in \u{201C}\(empty.title)\u{201D}."
                return
            }
            await match(books)
            // From now on they count as editions, not as copies.
            if self.books?.isOneWork == true, store.record(EditionPair.self, for: pair.key) == nil { save(pair) }
        } catch {
            failure = "One of the books can\u{2019}t be read: \(error.localizedDescription)"
        }
    }

    private func match(_ books: Books) async {
        isMatching = true
        defer { isMatching = false }
        let (matched, page) = await Self.match(books)
        self.books = matched
        contents = matched.left.contents
        webView.loadHTMLString(page, baseURL: nil)
    }

    @concurrent
    private nonisolated static func read(_ left: URL, _ right: URL) async throws -> Books {
        async let l = EditionText(epubURL: left)
        async let r = EditionText(epubURL: right)
        return try await Books(left: l, right: r)
    }

    @concurrent
    private nonisolated static func match(_ books: Books) async -> (Books, String) {
        var books = books
        books.rows = EditionMatcher.match(books.leftTexts, books.rightTexts, points: books.points)
        books.isOneWork = books.overlap() > 0.2
        return (books, EditionsPage.html(
            left: books.left, right: books.right, rows: books.rows, fixed: Set(books.points)
        ))
    }

    private func save(_ pair: EditionPair) {
        if store.save(pair) { changed(pair.key) }
    }

    // MARK: - What is selected

    var selectedRow: EditionMatcher.Row? { selected.flatMap { books?.row(of: $0) } }

    /// The user's own match that the selection is part of.
    var selectedPoint: EditionMatcher.Point? {
        guard let selected else { return nil }
        return books?.points.first {
            selected.at == (selected.side == .left ? $0.left : $0.right)
        } ?? selectedRow.flatMap { row in
            books?.points.first { row.left.contains($0.left) && row.right.contains($0.right) }
        }
    }

    func select(_ spot: Spot?) {
        selected = spot
        isPicking = false
        run("editions.pick('')")
        guard let spot, let row = books?.row(of: spot) else {
            run("editions.select()")
            return
        }
        let partners = (spot.side == .left ? row.right : row.left).map(String.init).joined(separator: ",")
        run("editions.select('\(spot.side.rawValue)', \(spot.at), [\(partners)])")
    }

    /// Scrolls to a paragraph and selects nothing.
    func show(_ spot: Spot) { run("editions.show('\(spot.side.rawValue)\(spot.at)')") }

    /// Where to open a book for reading: at the selection, or what is at the
    /// top of the window.
    func place(in side: Side) -> EditionText.Paragraph? {
        guard let books else { return nil }
        var at = tops[side] ?? 0
        if let selected {
            if selected.side == side {
                at = selected.at
            } else if let row = selectedRow, let first = (side == .left ? row.left : row.right).first {
                at = first
            }
        }
        let paragraphs = (side == .left ? books.left : books.right).paragraphs
        return paragraphs.indices.contains(at) ? paragraphs[at] : nil
    }

    // MARK: - Matching by hand

    func startPicking() {
        guard let selected else { return }
        isPicking = true
        run("editions.pick('\(selected.side.other.rawValue)')")
    }

    func stopPicking() {
        isPicking = false
        run("editions.pick('')")
    }

    /// Says that the selected paragraph belongs with this one, and matches
    /// the others around them again.
    func join(_ spot: Spot, top: Double? = nil) async {
        guard let selected, let books, spot.side != selected.side else { return }
        let point = selected.side == .left
            ? EditionMatcher.Point(left: selected.at, right: spot.at)
            : EditionMatcher.Point(left: spot.at, right: selected.at)
        // Earlier ones that it crosses, or that are about the same
        // paragraph, no longer hold.
        let kept = books.points.filter {
            ($0.left < point.left && $0.right < point.right) || ($0.left > point.left && $0.right > point.right)
        }
        await rematch([point] + kept, around: spot, top: top)
    }

    func removeMatch() async {
        guard let selected, let books, let point = selectedPoint else { return }
        await rematch(books.points.filter { $0 != point }, around: selected)
    }

    private func rematch(_ points: [EditionMatcher.Point], around spot: Spot, top: Double? = nil) async {
        guard var books else { return }
        isPicking = false
        books.points = points
        var pair = pair
        pair.set(points, left: left.id, books.leftTexts, books.rightTexts)
        save(pair)
        afterLoading = "editions.show('\(spot.side.rawValue)\(spot.at)', \(top ?? 120))"
        selected = spot
        await match(books)
    }

    // MARK: - Copying

    struct Passage {
        let text: String
        let citation: CitationText
    }

    func passages() -> [Passage] {
        guard let books, let row = selectedRow else { return [] }
        return [(Side.left, books.left, row.left), (.right, books.right, row.right)].compactMap { side, text, range in
            guard !range.isEmpty else { return nil }
            let entry = entry(side)
            let reference = text.book.reference?.corrected(title: entry.title, author: entry.author)
                ?? BookReference(title: entry.title, author: entry.author)
            return Passage(
                text: text.paragraphs[range].map(\.text).joined(separator: "\n"),
                citation: CitationStyle.current.cite(reference, at: text.place(of: range))
            )
        }
    }

    func copyPassages() {
        let passages = passages()
        guard !passages.isEmpty else { return }
        CitationClipboard.copy(passages.map { ($0.text, $0.citation) })
        say(passages.count == 2 ? "Copied both passages with their citations." : "Copied with its citation.")
    }

    func say(_ text: String) {
        notice = text
        Task {
            try? await Task.sleep(for: .seconds(3))
            if notice == text { notice = nil }
        }
    }

    // MARK: - Finding

    func find(_ words: String, backwards: Bool = false) async {
        guard !words.isEmpty else { return }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        let found = try? await webView.find(words, configuration: configuration)
        if found?.matchFound != true { say("\u{201C}\(words)\u{201D} isn\u{2019}t in either book.") }
    }

    // MARK: - The page

    private func run(_ script: String) { webView.evaluateJavaScript(script + "; null") }

    fileprivate func receive(_ body: [String: Any]) {
        guard let side = (body["side"] as? String).flatMap(Side.init(rawValue:)),
              let at = body["at"] as? Int, let books,
              (side == .left ? books.left : books.right).paragraphs.indices.contains(at) else { return }
        let spot = Spot(side: side, at: at)
        switch body["kind"] as? String {
        case "top":
            tops[side] = at
            if side == .left { part = contents.last { $0.paragraph <= at }?.paragraph }
        case "click" where isPicking && selected?.side != side:
            let top = body["top"] as? Double
            Task { await join(spot, top: top) }
        case "click":
            select(selected == spot ? nil : spot)
        default: break
        }
    }

    private final class Receiver: NSObject, WKScriptMessageHandler {
        private weak var model: EditionsModel?
        init(_ model: EditionsModel) { self.model = model }

        func userContentController(
            _ controller: WKUserContentController, didReceive message: WKScriptMessage
        ) {
            if let body = message.body as? [String: Any] { model?.receive(body) }
        }
    }
}

extension EditionsModel: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let afterLoading { run(afterLoading) }
        afterLoading = nil
        if let selected { select(selected) }
    }

    /// Nothing in the page leads anywhere.
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(action.navigationType == .other ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let books else { return }
        Task { await match(books) }
    }
}
