import Foundation
import CoreGraphics
import OCR
import Document

/// One finished page, saved so that converting the same PDF again can
/// skip it. Standard reading saves the lines, tables and pictures it
/// found; whole-page readers save blocks and footnotes.
public struct PageCheckpoint: Sendable, Codable {
    public let pageIndex: Int
    public let pageBoundsWidth: CGFloat
    public let pageBoundsHeight: CGFloat
    public let observations: [TextObservation]
    public let tables: [PageTable]
    public let figures: [FigureExtractor.ExtractedFigure]
    /// Whether the PDF's own text was used: `"trust"`, `"reocr"` or nil.
    public let verdict: String?
    /// Set by whole-page readers only.
    public let pageBlocks: [Block]?
    public let pageFootnotes: [Footnote]?

    public init(
        pageIndex: Int,
        pageBounds: CGSize,
        observations: [TextObservation] = [],
        tables: [PageTable] = [],
        figures: [FigureExtractor.ExtractedFigure],
        verdict: String?,
        pageBlocks: [Block]? = nil,
        pageFootnotes: [Footnote]? = nil
    ) {
        self.pageIndex = pageIndex
        self.pageBoundsWidth = pageBounds.width
        self.pageBoundsHeight = pageBounds.height
        self.observations = observations
        self.tables = tables
        self.figures = figures
        self.verdict = verdict
        self.pageBlocks = pageBlocks
        self.pageFootnotes = pageFootnotes
    }

    var pageBounds: CGSize {
        CGSize(width: pageBoundsWidth, height: pageBoundsHeight)
    }
}

/// Top-level manifest stored at `staging/manifest.json`. Used to
/// validate that a resume attempt is operating on the same source
/// PDF the prior run started — moving / replacing the source
/// invalidates checkpoints and we rebuild from scratch.
public struct StagingManifest: Sendable, Codable {
    /// Raise when the shape of a checkpoint changes. Pages saved in
    /// another shape are read again.
    public static let currentSchema = 2
    public let schemaVersion: Int
    /// Source PDF identity. Combine of byte size + first-64KB
    /// SHA-256 prefix; cheap to compute and stable across moves.
    public let sourceFingerprint: String
    /// Total pages in the source PDF, from the first run. Validated
    /// against the current PDF's page count to catch "user replaced
    /// the PDF with a different one."
    public let totalPages: Int
    /// Which pipeline mode produced this staging dir. Two values
    /// today: `"cascade"` (standard reading) and `"page-ocr"` (a model
    /// reads the entire page). Mismatch
    /// against the current run's mode invalidates the staging dir
    /// (we'd otherwise mix observations-shaped checkpoints with
    /// blocks-shaped ones). Nil for old manifests written before
    /// this field existed — those default to `"cascade"` semantics
    /// since no page-OCR checkpoints existed pre-Phase-4a.
    public let mode: String?

    public init(
        schemaVersion: Int = StagingManifest.currentSchema,
        sourceFingerprint: String,
        totalPages: Int,
        mode: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.sourceFingerprint = sourceFingerprint
        self.totalPages = totalPages
        self.mode = mode
    }

    /// Stable identifiers for the `mode` field. Keep in sync with
    /// the values written by the pipeline at run start.
    public enum Mode {
        public static let cascade = "cascade"
        public static let pageOCR = "page-ocr"
        public static let surya2 = "surya-2.5"
    }

    /// Effective mode, defaulting to `cascade` for old manifests
    /// written before the `mode` field existed.
    public var effectiveMode: String {
        mode ?? Mode.cascade
    }
}

/// Manages on-disk per-page checkpoints in a staging directory.
/// Exposes synchronous read/write — the per-page work is the slow
/// part; serializing 50KB of JSON is irrelevant.
public struct ResumeManager: Sendable {
    public let stagingDir: URL

    public init(stagingDir: URL) {
        self.stagingDir = stagingDir
    }

    /// Path of the manifest file. Read first to validate the
    /// staging directory matches the current source PDF.
    public var manifestURL: URL {
        stagingDir.appendingPathComponent("manifest.json")
    }

    public func checkpointURL(forPage page: Int) -> URL {
        stagingDir.appendingPathComponent(String(format: "page-%05d.json", page))
    }

