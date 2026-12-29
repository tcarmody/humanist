import Foundation
import SwiftUI
import EPUB
import LibraryIndexing

/// R-Reader. Per-window state for the EPUB reader scene.
///
/// Loads the EPUB into an in-memory `EPUBBook`, walks the spine,
/// surfaces the current chapter as a file URL the reader's
/// embedded WKWebView can load directly. No editor coupling — the
/// reader reads from disk only; "Edit Source…" hands off to the
/// existing editor scene via `openWindow(id:value:)`.
@MainActor
final class ReaderViewModel: ObservableObject {

    enum LoadState: Equatable {
        case loading
        case ready
        case failed(String)
    }

    @Published private(set) var state: LoadState = .loading
    /// In-memory model of the open EPUB. Owns the working
    /// directory's lifecycle (cleaned up on deinit unless ownership
    /// is reassigned — none of the reader's paths do that).
    @Published private(set) var book: EPUBBook?
    /// Parsed table of contents for the sidebar. Built once on
    /// load. Always populated when the book has at least one
    /// readable spine item (the parser falls back to spine
    /// filenames so the sidebar never goes blank).
    @Published private(set) var toc: ReaderTOC = ReaderTOC(entries: [])
    /// Zero-based position in the spine. Drives the chapter URL,
    /// prev/next button enablement, and (in a follow-up) the
    /// reading-position sidecar.
    @Published private(set) var spineIndex: Int = 0
    /// Bumps each time the reader requests a chapter re-load — the
    /// embedded WKWebView observes this through `WebReaderPane` so
    /// font-size changes / future theme changes trigger a refresh
    /// without changing the URL.
    @Published private(set) var reloadTrigger: Int = 0

    /// Pending paragraph-anchor scroll request. Set by
    /// `jumpToParagraph` when a chat citation chip is tapped
    /// with a paragraph index; consumed by `WebReaderPane`'s
    /// coordinator after the chapter's WKWebView finishes
    /// loading, then cleared.
    @Published var pendingScrollAnchor: ScrollAnchor?

    /// Current scroll fraction inside the active chapter
    /// (0.0 = top, 1.0 = bottom). Updated live by
    /// `WebReaderPane`'s JS bridge as the user scrolls.
    /// Persisted to `ReadingPositionStore` on a debounce so the
    /// next reopen restores both the chapter AND the position
    /// within it.
    @Published private(set) var scrollFraction: Double = 0

    /// Pending scroll-fraction request for a chapter load.
    /// Set by `restorePositionIfAvailable` after the user's
    /// saved position is read off disk; consumed by
    /// `WebReaderPane` once the chapter's WKWebView finishes
    /// loading, then cleared. Same nonce-tagged shape as
    /// `pendingScrollAnchor` so identical re-requests still
    /// fire (defensive — restore only happens once per open).
    @Published var pendingScrollFraction: ScrollFractionRequest?

    /// Scroll fraction restore request keyed by spine index +
    /// target fraction. Nonce-tagged for the same reason as
    /// `ScrollAnchor`.
    struct ScrollFractionRequest: Equatable {
        let spineIndex: Int
        let fraction: Double
        let nonce: UUID
    }

    /// In-memory cache of the book's annotations (bookmarks +
    /// highlights + passages). Loaded after the content hash
    /// resolves; mutated by the bookmark / highlight / note
    /// actions; written back to `AnnotationStore` on every
    /// change so a window close mid-edit doesn't lose work.
    @Published private(set) var annotations: [Annotation] = []

    /// Paginated-layout toggle. When on, the WKWebView applies a
    /// CSS `column-width: 100vw` layout to the loaded chapter and
    /// the reader navigates by pages instead of scrolling. Off
    /// (default) keeps the original vertical-scroll behavior.
    /// Persisted globally so a user who prefers paginated mode
    /// gets it on every book open.
    @Published var isPaginated: Bool {
        didSet {
            UserDefaults.standard.set(
                isPaginated, forKey: Self.paginatedKey
            )
            // Reset page state on toggle; the JS bridge re-reports
            // these once it applies / removes the CSS.
            currentPage = 0
            pageCount = 0
        }
    }
    private static let paginatedKey = "humanist.reader.paginated"

    /// Current page in the active chapter (0-based). Updated by
    /// the JS pagination bridge each time the user advances a
    /// page or the chapter re-paginates after a window resize.
    /// Meaningful only in paginated mode.
    @Published private(set) var currentPage: Int = 0
    /// Total pages in the active chapter (paginated mode). 0 means
    /// "not yet measured" (chapter still loading or scroll mode).
    @Published private(set) var pageCount: Int = 0

    /// Set when the editor saves this book while the reader is
    /// open. Drives the "Book changed on disk — Reload" banner
    /// so the user can refresh on their own schedule rather
    /// than getting auto-yanked mid-paragraph.
    @Published var bookChangedOnDisk: Bool = false

