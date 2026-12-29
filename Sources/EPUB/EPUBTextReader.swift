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

    /// Chapter XHTML in reading order. The array index is the spine
    /// position, so an itemref that isn't readable text yields nil
    /// instead of shifting the chapters after it.
    public static func chapters(epubURL: URL) throws -> [String?] {
        let archive = try Archive(url: epubURL, accessMode: .read)
        func data(at path: String) throws -> Data {
            guard let entry = archive[path] else {
                throw Failure.missingEntry(path)
            }
            var out = Data()
            _ = try archive.extract(entry, skipCRC32: true) { out.append($0) }
            return out
        }
        let package = try OPFReader().read(entry: data(at:))
        let opfDir = (package.opfPathRelativeToRoot as NSString)
            .deletingLastPathComponent
        return package.spine.map { id in
            guard let item = package.manifestById[id],
                  item.mediaType.lowercased().contains("html")
            else { return nil }
            let href = item.href.removingPercentEncoding ?? item.href
            let joined = opfDir.isEmpty ? href : "\(opfDir)/\(href)"
            // Archive paths are literal; collapse any `..` in the href.
            let path = String(
                URL(fileURLWithPath: "/" + joined).standardizedFileURL.path.dropFirst()
            )
            guard let bytes = try? data(at: path) else { return nil }
            return String(data: bytes, encoding: .utf8)
                ?? String(data: bytes, encoding: .utf16)
        }
    }
}