    /// Compute a stable identity for `pdfURL`: hex of the SHA-256 of
    /// the file's first 64 KB, followed by `:` and the file's byte
    /// size. Cheap (no full-file scan), stable across moves, and
    /// distinguishes near-identical PDFs by size.
    public static func fingerprint(of pdfURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: pdfURL) else {
            return nil
        }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: 64 * 1024)) ?? Data()
        let attrs = try? FileManager.default.attributesOfItem(atPath: pdfURL.path)
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        // Inline SHA-256: avoids importing CryptoKit at the module
        // boundary (Pipeline doesn't link it for anything else yet).
        // Use Apple's CC_SHA256 from CommonCrypto.
        var digest = [UInt8](repeating: 0, count: 32)
        prefix.withUnsafeBytes { buf in
            _ = Self.sha256(buf, &digest)
        }
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(hex):\(size)"
    }

    /// Read the manifest; returns nil when the file doesn't exist
    /// or fails to decode (any reason → start fresh).
    public func readManifest() -> StagingManifest? {
        guard let data = try? Data(contentsOf: manifestURL) else { return nil }
        return try? JSONDecoder().decode(StagingManifest.self, from: data)
    }

    public func writeManifest(_ manifest: StagingManifest) throws {
        try FileManager.default.createDirectory(
            at: stagingDir, withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: manifestURL, options: .atomic)
    }

    /// Read a per-page checkpoint. Nil → page hasn't been done yet
    /// or its checkpoint file is corrupt; either way the pipeline
    /// should re-process the page.
    public func readCheckpoint(forPage page: Int) -> PageCheckpoint? {
        let url = checkpointURL(forPage: page)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PageCheckpoint.self, from: data)
    }

    /// Atomic per-page write — rename(2) over an existing checkpoint
    /// so a crash mid-write can't leave a half-flushed file the
    /// next run mistakes for valid.
    public func writeCheckpoint(_ checkpoint: PageCheckpoint) throws {
        try FileManager.default.createDirectory(
            at: stagingDir, withIntermediateDirectories: true
        )
        let url = checkpointURL(forPage: checkpoint.pageIndex)
        let encoder = JSONEncoder()
        let data = try encoder.encode(checkpoint)
        try data.write(to: url, options: .atomic)
    }

    /// Remove the staging directory entirely. Called once the EPUB
    /// has been written — the checkpoints have served their purpose
    /// and we don't want to leave stale data next to every PDF.
    public func deleteAll() {
        try? FileManager.default.removeItem(at: stagingDir)
    }

    /// Set of page indices for which we have a valid checkpoint on
    /// disk. Used by the pipeline to decide which pages to skip on
    /// resume.
    public func completedPages() -> Set<Int> {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            atPath: stagingDir.path
        ) else { return [] }
        var pages = Set<Int>()
        for name in entries {
            // Match `page-NNNNN.json`.
            guard name.hasPrefix("page-"), name.hasSuffix(".json") else {
                continue
            }
            let middle = name
                .dropFirst("page-".count)
                .dropLast(".json".count)
            if let idx = Int(middle) { pages.insert(idx) }
        }
        return pages
    }

    // MARK: - SHA-256

    /// Inline SHA-256 via CommonCrypto. Avoids pulling in CryptoKit
    /// (which Pipeline doesn't otherwise need); we just want a stable
    /// hash for the source-fingerprint comparison.
    private static func sha256(
        _ buffer: UnsafeRawBufferPointer,
        _ out: inout [UInt8]
    ) -> Bool {
        out.withUnsafeMutableBufferPointer { outBuf in
            // CC_SHA256 returns its destination buffer; we want the
            // side effect (writing into outBuf), not the pointer back.
            _ = CC_SHA256(buffer.baseAddress, CC_LONG(buffer.count), outBuf.baseAddress)
            return true
        }
    }
}

/// CommonCrypto SHA-256 declaration. Bridged via the system header
/// (CommonCrypto/CommonDigest.h); we declare the symbol inline so we
/// don't need a bridging header at the module level.
@_silgen_name("CC_SHA256")
private func CC_SHA256(
    _ data: UnsafeRawPointer?,
    _ len: CC_LONG,
    _ md: UnsafeMutablePointer<UInt8>?
) -> UnsafeMutablePointer<UInt8>?

private typealias CC_LONG = UInt32
