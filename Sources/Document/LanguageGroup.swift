import Foundation

/// The language a book's code stands for, whatever form it was written
/// in. EPUBs mix `en`, `en-US`, `en_GB`, `eng` and even `English`; a
/// reader choosing English means all of them.
public enum LanguageGroup {

    /// The shortest standard code for the language, without region or
    /// script: `en` for all the forms above. Ancient Greek (`grc`) stays
    /// apart from modern Greek (`el`). Nil when the code names no language.
    public static func code(for raw: String) -> String? {
        let whole = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let primary = whole
            .split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        guard !primary.isEmpty, !unspecified.contains(primary) else { return nil }
        if let short = libraryCodes[primary] { return short }
        if whole.count > 3, let named = codesByEnglishName[whole] { return named }
        guard (2...3).contains(primary.count),
              primary.allSatisfy({ $0.isASCII && $0.isLetter }) else { return primary }
        return Locale.LanguageCode(primary).identifier(.alpha2)?.lowercased() ?? primary
    }

    /// The distinct languages among `raw`, in the order they appear. Some
    /// books put several in one place, as in `eng;ger`.
    public static func codes(for raw: [String]) -> [String] {
        var seen = Set<String>()
        return raw
            .flatMap { $0.split(whereSeparator: { ";,/".contains($0) }) }
            .compactMap { code(for: String($0)) }
            .filter { seen.insert($0).inserted }
    }

    /// The language's name for display.
    public static func name(for code: String, in locale: Locale = .current) -> String {
        locale.localizedString(forLanguageCode: code) ?? code
    }

    /// Codes that say the language is unknown, mixed or absent.
    private static let unspecified: Set<String> = ["und", "mul", "zxx", "mis", "unknown"]

    /// Three-letter codes used by library catalogs where the
    /// international code differs.
    private static let libraryCodes: [String: String] = [
        "alb": "sq", "arm": "hy", "baq": "eu", "bur": "my", "chi": "zh",
        "cze": "cs", "dut": "nl", "fre": "fr", "geo": "ka", "ger": "de",
        "gre": "el", "ice": "is", "mac": "mk", "mao": "mi", "may": "ms",
        "per": "fa", "rum": "ro", "slo": "sk", "tib": "bo", "wel": "cy",
    ]

    private static let codesByEnglishName: [String: String] = {
        let english = Locale(identifier: "en")
        var codes: [String: String] = [:]
        for language in Locale.LanguageCode.isoLanguageCodes {
            guard let short = language.identifier(.alpha2),
                  let name = english.localizedString(forLanguageCode: short)
            else { continue }
            codes[name.lowercased()] = short
        }
        return codes
    }()
}