    /// Token from the NotificationCenter observer set up in
    /// `init` for `.humanistEPUBSavedFromEditor`. Removed in
    /// deinit so a closed reader doesn't keep a dangling
    /// observer hanging around. `nonisolated(unsafe)` because
    /// the token is opaque (NSObjectProtocol), only touched in
    /// init + deinit, and never races with the main-actor
    /// notification callback — same posture as
    /// `BookChatViewModel.backendChangeObserver`.
    private nonisolated(unsafe) var editorSaveObserver: (any NSObjectProtocol)?
    /// Observer token for `.humanistOpenAtParagraph` — fires when
    /// a library-scope chat citation tap routes through
    /// `OpenRouter.openInReader`. Same lifecycle posture as
    /// `editorSaveObserver`.
    private nonisolated(unsafe) var paragraphJumpObserver: (any NSObjectProtocol)?
    /// Fires when marks or positions arrive from another Mac.
    private nonisolated(unsafe) var syncObserver: (any NSObjectProtocol)?
    /// Pending page-navigation request — caught by `WebReaderPane`
    /// and translated into a JS call. Nonce-tagged so repeat
    /// presses on the same button re-fire instead of being
    /// coalesced as a duplicate value.
    @Published var pageNavRequest: PageNavRequest?

    /// One page-navigation action. `direction` semantics:
    ///   * `.next`: go forward one page, or to the next chapter's
    ///     first page when already on the last page of the
    ///     current chapter.
    ///   * `.previous`: mirror — back one page, or to the
    ///     previous chapter's last page.
    ///   * `.toPage(N)`: absolute jump within the current
    ///     chapter (used by position restore).
    struct PageNavRequest: Equatable {
        let direction: Direction
        let nonce: UUID
        enum Direction: Equatable {
            case next, previous, toPage(Int)
        }
    }

    /// Anchor scroll request keyed by spine index + element id.
    /// Nonce-tagged so two requests to the same anchor still
    /// fire `onChange` in `WebReaderPane` — repeat-clicks on the
    /// same citation chip should re-scroll, not be coalesced.
    struct ScrollAnchor: Equatable {
        let spineIndex: Int
        let elementID: String
        /// Text to mark once the page is there.
        var highlights: [String] = []
        let nonce: UUID
    }

    let epubURL: URL
    /// SHA-256 of the EPUB file. Populated asynchronously after
    /// `load()` finishes so the reader open isn't gated on
    /// hashing a 50 MB book. Used to key the
    /// `ReadingPositionStore` sidecar so positions survive
    /// file moves and multi-machine syncs.
    @Published private(set) var contentHash: String?

    /// Stable storage key for this book's annotations. Derived from the
    /// EPUB's package identifier when present (so marks survive the
    /// content-hash churn of editor saves / re-OCR), else the content
    /// hash. Resolved alongside `contentHash` in
    /// `restorePositionIfAvailable`; `nil` until then. See
    /// `AnnotationKey`.
    private var annotationStoreKey: String?

    /// Chat-sidebar visibility. Off by default — Cloud-mode chat
    /// costs API tokens per question, and the reader's posture is
    /// distraction-light; opt-in via the toolbar button (⌥⌘C). The
    /// toggle persists across windows via `@AppStorage`-style
    /// UserDefaults so the user's preference sticks.
    @Published var showChatPane: Bool {
        didSet {
            UserDefaults.standard.set(showChatPane, forKey: Self.chatPaneKey)
            if showChatPane { ensureChatViewModel() }
        }
    }

    /// Per-book chat session. Lazy: only allocated when the chat
    /// pane is first revealed, so opening a book to read stays
    /// cheap (no embedding-index build kicked off for users who
    /// only ever scroll).
    @Published private(set) var chatViewModel: BookChatViewModel?

    // MARK: Back and find

    /// Why the reading position changed.
    enum MoveCause {
        /// Scrolling or turning a page.
        case user
        /// A link, a mark, a citation.
        case jump
        /// Finding text. Isn't kept as the place to reopen the book at.
        case find
    }

    struct Place: Equatable {
        let spineIndex: Int
        let fraction: Double
    }

    /// Places the user jumped away from, latest last.
    @Published private(set) var placesBefore: [Place] = []

    struct FindRequest: Equatable {
        enum Target: Equatable {
            /// The nth match in the chapter.
            case match(Int)
            /// The first match at or after a fraction of the chapter.
            case from(Double)
            /// Mark the matches without going to one.
            case marksOnly
        }
        /// Folded text; empty takes the marks away.
        let needle: String
        let spineIndex: Int
        let target: Target
        let nonce: UUID
    }

    struct FindResults: Equatable {
        let needle: String
        /// Matches in each chapter.
        let counts: [Int]
        var current: Match?

        struct Match: Equatable {
            let spineIndex: Int
            let index: Int
        }

        var total: Int { counts.reduce(0, +) }
        /// Counted from 1 through the book.
        var currentNumber: Int? {
            current.map { counts[..<$0.spineIndex].reduce(0, +) + $0.index + 1 }
        }
    }

    @Published private(set) var findRequest: FindRequest?
    @Published private(set) var findResults: FindResults?
    @Published private(set) var isFinding = false
    private var finding: Task<Void, Never>?
    private var finder: Task<BookFinder, Never>?
    /// Where the user was when they started to find.
    private var findStart: Place?
    private var findHasMoved = false

    private static let chatPaneKey = "humanist.reader.showChatPane"

    static func defaultShowChatPane() -> Bool {
        if let v = UserDefaults.standard.object(forKey: chatPaneKey) as? Bool {
            return v
        }
        return false
    }

