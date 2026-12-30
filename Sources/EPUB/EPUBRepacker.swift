import Foundation

/// Inverse of `EPUBUnpacker`: walk a working directory and re-zip it
/// into a valid EPUB. Used by the editor's Save action after edits
/// have been flushed to disk.
///
/// All the EPUB-format fiddliness (mimetype first, mimetype
/// uncompressed, exact bytes) lives in `EPUBPackager.validate`; this
/// type's job is to produce the entry list in the right order.
public struct EPUBRepacker {
    public init() {}

    public enum RepackError: Error, LocalizedError {
        case missingMimetype
        case mimetypeContentMismatch
        case readFailed(String)

        public var errorDescription: String? {
            switch self {
            case .missingMimetype:        return "EPUB working directory has no `mimetype` file"
            case .mimetypeContentMismatch: return "`mimetype` does not contain `application/epub+zip`"
            case .readFailed(let s):      return "Read failed: \(s)"
            }
        }
    }

    /// Pack everything under `workingDirectory` into an EPUB at
    /// `outputURL`. Overwrites any existing file at the destination.
    public func repack(workingDirectory: URL, to outputURL: URL) throws {
        let mimetypeURL = workingDirectory.appendingPathComponent("mimetype")
        guard FileManager.default.fileExists(atPath: mimetypeURL.path) else {
            throw RepackError.missingMimetype
        }
        let mimeData: Data
        do {
            mimeData = try Data(contentsOf: mimetypeURL)
        } catch {
            throw RepackError.readFailed("mimetype: \(error)")
        }
        guard String(data: mimeData, encoding: .utf8) == EPUBStaticFiles.mimetype else {
            throw RepackError.mimetypeContentMismatch
        }

        var entries: [EPUBPackager.Entry] = []
        // mimetype MUST be first and stored uncompressed.
        entries.append(EPUBPackager.Entry(
            path: "mimetype", data: mimeData, compressed: false
        ))

        let allFiles = try Self.walkFiles(workingDirectory)
        for fileURL in allFiles {
            let relPath = Self.relativePath(of: fileURL, from: workingDirectory)
            // Skip mimetype — already added first.
            if relPath == "mimetype" { continue }
            let data: Data
            do {
                data = try Data(contentsOf: fileURL)
            } catch {
                throw RepackError.readFailed("\(relPath): \(error)")
            }
            entries.append(EPUBPackager.Entry(
                path: relPath, data: data, compressed: true
            ))
        }

        // Wrap the archive write in `FileCoordination.coordinated
        // Write` so iCloud-stored EPUBs go through the sync
        // daemon — pauses sync during the write window, lets
        // the OS surface the right TCC dialog instead of a cold
        // EPERM, and matches the read-side coordination on
        // `EPUBUnpacker`. No-op for local paths.
        //
        // `.forReplacing` because `EPUBPackager.write` removes
        // the existing file before creating the new one — that's
        // exactly the "replace" semantics the option describes.
        try FileCoordination.coordinatedWrite(
            at: outputURL, options: .forReplacing
        ) { url in
            try EPUBPackager().write(entries, to: url)
        }
    }

    // MARK: - helpers

    /// Recursive enumeration of every regular file under `root`, except
    /// what macOS adds by itself. Sorted alphabetically so repacked archives
    /// are reproducible. Files whose name starts with a dot are included:
    /// some EPUBs name their chapters like that. Throws rather than leave
    /// out a file it can't reach, because the result replaces the book.
    static func walkFiles(_ root: URL) throws -> [URL] {
        var out: [URL] = []
        var folders = [root]
        while let folder = folders.popLast() {
            for name in try names(in: folder) {
                let url = folder.appendingPathComponent(name)
                if isMacMetadata(url) { continue }
                let type = try FileManager.default
                    .attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
                if type == .typeDirectory {
                    folders.append(url)
                } else if type == .typeRegular {
                    out.append(url)
                }
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    /// `FileManager` leaves out every name that starts with `._`, so this
    /// asks the system directly.
    private static func names(in folder: URL) throws -> [String] {
        func failure() -> RepackError {
            .readFailed("\(folder.lastPathComponent): \(String(cString: strerror(errno)))")
        }
        guard let directory = opendir(folder.path) else { throw failure() }
        defer { closedir(directory) }
        var out: [String] = []
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                    String(cString: $0)
                }
            }
            if name != ".", name != ".." { out.append(name) }
            errno = 0
        }
        guard errno == 0 else { throw failure() }
        return out
    }

    /// Whether macOS made this file: `.DS_Store`, or `._name` next to `name`.
    static func isMacMetadata(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name == ".DS_Store" { return true }
        guard name.hasPrefix("._"), name.count > 2 else { return false }
        let owner = url.deletingLastPathComponent()
            .appendingPathComponent(String(name.dropFirst(2)))
        return FileManager.default.fileExists(atPath: owner.path)
    }

    /// Compute the slash-separated path of `fileURL` relative to `root`.
    /// Canonicalizes both sides — on macOS the temp dir is
    /// `/var/folders/...` (a symlink) while `enumerator(at:)` yields
    /// URLs through `/private/var/folders/...`, so a naive prefix
    /// check fails and the file ends up at the archive root.
    static func relativePath(of fileURL: URL, from root: URL) -> String {
        let f = fileURL.canonicalForFile.path
        let r = root.canonicalForFile.path
        guard f.hasPrefix(r) else { return fileURL.lastPathComponent }
        var rel = String(f.dropFirst(r.count))
        if rel.hasPrefix("/") { rel.removeFirst() }
        return rel
    }
}
