import Foundation

/// Whether and how a list's new papers are added by themselves. One Mac does
/// it, and the others get the papers with the shared library.
struct PaperFeed: SharedRecord {
    static let folder = ReadingStore.Folder.paperFeeds

    let source: PaperSource
    /// The Mac that adds the papers, by `ReadingSync.thisMac()`. Nil while
    /// nothing is added.
    var mac: String?
    var macName: String?
    /// At most this many of each day or week.
    var count: Int
    /// Only papers with one of these words or phrases; any paper if empty.
    var words: [String] = []
    /// Papers that were added, or passed over when the feed was switched on.
    /// One that the user removes from the library doesn't come back.
    var handled: [String] = []
    var checkedAt: Date?
    /// Sooner than usual, because something is left to do.
    var retryAt: Date?
    var updatedAt = Date()

    var key: String { source.rawValue }

    init(source: PaperSource) {
        self.source = source
        count = switch source {
        case .huggingFace: 5
        // The list has ten a week.
        case .weekly: 20
        }
    }

    /// More than both lists hold at a time.
    static let remembered = 1000
    /// At most this many at once, for the sake of arXiv and of the reader.
    static let most = 20
    static let pause: TimeInterval = 12 * 3600

    func isDue(at now: Date) -> Bool {
        guard let checkedAt, checkedAt <= now else { return true }
        return now >= retryAt ?? checkedAt.addingTimeInterval(Self.pause)
    }

    /// The papers to add now, of lists with the newest day or week first.
    func picks(from groups: [PaperGroup], inLibrary: Set<String>, now: Date) -> [ListedPaper] {
        let handled = Set(handled)
        var out: [ListedPaper] = []
        for group in settled(groups, now: now) {
            let papers = group.papers.filter { $0.arxivID != nil }
            let known = papers.count { handled.contains($0.arxivID!) || inLibrary.contains($0.arxivID!) }
            // Votes change, and then others lead. That doesn't make more of
            // them than was asked for.
            let wanted = papers.filter(isWanted).filter { paper in
                !handled.contains(paper.arxivID!) && !inLibrary.contains(paper.arxivID!)
                    && !out.contains { $0.arxivID == paper.arxivID }
            }
            out += wanted.prefix(max(0, count - known))
        }
        return Array(out.prefix(Self.most))
    }

    /// Switching on starts with the newest day or week, and not with all
    /// that the list still has.
    mutating func begin(with groups: [PaperGroup], now: Date) {
        let newest = Set(settled(groups, now: now).first?.papers.compactMap(\.arxivID) ?? [])
        let settledIDs = settled(groups, now: now).dropFirst().flatMap(\.papers).compactMap(\.arxivID)
        remember(settledIDs.filter { !newest.contains($0) })
    }

    mutating func remember(_ ids: [String]) {
        let known = Set(handled)
        handled += ids.filter { !known.contains($0) }
        handled.removeFirst(max(0, handled.count - Self.remembered))
    }

    /// Hugging Face's papers of a day once it is over, when most of its
    /// votes are in.
    private func settled(_ groups: [PaperGroup], now: Date) -> [PaperGroup] {
        guard source == .huggingFace else { return groups }
        let today = PaperDate.day(now)
        return groups.filter { $0.id < today }
    }

    /// arXiv's title and authors are needed, and may not have come yet.
    private func isWanted(_ paper: ListedPaper) -> Bool {
        !paper.authors.isEmpty && (words.isEmpty || words.contains { paper.matches([$0]) })
    }

    /// "agents, world models" as two.
    static func words(in text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