    init(epubURL: URL) {
        self.epubURL = epubURL
        self.showChatPane = Self.defaultShowChatPane()
        self.isPaginated = UserDefaults.standard
            .bool(forKey: Self.paginatedKey)
        // Listen for editor saves on this same URL. The
        // notification's userInfo carries the saved URL; we
        // only flip the banner flag when it matches ours.
        // Canonical-path compare to handle the /var ↔ /private/var
        // symlink quirk that bites cross-process URL comparisons.
        let watchedURL = epubURL.canonicalForFile
        self.editorSaveObserver = NotificationCenter.default
            .addObserver(
                forName: .humanistEPUBSavedFromEditor,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let self else { return }
                guard let saved = notification.userInfo?["url"] as? URL
                else { return }
                if saved.canonicalForFile == watchedURL {
                    Task { @MainActor in
                        self.bookChangedOnDisk = true
                    }
                }
            }
        // Citation-tap hand-off observer. When a chat citation
        // routes through OpenRouter.openInReader, the matching
        // reader window's VM either jumps immediately (book
        // already loaded) or leaves the request for load() to
        // take.
        self.paragraphJumpObserver = NotificationCenter.default
            .addObserver(
                forName: .humanistOpenAtParagraph,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let self else { return }
                guard let target = notification.userInfo?["url"] as? URL,
                      target.canonicalForFile == watchedURL
                else { return }
                Task { @MainActor in
                    // Still loading: load() takes the jump itself.
                    guard self.book != nil,
                          let jump = OpenRouter.takeJump(for: watchedURL)
                    else { return }
                    self.jumpToParagraph(jump)
                }
            }
        self.syncObserver = NotificationCenter.default.addObserver(
            forName: .humanistReadingDataSynced, object: nil, queue: .main
        ) { [weak self] notification in
            guard let keys = notification.userInfo?["keys"] as? Set<String>
            else { return }
            MainActor.assumeIsolated { self?.takeSyncedData(keys) }
        }
        Task { await load() }
    }

    deinit {
        if let observer = editorSaveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = paragraphJumpObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = syncObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        scrollPersistTask?.cancel()
        finding?.cancel()
    }

    /// Reload the EPUB from disk after the editor saved over
    /// it. Re-opens via `EPUBBook.open` (which re-unzips the
    /// freshly-written file), refreshes the TOC + annotations,
    /// keeps the current spineIndex when valid, clears the
    /// stale-on-disk banner. Reading position within the
    /// chapter is preserved through the live `scrollFraction`.
    func reloadFromDisk() async {
        let url = epubURL
        let previousSpineIndex = spineIndex
        do {
            let opened = try await Task.detached(priority: .userInitiated) {
                try EPUBBook.open(epubURL: url)
            }.value
            self.book = opened
            self.toc = ReaderTOC.build(from: opened)
            // Preserve the user's chapter when the new spine
            // still has it; otherwise clamp to the new spine
            // length.
            if !opened.spine.isEmpty {
                self.spineIndex = max(
                    0, min(previousSpineIndex, opened.spine.count - 1)
                )
            } else {
                self.spineIndex = 0
            }
            self.reloadTrigger += 1
            self.pendingScrollAnchor = nil
            self.pendingScrollFraction = ScrollFractionRequest(
                spineIndex: spineIndex, fraction: scrollFraction, nonce: UUID()
            )
            self.bookChangedOnDisk = false
            self.finder = nil
            if let query = lastQuery { find(query) }
            // Re-pull annotations under the stable key. The editor's
            // save changes the content hash but not the book identity,
            // so the marks key is unaffected; a sync conflict could
            // still rewrite the sidecar, hence the refresh.
            if let key = self.annotationStoreKey {
                self.annotations = AnnotationStore.load(
                    forContentHash: key
                ).annotations
            }
        } catch {
            // Leave the banner up so the user knows the reload
            // didn't take. A re-open from the Library row is
            // the recovery path.
            NSLog(
                "Humanist: reader reload-from-disk failed: %@",
                error.localizedDescription
            )
        }
    }

    // MARK: - Pagination

    /// Advance the WKWebView's pagination by one page, or roll
    /// over to the next chapter's first page when already on
    /// the last page. Bumps the nonce so consecutive ⌘→ /
    /// space presses each fire individually instead of being
    /// coalesced. Caller (WebReaderPane / ReaderView) gates on
    /// `isPaginated` before invoking.
    func nextPage() {
        // Roll over at the last page — `pageCount` of 0 means
        // "not measured yet," in which case we let the JS
        // bridge handle the no-op via clamp.
        if pageCount > 0 && currentPage >= pageCount - 1 {
            if canGoNext { nextChapter() }
            return
        }
        pageNavRequest = PageNavRequest(direction: .next, nonce: UUID())
    }

    func previousPage() {
        if currentPage <= 0 {
            if canGoPrevious {
                // Going back into the previous chapter: queue a
                // "jump to last page once measured" request via
                // a pending-page flag the JS bridge consumes on
                // didFinish. For v1 just open at chapter top —
                // the user can press ← again to keep paging.
                previousChapter()
            }
            return
        }
        pageNavRequest = PageNavRequest(
            direction: .previous, nonce: UUID()
        )
    }

