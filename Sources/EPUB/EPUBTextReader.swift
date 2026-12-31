import Foundation
import ZIPFoundation

/// Reads a book's chapter XHTML straight out of the EPUB archive,
/// without unpacking images and fonts to disk the way
/// `EPUBBook.open` does. For jobs that walk the whole library and only
/// need words.
public enum EPUBTextReader {
    public enum Failure: Error, LocalizedError {
        case missingEntry(String)

        public var errorDescription: String? {
            switch self {
            case .missingEntry(let path): return "EPUB has no \(path)"
            }
        }
    }

    /// The parts of a book that hold words.
    public struct Contents: Sendable {
        /// The OPF file.
        public let packageFile: Data
        /// In reading order, with each file's path in the archive. The array
        /// index is the spine position, so an itemref that isn't readable
        /// text has no `xhtml` instead of shifting the chapters after it.
        public let chapters: [(path: String, xhtml: String?)]
        /// The EPUB 3 navigation file and the EPUB 2 NCX.
        public let navigation: [(path: String, text: String)]
    }

    /// Chapter XHTML in reading order, by spine position.
    public static func chapters(epubURL: URL) throws -> [String?] {
        try contents(epubURL: epubURL).chapters.map(\.xhtml)
    }

    public static func packageFile(epubURL: URL) throws -> Data {
        let archive = try Archive(url: epubURL, accessMode: .read)
        let package = try OPFReader().read { try data(at: $0, in: archive) }
        return try data(at: package.opfPathRelativeToRoot, in: archive)
    }

    /// Chapters over `limit` bytes are left out, with no `xhtml`.
    public static func contents(
        epubURL: URL, chaptersUpTo limit: Int = .max
    ) throws -> Contents {
        let archive = try Archive(url: epubURL, accessMode: .read)
        // The archive looks through its whole list for each path, which takes
        // many seconds in a book of thousands of files.
        let entries = Dictionary(archive.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        func data(at path: String) throws -> Data {
            guard let entry = entries[path] else { throw Failure.missingEntry(path) }
            return try Self.data(of: entry, in: archive)
        }
        let package = try OPFReader().read(entry: data(at:))
        let opfDir = (package.opfPathRelativeToRoot as NSString)
            .deletingLastPathComponent
        func path(of item: OPFReader.ManifestItem) -> String {
            let href = item.href.removingPercentEncoding ?? item.href
            let joined = opfDir.isEmpty ? href : "\(opfDir)/\(href)"
            // Archive paths are literal; collapse any `..` in the href.
            return String(
                URL(fileURLWithPath: "/" + joined).standardizedFileURL.path.dropFirst()
            )
        }
        func text(at path: String, upTo limit: Int = .max) -> String? {
            if limit < .max, let entry = entries[path], entry.uncompressedSize > limit {
                return nil
            }
            guard let bytes = try? data(at: path) else { return nil }
            return String(data: bytes, encoding: .utf8)
                ?? String(data: bytes, encoding: .utf16)
        }
        return Contents(
            packageFile: try data(at: package.opfPathRelativeToRoot),
            chapters: package.spine.map { id in
                guard let item = package.manifestById[id] else { return ("", nil) }
                let path = path(of: item)
                let isText = item.mediaType.lowercased().contains("html")
                return (path, isText ? text(at: path, upTo: limit) : nil)
            },
            navigation: package.manifestById.values.filter {
                $0.mediaType == "application/x-dtbncx+xml"
                    || $0.properties?.split(separator: " ").contains("nav") == true
            }.sorted { $0.href < $1.href }.compactMap { item in
                let path = path(of: item)
                return text(at: path).map { (path, $0) }
            }
        )
    }

    private static func data(at path: String, in archive: Archive) throws -> Data {
        guard let entry = archive[path] else {
            throw Failure.missingEntry(path)
        }
        return try data(of: entry, in: archive)
    }

    private static func data(of entry: Entry, in archive: Archive) throws -> Data {
        var out = Data()
        _ = try archive.extract(entry, skipCRC32: true) { out.append($0) }
        return out
    }
}
