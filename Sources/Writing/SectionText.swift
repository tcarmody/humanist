import Foundation

/// The text of one section, and which changes it includes.
public struct SectionText: Equatable, Sendable {
    public var blocks: [DraftBlock]
    /// How many times each Mac had saved the section when this text was
    /// written. This tells a newer text from one written without knowing of
    /// the other's changes, which clocks can't.
    public internal(set) var saves: [String: Int]

    public init(_ blocks: [DraftBlock] = [], saves: [String: Int] = [:]) {
        self.blocks = blocks
        self.saves = saves
    }

    /// Whether this text was written with everything in the other known.
    func includes(_ other: SectionText) -> Bool {
        other.saves.allSatisfy { mac, count in (saves[mac] ?? 0) >= count }
    }

    /// The other Mac whose newest text isn't among these saves.
    func unknownWriter(knowing known: [String: Int], besides mac: String) -> String? {
        saves.filter { $0.key != mac && $0.value > known[$0.key] ?? 0 }.keys.min()
    }

    /// The saves of both.
    static func union(_ a: [String: Int], _ b: [String: Int]) -> [String: Int] {
        a.merging(b, uniquingKeysWith: max)
    }

    // MARK: - File

    private static let metaName = "humanist-saves"

    func page(title: String) -> Data {
        let list = saves.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }
            .joined(separator: " ")
        return Data(DraftXHTML.page(
            blocks, title: title,
            head: "\n<meta name=\"\(Self.metaName)\" content=\"\(DraftXHTML.escaped(list))\"/>"
        ).utf8)
    }

    static func title(ofPage page: Data) -> String? {
        DraftXHTML.document(page)?.rootElement()?.child("head")?.child("title")
            .map { SpacedXML.text($0) }
    }

    init(page: Data) throws {
        let document = DraftXHTML.document(page)
        blocks = try DraftXHTML.blocks(in: document)
        let meta = document?.rootElement()?.child("head")?.children(named: "meta")
            .first { $0.value(of: "name") == Self.metaName }
        saves = [:]
        for part in (meta?.value(of: "content") ?? "").split(separator: " ") {
            guard let colon = part.lastIndex(of: ":"),
                  let count = Int(part[part.index(after: colon)...]) else { continue }
            saves[String(part[..<colon])] = count
        }
    }
}