    /// JS-bridge callback when the chapter's pagination
    /// measures or re-measures (initial load, window resize).
    /// Updates the published `currentPage` + `pageCount` so the
    /// toolbar's "page X of Y" indicator stays accurate.
    func didReportPagination(currentPage: Int, pageCount: Int) {
        self.currentPage = max(0, currentPage)
        self.pageCount = max(0, pageCount)
    }

    /// Open + parse the EPUB. Failure surfaces in `state.failed`;
    /// the reader view renders an error placeholder.
    func load() async {
        let url = epubURL
        do {
            let opened = try await Task.detached(priority: .userInitiated) {
                try EPUBBook.open(epubURL: url)
            }.value
            self.book = opened
            self.toc = ReaderTOC.build(from: opened)
            self.spineIndex = 0
            self.state = .ready
            // Pre-warm the chat VM regardless of `showChatPane`
            // so its background embedding-index build runs in
            // parallel with the user reading. By the time they
            // ⌥⌘C to ask a question, the index is ready and
            // the first send doesn't pay the 10–60s cold-start
            // delay. The transcript / BM25 / entity-index init
            // is cheap; the embedding build is what we're
            // pre-warming.
            ensureChatViewModel()
            // Citation-tap hand-off: when a chat citation or search
            // result opened this window, its jump has been waiting
            // for `book` to be non-nil. Taking it removes it, so a
            // later restore can't replay it.
            if let jump = OpenRouter.takeJump(for: epubURL) {
                jumpToParagraph(jump)
                placesBefore = []
            }
            // Loads the marks too. After a jump the position is left
            // alone, because `userHasNavigated` is set.
            await restorePositionIfAvailable()
        } catch {
            self.state = .failed(error.localizedDescription)
        }
    }

    /// Compute the content hash off the main actor, look up the
    /// saved position, and jump to its spine index. No-op when
    /// no position is stored yet (first open of this book).
    /// `userHasNavigated` guards against racing the user — if
    /// they clicked a TOC entry between book-open and hash-
    /// done, don't yank them away from their click.
    private var userHasNavigated: Bool = false

    private func restorePositionIfAvailable() async {
        let url = epubURL
        let hash = await Task.detached(priority: .utility) {
            return try? ContentHash.sha256(of: url)
        }.value
        guard let hash else {
            // Nowhere to keep marks without knowing the book.
            hashFailed = true
            if !annotations.isEmpty { marksNotSaved = true }
            return
        }
        self.contentHash = hash
        // Stamp the hash + package identifier onto the library row so
        // the Library window's reading-progress column can resolve this
        // book's saved position without re-hashing or opening the EPUB.
        // No-op when the book isn't in the catalog.
        OpenRouter.library?.recordEPUBContentHash(
            hash, bookID: self.book?.metadata.bookID, forEPUB: url
        )
        // Resolve the stable annotation key (book identity, not file
        // bytes) and load marks under it. One-time migration: a book
        // whose marks still live under the legacy content-hash key gets
        // them adopted into the stable key on first open, so an editor
        // save no longer orphans them.
        let key = AnnotationKey.resolve(
            bookID: self.book?.metadata.bookID, contentHash: hash
        )
        // Marks and position from the user's other Macs, if shared.
        await ReadingSync.shared.syncBeforeOpening([key, hash])
        ReadingStore.shared.adopt(from: hash, into: key)
        self.annotationStoreKey = key
        // Marks made while the book was still being identified.
        let early = annotations
        self.annotations = AnnotationStore.load(forContentHash: key).annotations
        early.forEach(add)
        if !annotations.isEmpty {
            // The first chapter may be on screen already, without them.
            repaintMarks()
        }
        ReadingSync.shared.changed(key)
        restorePosition()
    }

    /// Where `restorePosition` left the reader, to tell whether the user
    /// has moved since.
    private var restoredFraction: Double = 0

    private func restorePosition() {
        guard !userHasNavigated, let key = annotationStoreKey, let book,
              var saved = ReadingPositionStore.load(forContentHash: key)
        else { return }
        // This Mac's copy of the book may be shorter than the one the
        // position was saved in.
        saved.spineIndex = max(0, min(saved.spineIndex, book.spine.count - 1))
        restoredFraction = saved.scrollFraction
        // Jump to the saved spine index unless we're already
        // there (chapter 0). Either way, queue a scroll-
        // fraction request so the WebReaderPane scrolls to the
        // saved sub-chapter offset on load — fully restores
        // "where I was reading," not just which chapter.
        if saved.spineIndex != spineIndex {
            spineIndex = saved.spineIndex
            reloadTrigger += 1
        }
        // Skip the scroll-restore step when the saved fraction
        // is at or near the top — no point in firing a
        // scrollTo(0) and reset the chapter's natural starting
        // viewport.
        if saved.scrollFraction > 0.01 {
            pendingScrollFraction = ScrollFractionRequest(
                spineIndex: saved.spineIndex,
                fraction: saved.scrollFraction,
                nonce: UUID()
            )
        }
        // Seed the live fraction so a subsequent navigation-
        // triggered persist doesn't write 0 before the JS
        // bridge has reported the restored position.
        scrollFraction = saved.scrollFraction
    }

