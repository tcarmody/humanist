import Foundation
import EPUB
import PDFIngest

/// Adds PDFs to the library to be read as they are. The file is copied
/// into the library's PDFs folder and never changed.
enum PDFLibraryImporter {
    struct Summary: Equatable {
        var added = 0
        var alreadyInLibrary = 0
        var failures: [String] = []

        /// What to tell the user, or nil when it all simply worked.
        var message: String? {
            var lines: [String] = []
            if alreadyInLibrary > 0 {
                lines.append(alreadyInLibrary == 1
                    ? "1 PDF was already in your library."
                    : "\(alreadyInLibrary) PDFs were already in your library.")
            }
            if !failures.isEmpty {
                let more = failures.count > 5 ? "\nand \(failures.count - 5) more" : ""
                lines.append("Couldn\u{2019}t add:\n"
                    + failures.prefix(5).joined(separator: "\n") + more)
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\n\n")
        }
    }

    private struct Prepared: Sendable {
        let file: URL
        let info: PDFFile.Info
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// PDFs among `urls`, looking inside folders. The library's own
    /// folder is skipped, because it holds the PDFs that books were
    /// converted from.
    static func expandSources(_ urls: [URL]) -> [URL] {
        let library = ConversionOutputResolver.currentRoot()?.canonicalForFile.path
        var seen = Set<String>()
        var out: [URL] = []
        func add(_ url: URL) {
            if url.pathExtension.lowercased() == "pdf",
               seen.insert(url.canonicalForFile.path).inserted {
                out.append(url)
            }
        }
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(
                atPath: url.path, isDirectory: &isDirectory
            ), isDirectory.boolValue else {
                add(url)
                continue
            }
            let found = (FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )?.allObjects as? [URL]) ?? []
            for file in found.sorted(by: { $0.path < $1.path }) {
                if let library, file.canonicalForFile.path.hasPrefix(library + "/") {
                    continue
                }
                add(file)
            }
        }
        return out
    }

    /// `folder` is where copies go; tests pass their own.
    @MainActor
    static func add(
        _ sources: [URL], to library: LibraryStore,
        folder: URL = defaultFolder(),
        progress: (Int) -> Void = { _ in }
    ) async -> Summary {
        var summary = Summary()
        for (position, source) in sources.enumerated() {
            progress(position + 1)
            do {
                let hash = try await Task.detached(priority: .userInitiated) {
                    try ContentHash.sha256(of: source)
                }.value
                if let existing = library.findEntryBySourceHash(hash, isPDF: true) {
                    library.addPriorPath(source.path, to: existing.id)
                    summary.alreadyInLibrary += 1
                    continue
                }
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try prepare(source, hash: hash, folder: folder)
                }.value
                library.recordPDF(
                    at: prepared.file, title: prepared.info.title,
                    author: prepared.info.author, contentHash: hash
                )
                summary.added += 1
            } catch {
                summary.failures.append(
                    "\(source.lastPathComponent): \(error.localizedDescription)"
                )
            }
        }
        return summary
    }

    private static func prepare(
        _ source: URL, hash: String, folder: URL
    ) throws -> Prepared {
        guard let info = PDFFile.info(of: source) else {
            throw Failure(errorDescription: "This isn\u{2019}t a readable PDF.")
        }
        return Prepared(file: try place(source, hash: hash, in: folder), info: info)
    }

    /// The library's copy of `source`: the file itself when it's already
    /// in the folder, else an identical copy there, else a new copy.
    private static func place(
        _ source: URL, hash: String, in folder: URL
    ) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        if source.canonicalForFile.path.hasPrefix(folder.canonicalForFile.path + "/") {
            return source
        }
        let stem = EPUBImporter.truncateStemIfNeeded(
            source.deletingPathExtension().lastPathComponent
        )
        for number in 1..<1000 {
            let name = number == 1 ? stem : "\(stem) (\(number))"
            let target = folder.appendingPathComponent("\(name).pdf")
            if !files.fileExists(atPath: target.path) {
                try files.copyItem(at: source, to: target)
                return target
            }
            if !target.isDatalessFile, (try? ContentHash.sha256(of: target)) == hash {
                return target
            }
        }
        throw Failure(errorDescription: "Too many files with this name.")
    }

    static func defaultFolder() -> URL {
        if let folder = ConversionOutputResolver.pdfsFolderURL() { return folder }
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return documents
            .appendingPathComponent("Humanist Library", isDirectory: true)
            .appendingPathComponent(ConversionOutputSubfolder.pdfs, isDirectory: true)
    }
}
