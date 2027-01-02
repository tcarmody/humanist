import Foundation
import Observation

/// The lists of new papers, kept from one launch to the next.
@MainActor
@Observable
final class PaperLists {

    static let shared = PaperLists()

    struct List: Codable, Equatable, Sendable {
        var groups: [PaperGroup] = []
        var checkedAt: Date?
    }

    private(set) var lists: [PaperSource: List] = [:]
    private(set) var loading: Set<PaperSource> = []
    private(set) var problems: [PaperSource: String] = [:]

    @ObservationIgnored private let file: URL
    @ObservationIgnored private let downloader: PaperDownloader

    /// Hugging Face adds papers up to two weeks after they appear and votes
    /// keep coming in, so each check looks at the week again.
    static let days = 7
    static let weeks = 4
    /// How old a list may be before opening the window checks it again.
    static let freshness: TimeInterval = 3 * 3600

    init(
        file: URL = ReadingStore.shared.directory.appendingPathComponent("PaperLists.json"),
        downloader: PaperDownloader = .shared
    ) {
        self.file = file
        self.downloader = downloader
        if case .value(let saved) = ReadingFile.read([String: List].self, at: file) {
            for (key, list) in saved {
                if let source = PaperSource(rawValue: key) { lists[source] = list }
            }
        }
    }

    func groups(_ source: PaperSource) -> [PaperGroup] { lists[source]?.groups ?? [] }

    /// The numbers of the papers on a list.
    func ids(on source: PaperSource) -> Set<String> {
        Set(groups(source).flatMap(\.papers).compactMap(\.arxivID))
    }

    func checkIfOld(now: Date = Date()) async {
        for source in PaperSource.allCases {
            if let checked = lists[source]?.checkedAt,
               now.timeIntervalSince(checked) < Self.freshness, checked <= now { continue }
            await check(source, now: now)
        }
    }

    func check(_ source: PaperSource, now: Date = Date()) async {
        guard !loading.contains(source) else { return }
        loading.insert(source)
        defer { loading.remove(source) }
        do {
            let groups = switch source {
            case .huggingFace: try await huggingFace(now)
            case .weekly: try await weekly(now)
            }
            problems[source] = groups.problem
            lists[source] = List(groups: groups.groups, checkedAt: now)
            save()
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            problems[source] = error.localizedDescription
        }
    }

    private typealias Found = (groups: [PaperGroup], problem: String?)

    private func huggingFace(_ now: Date) async throws -> Found {
        var groups: [PaperGroup] = []
        for back in 0..<Self.days {
            let date = now.addingTimeInterval(-86400 * Double(back))
            let day = PaperDate.day(date)
            let page = try await downloader.page(at: HuggingFacePapers.address(day: day))
            // A day that hasn't come yet where the site is gives an error.
            if back == 0, page.status != 200 { continue }
            guard page.status == 200 else {
                throw PaperError("Hugging Face answered with error \(page.status).")
            }
            let papers = try HuggingFacePapers.papers(in: page.data)
            guard !papers.isEmpty else { continue }
            var style = Date.FormatStyle(date: .complete, time: .omitted)
            style.timeZone = .gmt
            groups.append(PaperGroup(id: day, name: date.formatted(style), papers: papers))
        }
        return (groups, nil)
    }

    private func weekly(_ now: Date) async throws -> Found {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let year = calendar.component(.year, from: now)
        var groups: [PaperGroup] = []
        // A new year's file starts empty, or isn't there yet.
        for year in [year, year - 1] where groups.count < Self.weeks {
            let page = try await downloader.page(at: WeeklyPapers.address(year: year))
            guard page.status == 200 else { continue }
            let text = String(decoding: page.data, as: UTF8.self)
            do {
                groups += try WeeklyPapers.weeks(
                    in: text, year: year, limit: Self.weeks - groups.count
                )
            } catch where !groups.isEmpty || year == calendar.component(.year, from: now) {
                continue
            }
        }
        guard !groups.isEmpty else {
            throw PaperError("The weekly list couldn\u{2019}t be read.")
        }

        // Only arXiv has the full titles, the authors and the abstracts.
        var known: [String: ListedPaper] = [:]
        for paper in self.groups(.weekly).flatMap(\.papers) where !paper.authors.isEmpty {
            if let id = paper.arxivID { known[id] = paper }
        }
        for paper in self.groups(.huggingFace).flatMap(\.papers) where !paper.authors.isEmpty {
            if let id = paper.arxivID { known[id] = paper }
        }
        let new = Set(groups.flatMap(\.papers).compactMap(\.arxivID))
            .subtracting(known.keys).sorted()
        var problem: String?
        if !new.isEmpty {
            do {
                let data = try await downloader.data(at: ArXivDetails.address(ids: new))
                known.merge(try ArXivDetails.papers(in: data)) { old, _ in old }
            } catch {
                try Task.checkCancellation()
                problem = "Couldn\u{2019}t get titles and authors from arXiv: "
                    + error.localizedDescription
            }
        }
        for group in groups.indices {
            for index in groups[group].papers.indices {
                let paper = groups[group].papers[index]
                guard let id = paper.arxivID, let full = known[id] else { continue }
                groups[group].papers[index].title = full.title
                groups[group].papers[index].authors = full.authors
                groups[group].papers[index].abstract = full.abstract
                groups[group].papers[index].published = full.published
            }
        }
        return (groups, problem)
    }

    private func save() {
        let saved = Dictionary(uniqueKeysWithValues: lists.map { ($0.key.rawValue, $0.value) })
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try ReadingFile.write(saved, to: file)
        } catch {
            NSLog("Humanist: paper lists not saved: %@", error.localizedDescription)
        }
    }
}