    /// Set when the marks on the page on screen have to be painted again:
    /// they were loaded, changed, or arrived from another Mac. `removed`
    /// are marks to take away.
    @Published private(set) var markRepaint: MarkRepaint?

    struct MarkRepaint: Equatable {
        let removed: [UUID]
        let nonce: UUID
    }

    private func repaintMarks(removed: [UUID] = []) {
        markRepaint = MarkRepaint(removed: removed, nonce: UUID())
    }

    /// Show what has arrived from another Mac.
    private func takeSyncedData(_ keys: Set<String>) {
        guard let key = annotationStoreKey, keys.contains(key) else { return }
        let before = annotations
        annotations = AnnotationStore.load(forContentHash: key).annotations
        if annotations != before {
            let left = Set(annotations.map(\.id))
            repaintMarks(removed: before.map(\.id).filter { !left.contains($0) })
        }
        // Don't pull the page away from someone who is reading.
        if abs(scrollFraction - restoredFraction) < 0.01 { restorePosition() }
    }

    /// Persist the current position to the store. Called from
    /// every spine-changing path (`previousChapter`,
    /// `nextChapter`, `jump`) and from the scroll-update path
    /// (debounced). Writes are cheap (one tiny JSON file).
    private func persistCurrentPosition() {
        guard let key = annotationStoreKey else { return }
        let position = ReadingPosition(
            contentHash: key,
            spineIndex: spineIndex,
            scrollFraction: scrollFraction,
            updatedAt: Date()
        )
        // Hop off the main actor — disk I/O shouldn't block the
        // chapter-change repaint, however cheap.
        Task.detached(priority: .utility) {
            ReadingPositionStore.save(position)
        }
    }

    /// Debounce timer for scroll-position writes. The WKWebView
    /// fires scroll events at ~60 Hz; we coalesce into one
    /// disk write per ~750ms of quiet so the SSD isn't being
    /// hammered on every wheel tick.
    private var scrollPersistTask: Task<Void, Never>?

