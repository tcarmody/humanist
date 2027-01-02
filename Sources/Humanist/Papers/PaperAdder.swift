import EPUB
import Foundation
import LibraryIndexing
import Observation
import PDFIngest

/// Adds papers to the library, one after the other: arXiv's web version as
/// an EPUB, or the PDF when there is none.
@MainActor
@Observable
final class PaperAdder {

    static let shared = PaperAdder()

    enum State: Equatable {
        case waiting
        case working(String)
        case failed(String)
    }

    private(set) var states: [String: State] = [:]
    /// Papers that library chat can't search by meaning yet, and why.
    private(set) var indexProblem: String?
    private(set) var isIndexing = false

    @ObservationIgnored private var queue: [(paper: ListedPaper, feed: PaperSource?)] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var unindexed: [(id: UUID, file: URL)] = []
    @ObservationIgnored private let downloader: PaperDownloader
    @ObservationIgnored private let shelf: PaperShelf
    /// Where files go; nil for the library's own folders.
    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private let sidecars: EmbeddingsSidecarStore
    @ObservationIgnored private let backend: () async -> BackendResolver.Resolution

    init(
        downloader: PaperDownloader = .shared, shelf: PaperShelf = .shared,
        folder: URL? = nil, sidecars: EmbeddingsSidecarStore = EmbeddingsSidecarStore(),
        backend: @escaping () async -> BackendResolver.Resolution = {
            await BackendResolver.resolveForLibraryIndexing()
        }
    ) {
        self.downloader = downloader
        self.shelf = shelf
        self.folder = folder
        self.sidecars = sidecars
        self.backend = backend
    }

    var isBusy: Bool { worker != nil }

    /// Done when nothing is waiting and the search index is made.
    func finish() async {
        while let worker { await worker.value }
    }

    /// - Parameter feed: The list, when it adds its papers by itself.
    func add(_ papers: [ListedPaper], to library: LibraryStore, from feed: PaperSource? = nil) {
        for paper in papers {
            guard let id = paper.arxivID, shelf.files[id] == nil else { continue }
            switch states[id] {
            case .waiting, .working: continue
            case .failed, nil: break
            }
            states[id] = .waiting
            queue.append((paper, feed))
        }
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task {
            while !queue.isEmpty {
                let (paper, feed) = queue.removeFirst()
                guard let id = paper.arxivID else { continue }
                do {
                    try await addOne(paper, id: id, to: library, from: feed)
                    states[id] = nil
                } catch is CancellationError {
                    states[id] = nil
                } catch {
                    states[id] = .failed(error.localizedDescription)
                }
            }
            worker = nil
            await index()
        }
    }

    /// Takes a paper that is still waiting off the list.
    func cancel(_ id: String) {
        guard states[id] == .waiting else { return }
        queue.removeAll { $0.paper.arxivID == id }
        states[id] = nil
    }

    // MARK: - One paper

    private func addOne(
        _ paper: ListedPaper, id: String, to library: LibraryStore, from feed: PaperSource?
    ) async throws {
        states[id] = .working("Downloading…")
        let address = URL(string: "https://arxiv.org/html/\(id)")!
        let page = try await downloader.page(at: address)
        var converted: PaperPageConverter.Paper?
        switch page.status {
        case 200:
            states[id] = .working("Converting…")
            converted = try await PaperPageConverter.paper(
                from: String(decoding: page.data, as: UTF8.self), at: page.url, listed: paper
            )
        case 404: break
        default: throw PaperError("arXiv answered with error \(page.status).")
        }
        let bookID = if let converted {
            try await addEPUB(converted, paper, id: id, to: library)
        } else {
            try await addPDF(paper, id: id, to: library)
        }
        shelf.add(PaperRecord(
            bookID: bookID, arxivID: id, title: paper.title, authors: paper.authors,
            abstract: paper.abstract, published: paper.published, feed: feed
        ))
    }

