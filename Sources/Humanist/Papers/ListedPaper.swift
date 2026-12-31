import Foundation

/// A paper on one of the lists.
struct ListedPaper: Codable, Equatable, Identifiable, Sendable {
    /// Without the version, as in "2612.44245". Nil when the paper is
    /// somewhere other than arXiv; those are shown as links.
    var arxivID: String?
    var title: String
    var authors: [String] = []
    var abstract = ""
    /// What the list says about it.
    var note: String?
    var votes: Int?
    var published: Date?
    var link: URL

    var id: String { arxivID ?? link.absoluteString }

    func matches(_ words: [String]) -> Bool {
        let text = ([title, abstract, note ?? ""] + authors).joined(separator: " ")
        return words.allSatisfy(text.localizedStandardContains)
    }
}

/// The papers of a day or a week.
struct PaperGroup: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var papers: [ListedPaper]
}

enum PaperSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case huggingFace, weekly

    var id: String { rawValue }

    var name: String {
        switch self {
        case .huggingFace: "Hugging Face Papers"
        case .weekly: "AI Papers of the Week"
        }
    }

    var page: URL {
        switch self {
        case .huggingFace: URL(string: "https://huggingface.co/papers")!
        case .weekly: URL(string: "https://github.com/dair-ai/AI-Papers-of-the-Week")!
        }
    }
}

enum ArXivID {
    /// The number in a link or text, without its version.
    static func find(in text: String) -> String? {
        text.range(
            of: #"(?<![\d.])\d{4}\.\d{4,5}(?!\d)"#, options: .regularExpression
        ).map { String(text[$0]) }
    }

    static func page(_ id: String) -> URL { URL(string: "https://arxiv.org/abs/\(id)")! }
}

/// A list that can't be read.
struct PaperError: LocalizedError, Equatable {
    var errorDescription: String?

    init(_ description: String) { errorDescription = description }
}

// MARK: - Hugging Face

/// Hugging Face's Daily Papers, from the address it has for programs.
enum HuggingFacePapers {

    static func address(day: String) -> URL {
        URL(string: "https://huggingface.co/api/daily_papers?date=\(day)&limit=100")!
    }

    private struct Entry: Decodable {
        struct Paper: Decodable {
            struct Author: Decodable { var name: String? }
            var id: String
            var title: String?
            var summary: String?
            var upvotes: Int?
            var authors: [Author]?
            var publishedAt: String?
        }
        var paper: Paper
        var title: String?
        var summary: String?
    }

    /// Ignores an entry that makes no sense, not the whole list.
    private struct Lenient: Decodable {
        var entry: Entry?
        init(from decoder: any Decoder) throws { entry = try? Entry(from: decoder) }
    }

    /// The papers of one day, those with the most votes first.
    static func papers(in data: Data) throws -> [ListedPaper] {
        guard let entries = try? JSONDecoder().decode([Lenient].self, from: data) else {
            throw PaperError("Hugging Face\u{2019}s list isn\u{2019}t in the form Humanist knows.")
        }
        let papers = entries.compactMap(\.entry).compactMap { entry -> ListedPaper? in
            let paper = entry.paper
            guard let title = paper.title ?? entry.title else { return nil }
            let number = ArXivID.find(in: paper.id)
            return ListedPaper(
                arxivID: number, title: title.onOneLine,
                authors: (paper.authors ?? []).compactMap { $0.name?.onOneLine }
                    .filter { !$0.isEmpty },
                abstract: (paper.summary ?? entry.summary ?? "").onOneLine,
                votes: paper.upvotes,
                published: paper.publishedAt.flatMap(PaperDate.date),
                link: number.map(ArXivID.page)
                    ?? PaperSource.huggingFace.page.appendingPathComponent(paper.id)
            )
        }
        if papers.isEmpty, !entries.isEmpty {
            throw PaperError("Hugging Face\u{2019}s list isn\u{2019}t in the form Humanist knows.")
        }
        // Two with as many votes stay in the site's order.
        return papers.enumerated().sorted {
            ($0.element.votes ?? 0, -$0.offset) > ($1.element.votes ?? 0, -$1.offset)
        }.map(\.element)
    }
}

// MARK: - AI Papers of the Week

/// DAIR.AI's weekly ten, from the tables it writes for people to read.
enum WeeklyPapers {

    static func address(year: Int) -> URL {
        URL(string: "https://raw.githubusercontent.com/dair-ai/AI-Papers-of-the-Week/"
            + "main/years/\(year).md")!
    }