    /// JS-side scroll bridge callback. Called every time the
    /// reader's WKWebView reports a new scroll fraction.
    /// Updates the live `scrollFraction` and schedules a
    /// debounced persistence write.
    func didReportScrollFraction(_ fraction: Double, cause: MoveCause = .user) {
        // Clamp defensively — JS can occasionally report
        // negatives during overscroll and >1 during bouncing.
        let clamped = max(0, min(1, fraction))
        scrollFraction = clamped
        guard cause != .find else { return }
        // A small shift comes from the page settling after it opened.
        if cause == .user, abs(clamped - restoredFraction) > 0.01 {
            userHasNavigated = true
        }
        guard userHasNavigated else { return }
        scrollPersistTask?.cancel()
        scrollPersistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard !Task.isCancelled, let self else { return }
            await MainActor.run {
                self.persistCurrentPosition()
            }
        }
    }

    // MARK: - Spine navigation

    /// Absolute URL on disk of the currently-selected spine chapter,
    /// or nil when the book isn't ready / the spine is empty.
    var currentChapterURL: URL? {
        guard let book, !book.spine.isEmpty,
              spineIndex >= 0, spineIndex < book.spine.count
        else { return nil }
        let resourceID = book.spine[spineIndex]
        guard let resource = book.resourcesByID[resourceID] else { return nil }
        return book.absoluteURL(for: resource)
    }

    /// Human-readable title of the current chapter for the toolbar.
    /// Prefers the TOC's title when the current spine index has
    /// one; falls back to the filename stem otherwise.
    var currentChapterLabel: String {
        if let entry = toc.entries.first(where: { $0.spineIndex == spineIndex }) {
            return entry.title
        }
        guard let book, !book.spine.isEmpty,
              spineIndex >= 0, spineIndex < book.spine.count
        else { return "" }
        let resourceID = book.spine[spineIndex]
        if let resource = book.resourcesByID[resourceID] {
            return (resource.hrefRelativeToOPF as NSString)
                .lastPathComponent
                .replacingOccurrences(of: ".xhtml", with: "")
                .replacingOccurrences(of: ".html", with: "")
        }
        return "Chapter \(spineIndex + 1)"
    }

    var canGoPrevious: Bool {
        guard let book else { return false }
        return !book.spine.isEmpty && spineIndex > 0
    }

    var canGoNext: Bool {
        guard let book else { return false }
        return !book.spine.isEmpty && spineIndex < book.spine.count - 1
    }

    func previousChapter() {
        guard canGoPrevious else { return }
        userHasNavigated = true
        spineIndex -= 1
        reloadTrigger += 1
        scrollFraction = 0
        pendingScrollAnchor = nil
        pendingScrollFraction = nil
        persistCurrentPosition()
        markFindAfterMoving()
    }

    func nextChapter() {
        guard canGoNext else { return }
        userHasNavigated = true
        spineIndex += 1
        reloadTrigger += 1
        scrollFraction = 0
        pendingScrollAnchor = nil
        pendingScrollFraction = nil
        persistCurrentPosition()
        markFindAfterMoving()
    }

    /// Jump to an arbitrary spine index. Clamped to the valid range
    /// so a stale TOC entry or restored position past the spine end
    /// lands somewhere sensible rather than crashing. Bumps the
    /// reload trigger so the WKWebView re-loads even when the
    /// target is the current chapter (used by "Start of Chapter"
    /// scroll-reset behavior).
    func jump(toSpineIndex idx: Int) {
        guard let book, !book.spine.isEmpty else { return }
        let clamped = max(0, min(idx, book.spine.count - 1))
        userHasNavigated = true
        rememberPlace()
        spineIndex = clamped
        reloadTrigger += 1
        // Clear any pending paragraph anchor — the user is doing
        // a chapter-top jump (TOC click, prev/next), not a
        // citation tap.
        pendingScrollAnchor = nil
        pendingScrollFraction = nil
        // New chapter starts at the top; the JS bridge will
        // confirm via a scroll-event once the page loads.
        scrollFraction = 0
        persistCurrentPosition()
        markFindAfterMoving()
    }

    /// Jump to a specific paragraph in a chapter — used by chat
    /// citation chips that carry a `paragraphIndex`. Loads the
    /// chapter if it isn't already current, then queues a
    /// scroll-to-anchor request that `WebReaderPane`'s coordinator
    /// flushes once the page finishes loading. `paragraphIdx` is
    /// `ParagraphExtractor`'s numbering. Chapters without any
    /// paragraph ids land at the chapter top.
    func jumpToParagraph(chapterIdx: Int, paragraphIdx: Int) {
        jumpToParagraph(OpenRouter.PassageJump(
            chapterIdx: chapterIdx, paragraphIdx: paragraphIdx
        ))
    }

    /// Same, also marking the jump's `highlights` on the page.
    func jumpToParagraph(_ target: OpenRouter.PassageJump) {
        guard let book, !book.spine.isEmpty else { return }
        if let mark = target.mark {
            jump(to: mark)
            return
        }
        let clamped = max(0, min(target.chapterIdx, book.spine.count - 1))
        let xhtml = book.resourcesByID[book.spine[clamped]]?.text
        let anchorID = xhtml.flatMap {
            ParagraphExtractor.anchorID(in: $0, paragraphIdx: target.paragraphIdx)
        }
        if anchorID == nil, target.highlights.isEmpty {
            jump(toSpineIndex: clamped)
        } else {
            // With no id to aim for, the page scrolls to the first
            // highlight instead.
            jumpToAnchor(
                anchorID ?? "", chapterIdx: clamped, highlights: target.highlights
            )
        }
    }

    /// Go to a mark, or to its chapter if it has no anchor.
    func jump(to mark: Annotation) {
        if let anchor = mark.paragraphAnchorId {
            jumpToAnchor(anchor, chapterIdx: mark.chapterIdx)
        } else {
            jump(toSpineIndex: mark.chapterIdx)
        }
    }

    /// Jump to an element id in a chapter, such as an annotation's
    /// stored anchor.
    func jumpToAnchor(
        _ anchorID: String, chapterIdx: Int, highlights: [String] = []
    ) {
        guard let book, !book.spine.isEmpty else { return }
        let clamped = max(0, min(chapterIdx, book.spine.count - 1))
        userHasNavigated = true
        rememberPlace()
        pendingScrollFraction = nil
        if spineIndex != clamped {
            spineIndex = clamped
            scrollFraction = 0
            reloadTrigger += 1
            markFindAfterMoving()
        }
        // Set the pending anchor either way — for same-chapter
        // taps the WKWebView is already loaded and the
        // coordinator flushes immediately; for cross-chapter
        // taps the load-finish handler picks it up.
        pendingScrollAnchor = ScrollAnchor(
            spineIndex: clamped,
            elementID: anchorID,
            highlights: highlights,
            nonce: UUID()
        )
        persistCurrentPosition()
    }

    // MARK: - Back

    var canGoBack: Bool { !placesBefore.isEmpty }

    private func rememberPlace(_ place: Place? = nil) {
        let place = place ?? Place(spineIndex: spineIndex, fraction: scrollFraction)
        guard placesBefore.last != place else { return }
        placesBefore.append(place)
        if placesBefore.count > 50 { placesBefore.removeFirst() }
    }

    /// Return to where the last jump started.
    func goBack() {
        guard let book, !book.spine.isEmpty, let place = placesBefore.popLast()
        else { return }
        userHasNavigated = true
        show(place.spineIndex)
        pendingScrollFraction = ScrollFractionRequest(
            spineIndex: spineIndex, fraction: place.fraction, nonce: UUID()
        )
        scrollFraction = place.fraction
        persistCurrentPosition()
        markFindAfterMoving()
    }

    /// Put a chapter on screen, leaving the place in it to the caller.
    private func show(_ index: Int) {
        guard let book else { return }
        let index = max(0, min(index, book.spine.count - 1))
        pendingScrollAnchor = nil
        pendingScrollFraction = nil
        guard index != spineIndex else { return }
        spineIndex = index
        scrollFraction = 0
        reloadTrigger += 1
    }

    // MARK: - Links

    enum LinkResult: Equatable {
        case opened
        /// For the browser or the mail app.
        case web(URL)
        case unavailable
    }

    /// Go where a link in the book leads.
    func follow(_ url: URL) -> LinkResult {
        if let scheme = url.scheme?.lowercased(),
           ["http", "https", "mailto"].contains(scheme) {
            return .web(url)
        }
        guard url.isFileURL, let book, let resource = book.resource(at: Self.file(of: url)),
              let index = book.spine.firstIndex(of: resource.id)
        else { return .unavailable }
        if let id = url.fragment(percentEncoded: false), !id.isEmpty {
            jumpToAnchor(id, chapterIdx: index)
        } else {
            jump(toSpineIndex: index)
        }
        return .opened
    }

    struct NoteSource: Equatable {
        let xhtml: String
        let elementID: String
    }

    /// Where to look for the note that a link leads to. Notes may be in a
    /// file that isn't one of the chapters.
    func noteSource(for url: URL) -> NoteSource? {
        guard url.isFileURL, let id = url.fragment(percentEncoded: false), !id.isEmpty,
              let xhtml = book?.resource(at: Self.file(of: url))?.text
        else { return nil }
        return NoteSource(xhtml: xhtml, elementID: id)
    }

    private static func file(of url: URL) -> URL {
        URL(fileURLWithPath: url.path(percentEncoded: false))
    }

    // MARK: - Find

    var hasFindMatches: Bool { (findResults?.total ?? 0) > 0 }
    private var lastQuery: String?

    /// Count `query` in the whole book and go to the first match from where
    /// the user was. A new query looks from that same place, so typing more
    /// letters doesn't run ahead.
    func find(_ query: String) {
        finding?.cancel()
        lastQuery = query
        let needle = BookFinder.needle(query)
        guard !needle.isEmpty else {
            isFinding = false
            findResults = nil
            request("", .marksOnly)
            return
        }
        if findStart == nil {
            findStart = Place(spineIndex: spineIndex, fraction: scrollFraction)
        }
        isFinding = true
        finding = Task { [weak self] in
            // More letters may follow.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let finder = await self?.bookFinder() else { return }
            let counts = await Task.detached(priority: .userInitiated) {
                finder.counts(of: needle)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.isFinding = false
            self.findResults = FindResults(needle: needle, counts: counts)
            self.goToFirstMatch()
        }
    }

    func findNext() { step(forward: true) }
    func findPrevious() { step(forward: false) }

    func endFind() {
        finding?.cancel()
        isFinding = false
        findResults = nil
        findStart = nil
        findHasMoved = false
        lastQuery = nil
        request("", .marksOnly)
    }

    /// The page has shown a match, or found none after the place given.
    func didShowFind(_ nonce: UUID, match index: Int?) {
        guard let findRequest, findRequest.nonce == nonce, findResults != nil else { return }
        let chapter = findRequest.spineIndex
        if let index {
            findResults?.current = .init(
                spineIndex: chapter,
                index: min(index, max(0, (findResults?.counts[chapter] ?? 1) - 1))
            )
        } else if case .from = findRequest.target {
            goToChapterWithMatches(after: chapter, forward: true)
        }
    }

    private func bookFinder() async -> BookFinder? {
        if finder == nil {
            guard let book else { return nil }
            let texts = book.spine.map { book.resourcesByID[$0]?.text }
            finder = Task.detached(priority: .userInitiated) { BookFinder(chapters: texts) }
        }
        return await finder?.value
    }

    private func goToFirstMatch() {
        guard let found = findResults, let start = findStart else { return }
        if found.total == 0 {
            request("", .marksOnly)
        } else if found.counts.indices.contains(start.spineIndex),
                  found.counts[start.spineIndex] > 0 {
            goToMatch(in: start.spineIndex, .from(start.fraction))
        } else {
            goToChapterWithMatches(after: start.spineIndex, forward: true)
        }
    }

    private func step(forward: Bool) {
        guard let found = findResults, found.total > 0 else { return }
        guard let current = found.current else {
            goToFirstMatch()
            return
        }
        let next = current.index + (forward ? 1 : -1)
        if (0..<found.counts[current.spineIndex]).contains(next) {
            goToMatch(in: current.spineIndex, .match(next))
        } else {
            goToChapterWithMatches(after: current.spineIndex, forward: forward)
        }
    }

    /// Goes round at the end of the book, back to the same chapter if no
    /// other has a match.
    private func goToChapterWithMatches(after chapter: Int, forward: Bool) {
        guard let counts = findResults?.counts, !counts.isEmpty else { return }
        for step in 1...counts.count {
            let index = (chapter + (forward ? step : -step) + counts.count * 2) % counts.count
            if counts[index] > 0 {
                goToMatch(in: index, .match(forward ? 0 : counts[index] - 1))
                return
            }
        }
    }

    private func goToMatch(in chapter: Int, _ target: FindRequest.Target) {
        guard let needle = findResults?.needle else { return }
        if !findHasMoved, let findStart {
            findHasMoved = true
            rememberPlace(findStart)
        }
        userHasNavigated = true
        show(chapter)
        request(needle, target)
    }

    private func request(_ needle: String, _ target: FindRequest.Target) {
        findRequest = FindRequest(
            needle: needle, spineIndex: spineIndex, target: target, nonce: UUID()
        )
    }

    /// The user went somewhere else while the find bar is open: mark the
    /// matches there and go on from there.
    private func markFindAfterMoving() {
        guard let found = findResults else { return }
        findResults?.current = nil
        findStart = Place(spineIndex: spineIndex, fraction: scrollFraction)
        findHasMoved = false
        request(found.needle, .marksOnly)
    }

    /// Window title shown in the toolbar / titlebar.
    var displayTitle: String {
        book?.displayTitle ?? epubURL.deletingPathExtension().lastPathComponent
    }

    // MARK: - Annotations

    /// Add a bookmark at the given paragraph anchor.
    /// `paragraphAnchorId` carries the `hu-p-N-M` id from the
    /// reader pane's JS capture; nil → bookmark the chapter
    /// itself (third-party EPUBs without anchors). Persists
    /// immediately + updates the in-memory list.
    func addBookmark(
        chapterIdx: Int, paragraphAnchorId: String?
    ) {
        let bookmark = Annotation(
            chapterIdx: chapterIdx,
            paragraphAnchorId: paragraphAnchorId,
            kind: .bookmark
        )
        add(bookmark)
    }

    /// Set when a mark couldn't be saved, to tell the user.
    @Published var marksNotSaved = false
    private var hashFailed = false

    private func add(_ mark: Annotation) {
        store({ AnnotationStore.add(mark, forContentHash: $0) }, orKeep: annotations + [mark])
    }

    /// Save a change to the marks. Until the book has been identified, or
    /// if saving fails, the change is only kept in this window: `kept`.
    /// `restorePositionIfAvailable` saves the early ones.
    private func store(
        _ change: (_ key: String) -> [Annotation]?, orKeep kept: [Annotation]
    ) {
        guard let key = annotationStoreKey else {
            annotations = kept
            if hashFailed { marksNotSaved = true }
            return
        }
        if let saved = change(key) {
            annotations = saved
        } else {
            annotations = kept
            marksNotSaved = true
        }
    }

    /// Add a highlight at the given selection. Used by Phase D
    /// (highlight gesture). `selectedText` is the verbatim
    /// selection; `selectionRange` is the character-offset
    /// fallback for restore when the text gets edited away.
    /// The caller may pass a pre-minted `id` when it has
    /// already used that id elsewhere (the highlight gesture
    /// mints the id up front so the JS-wrapped span and the
    /// persisted Annotation share it for later delete-by-id);
    /// otherwise one is generated.
    @discardableResult
    func addHighlight(
        id: UUID = UUID(),
        chapterIdx: Int,
        paragraphAnchorId: String?,
        selectedText: String,
        selectionRange: Annotation.TextRange?,
        paragraphFingerprint: String? = nil,
        color: HighlightColor = .yellow
    ) -> Annotation? {
        let highlight = Annotation(
            id: id,
            chapterIdx: chapterIdx,
            paragraphAnchorId: paragraphAnchorId,
            selectedText: selectedText,
            selectionRange: selectionRange,
            paragraphFingerprint: paragraphFingerprint,
            kind: .highlight,
            color: color
        )
        add(highlight)
        return highlight
    }

    /// Edit the note on an existing annotation. Setting a
    /// non-empty note on a highlight promotes it to `.passage`;
    /// clearing the note on a passage demotes back to
    /// `.highlight`. Bookmarks can also carry notes but stay
    /// `.bookmark` kind (their distinction is the anchor-only
    /// shape, not the note presence).
    /// `shown` is the annotation as it was when the user began editing:
    /// another Mac may have changed or deleted it since.
    func updateNote(on shown: Annotation, note: String?) {
        var changed = shown.withNote(note ?? "")
        guard changed.note != shown.note else { return }
        changed.updatedAt = Date()
        save(changed, shown: shown)
    }

    func setColor(_ color: HighlightColor, on shown: Annotation) {
        guard shown.shownColor != color else { return }
        var changed = shown
        changed.color = color
        changed.updatedAt = Date()
        save(changed, shown: shown)
    }

    private func save(_ changed: Annotation, shown: Annotation) {
        store(
            { AnnotationStore.update(changed, shown: shown, forContentHash: $0) },
            orKeep: annotations.map { $0.id == changed.id ? changed : $0 }
        )
        repaintMarks()
    }

    /// Delete a mark, and take its highlight off the page.
    func removeAnnotation(_ shown: Annotation) {
        store(
            { AnnotationStore.remove(id: shown.id, shown: shown, forContentHash: $0) },
            orKeep: annotations.filter { $0.id != shown.id }
        )
        repaintMarks(removed: [shown.id])
    }

    // MARK: - Chat

    /// Build the chat VM on first show. Same pattern as the
    /// editor's `EditorViewModel.ensureChatViewModel`, with one
    /// difference: scope is locked to `.currentBook` and never
    /// flipped. The reader's chat is intentionally focused on the
    /// open book — library-scope chat lives in the Library window
    /// where its full UI (federated index status, exclusion list,
    /// per-collection scoping) makes sense.
    func ensureChatViewModel() {
        guard chatViewModel == nil, let book = book else { return }
        let vm = BookChatViewModel(book: book, epubURL: epubURL)
        // Locked scope — even if a future code path flips this,
        // ReaderChatPaneView doesn't show the scope picker so the
        // user can't toggle it from the reader. Per-book embedding
        // index builds on first send; library federation never
        // engages.
        vm.chatScope = .currentBook
        vm.library = OpenRouter.library
        chatViewModel = vm
    }
}