    private func addEPUB(
        _ converted: PaperPageConverter.Paper, _ paper: ListedPaper, id: String,
        to library: LibraryStore
    ) async throws -> UUID {
        var images: [PaperEPUBWriter.Image] = []
        for (number, image) in converted.images.enumerated() {
            states[id] = .working("Downloading picture \(number + 1) of \(converted.images.count)…")
            guard let url = URL(string: image.url) else { continue }
            do {
                let data = url.scheme == "data"
                    ? try Data(contentsOf: url)
                    : try await downloader.data(at: url, isPicture: true)
                images.append(.init(name: image.name, data: data))
            } catch let error as URLError {
                // Without a connection the paper can wait. One picture
                // that is gone shouldn't hold it back.
                throw error
            } catch {
                try Task.checkCancellation()
                NSLog("Humanist: %@: %@", image.url, error.localizedDescription)
            }
        }
        states[id] = .working("Adding to the library…")
        let directory = folder ?? EPUBImporter.booksLibraryDirectory(
            ConversionOutputSubfolder.papers
        )
        let file = try Self.freeFile(for: paper.title, id: id, type: "epub", in: directory)
        let hash = try await Task.detached(priority: .userInitiated) { [images] in
            try PaperPageConverter.write(converted, images: images, listed: paper, to: file)
            return try ContentHash.sha256(of: file)
        }.value
        library.recordConversion(
            epubURL: file, title: paper.title, languages: [converted.language],
            conversionType: .digital, author: Self.byline(paper.authors)
        )
        guard let entry = library.entries.first(where: {
            $0.epubURL.canonicalForFile == file.canonicalForFile
        }) else { throw PaperError("The library couldn\u{2019}t take the paper in.") }
        library.recordSourceHash(hash, on: entry.id)
        unindexed.append((entry.id, entry.epubURL))
        return entry.id
    }

    private func addPDF(
        _ paper: ListedPaper, id: String, to library: LibraryStore
    ) async throws -> UUID {
        states[id] = .working("Downloading the PDF…")
        let data = try await downloader.data(at: URL(string: "https://arxiv.org/pdf/\(id)")!)
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("HumanistPaper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let file = try Self.freeFile(for: paper.title, id: id, type: "pdf", in: temporary)
        try data.write(to: file)
        let hash = ContentHash.sha256(of: data)
        let summary = await PDFLibraryImporter.add(
            [file], to: library, folder: folder ?? PDFLibraryImporter.defaultFolder()
        )
        guard summary.failures.isEmpty,
              let entry = library.findEntryBySourceHash(hash, isPDF: true)
        else { throw PaperError("arXiv has no web version, and its PDF couldn\u{2019}t be read.") }
        _ = library.updateEntryMetadata(
            for: entry.id, title: paper.title, author: Self.byline(paper.authors),
            languages: entry.languages, conversionType: entry.conversionType,
            genre: entry.genre
        )
        return entry.id
    }

    /// The way the library and citations tell several names apart.
    nonisolated static func byline(_ authors: [String]) -> String? {
        authors.isEmpty ? nil : authors.joined(separator: "; ")
    }

    nonisolated static func freeFile(
        for title: String, id: String, type: String, in folder: URL
    ) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = title.replacingOccurrences(
            of: #"[/:\\\x00-\x1F]+"#, with: "-", options: .regularExpression
        ).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let short = String(name.prefix(120)).trimmingCharacters(in: .whitespaces)
        for number in 1..<1000 {
            let copy = number == 1 ? "" : " \(number)"
            let file = folder.appendingPathComponent("\(short) (\(id))\(copy).\(type)")
            if !FileManager.default.fileExists(atPath: file.path) { return file }
        }
        throw PaperError("Too many files with this name.")
    }

    // MARK: - Search by meaning

    /// Full-text search finds new books by itself; library chat needs this.
    func index() async {
        guard !unindexed.isEmpty, !isIndexing else { return }
        isIndexing = true
        defer { isIndexing = false }
        let resolution = await backend()
        guard let backend = resolution.backend else {
            indexProblem = resolution.failureMessage ?? "No model for search is available."
            return
        }
        indexProblem = nil
        let token = VectorIndexCoordinator.shared.begin("Indexing new papers")
        defer { token.release() }
        while let paper = unindexed.first {
            do {
                let aliases = AliasDictionaryStore().read().terms
                _ = try await BookSidecarBuilder.buildIfNeeded(
                    epubURL: paper.file, libraryID: paper.id, backend: backend,
                    store: sidecars, forceRebuild: false, aliasTerms: aliases
                )
                unindexed.removeFirst()
            } catch {
                indexProblem = error.localizedDescription
                return
            }
        }
    }

    /// Takes in EPUBs that have no index yet, such as after a restart.
    func queueForIndex(_ entries: [LibraryEntry]) {
        let known = Set(unindexed.map(\.id))
        for entry in entries where !entry.isPDF && !known.contains(entry.id) {
            let files = sidecars.readCandidateURLs(for: entry.epubURL, libraryID: entry.id)
            if !files.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                unindexed.append((entry.id, entry.epubURL))
            }
        }
    }

    var papersToIndex: Int { unindexed.count }
}