    /// The latest weeks, newest first. Papers have the list's short name
    /// for a title until arXiv has been asked.
    static func weeks(in text: String, year: Int, limit: Int) throws -> [PaperGroup] {
        var groups: [PaperGroup] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                if groups.count == limit, groups.last?.papers.isEmpty == false { break }
                let heading = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                guard let open = heading.firstIndex(of: "("),
                      let close = heading.lastIndex(of: ")"), open < close else { continue }
                let week = heading[heading.index(after: open)..<close]
                    .replacingOccurrences(of: " - ", with: " \u{2013} ")
                groups.append(PaperGroup(
                    id: "\(year) \(week)", name: "\(week), \(year)", papers: []
                ))
            } else if line.hasPrefix("|"), !groups.isEmpty, let paper = paper(in: line) {
                groups[groups.count - 1].papers.append(paper)
            }
        }
        groups.removeAll(where: \.papers.isEmpty)
        guard !groups.isEmpty else {
            throw PaperError(
                "The weekly list isn\u{2019}t laid out the way Humanist knows."
            )
        }
        return Array(groups.prefix(limit))
    }

    private static func paper(in row: String) -> ListedPaper? {
        // The text may have a | of its own; the links come last.
        guard let start = row.range(of: "**"),
              let end = row.range(of: "**", range: start.upperBound..<row.endIndex),
              let cell = row.range(of: " | ", options: .backwards), cell.lowerBound > end.upperBound,
              let address = firstMatch(
                  #"\[Paper\]\((\S+?)\)(?=[\s,|]|$)"#, in: String(row[cell.upperBound...])
              ), let link = URL(string: address), link.scheme?.hasPrefix("http") == true
        else { return nil }
        let name = String(row[start.upperBound..<end.lowerBound])
        let note = row[end.upperBound..<cell.lowerBound]
            .replacingOccurrences(
                of: #"\s*<br\s*/?>\s*(?:[●•]\s*)?"#, with: "\n", options: .regularExpression
            )
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(
                of: #"\[([^\]]+)\]\([^)\s]+\)"#, with: "$1", options: .regularExpression
            )
        let number = ArXivID.find(in: address)
        return ListedPaper(
            arxivID: number, title: plain(name),
            note: note.replacingOccurrences(
                of: #"^\s*[-\u2013\u2014:]\s*"#, with: "", options: .regularExpression
            ).trimmingCharacters(in: .whitespacesAndNewlines),
            link: number.map(ArXivID.page) ?? link
        )
    }

    private static func plain(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                  in: text, range: NSRange(text.startIndex..., in: text)
              ), let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}

// MARK: - arXiv's details

/// Titles, authors and abstracts, from arXiv's address for programs.
enum ArXivDetails {

    static func address(ids: [String]) -> URL {
        URL(string: "https://export.arxiv.org/api/query?id_list="
            + ids.joined(separator: ",") + "&max_results=\(ids.count)")!
    }

    static func papers(in data: Data) throws -> [String: ListedPaper] {
        guard let document = try? XMLDocument(data: data),
              document.rootElement()?.localName == "feed" else {
            throw PaperError("arXiv\u{2019}s answer couldn\u{2019}t be read.")
        }
        var out: [String: ListedPaper] = [:]
        for entry in document.rootElement()?.elements(forName: "entry") ?? [] {
            func text(_ name: String, in element: XMLElement? = nil) -> String? {
                (element ?? entry).elements(forName: name).first?.stringValue?.onOneLine
            }
            guard let id = text("id").flatMap(ArXivID.find(in:)), let title = text("title")
            else { continue }
            out[id] = ListedPaper(
                arxivID: id, title: title,
                authors: entry.elements(forName: "author")
                    .compactMap { text("name", in: $0) }.filter { !$0.isEmpty },
                abstract: text("summary") ?? "",
                published: text("published").flatMap(PaperDate.date),
                link: ArXivID.page(id)
            )
        }
        return out
    }
}

enum PaperDate {
    /// From "2026-12-29T00:00:00.000Z" or "2026-12-29T00:00:00Z".
    static func date(_ text: String) -> Date? {
        try? Date.ISO8601FormatStyle().year().month().day().parse(String(text.prefix(10)))
    }

    /// "2026-12-29"
    static func day(_ date: Date, in zone: TimeZone = .gmt) -> String {
        var style = Date.ISO8601FormatStyle(timeZone: zone)
        style = style.year().month().day()
        return date.formatted(style)
    }
}

extension String {
    var onOneLine: String {
        split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
