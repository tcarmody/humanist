import Foundation

/// User-facing toggle for whether the conversion pipeline is allowed
/// to call a cloud model.
///
/// `.private` keeps everything on-device — Vision, Tesseract, Surya 2.5.
/// No data leaves the machine.
///
/// `.cloud` allows a cloud model to read whole pages, and Haiku to read
/// a book's details and its printed contents page.
public enum ProcessingMode: String, Sendable, Codable, Equatable, CaseIterable {
    /// Local-only. No network calls for AI.
    case privateLocal = "private"
    /// Cloud models may be used.
    case cloud = "cloud"
}
