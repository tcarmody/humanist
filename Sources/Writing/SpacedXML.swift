import Foundation

/// XML read with every space in it. Foundation's parser drops text that is
/// only white space, such as the space between an italic and a bold word,
/// whatever its options say. A mark in front of the space keeps it.
enum SpacedXML {

    /// For private use, and far from the ones that fonts use.
    private static let mark = "\u{F0000}"

    static func document(_ data: Data) -> XMLDocument? {
        // Not after "?>": white space before the root element isn't text.
        let marked = String(data: data, encoding: .utf8)?.replacingOccurrences(
            of: #"(?<!\?)>([ \t]+)<"#, with: ">\(mark)$1<", options: .regularExpression
        )
        return try? XMLDocument(
            data: marked.map { Data($0.utf8) } ?? data, options: [.nodePreserveWhitespace]
        )
    }

    static func text(_ node: XMLNode) -> String {
        (node.stringValue ?? "").replacingOccurrences(of: mark, with: "")
    }
}
