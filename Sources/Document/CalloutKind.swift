import Foundation

/// What a boxed aside is for. Books set these apart with a frame, a
/// tint or an icon; the kind is what survives when the box doesn't.
public enum CalloutKind: String, Sendable, Equatable, Codable, CaseIterable {
    case note, tip, warning, sidebar

    /// Name shown by outputs that have no box to draw.
    public var label: String { rawValue.capitalized }

    /// The kind named by a class or `epub:type` value, in the words
    /// publishers and OCR models use. Nil when no word names one.
    public init?(classTokens value: String) {
        let words = value.lowercased()
            .split { !$0.isLetter }
            .map(String.init)
        for word in words {
            switch word {
            case "note", "notice", "info": self = .note
            case "tip", "hint": self = .tip
            case "warning", "caution", "danger", "important": self = .warning
            case "sidebar", "box": self = .sidebar
            default: continue
            }
            return
        }
        guard words.contains("callout") else { return nil }
        self = .note
    }
}
