import Foundation

/// Where a line of recognized text is set in fixed-width type, the sign
/// that it is code.
public enum FixedPitch: Sendable, Equatable, Codable {
    /// The whole line. `columnWidth` is the width of one character as a
    /// fraction of the page width, so indentation can be counted.
    case line(columnWidth: Double)
    /// Parts of a prose line, as character offsets into its text.
    case spans([Range<Int>])
}
