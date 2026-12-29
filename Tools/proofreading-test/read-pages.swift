// Reads page images with Apple Vision (both of the app's passes) and
// writes every word with its box, confidence and alternatives as JSON.
//   swiftc -O read-pages.swift -o read-pages && ./read-pages out.json page.png …
import AppKit
import Vision

struct Word: Codable { var text: String; var box: [Double]; var known: Bool }
struct Line: Codable {
    var text: String; var confidence: Double; var box: [Double]
    var alternatives: [String]; var words: [Word]
}
struct Page: Codable { var file: String; var corrected: [Line]; var plain: [Line] }

let checker = NSSpellChecker.shared
func known(_ word: String) -> Bool {
    let core = word.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
    guard core.contains(where: \.isLetter) else { return true }
    return checker.checkSpelling(of: core, startingAt: 0, language: "en", wrap: false,
        inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
}
func numbers(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.width, r.height].map(Double.init) }

func read(_ image: CGImage, corrected: Bool) throws -> [Line] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = corrected
    request.automaticallyDetectsLanguage = !corrected
    if corrected { request.recognitionLanguages = ["en-US"] }
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap { seen in
        let candidates = seen.topCandidates(3)
        guard let best = candidates.first else { return nil }
        var words: [Word] = []
        for part in best.string.split(separator: " ") {
            let range = part.startIndex..<part.endIndex
            let box = (try? best.boundingBox(for: range))?.boundingBox ?? .null
            words.append(Word(text: String(part),
                              box: box.isNull ? [] : numbers(box), known: known(String(part))))
        }
        return Line(text: best.string, confidence: Double(best.confidence),
                    box: numbers(seen.boundingBox),
                    alternatives: candidates.dropFirst().map(\.string), words: words)
    }
}

var pages: [Page] = []
for path in CommandLine.arguments.dropFirst(2) {
    guard let image = NSImage(contentsOfFile: path)?
        .cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        print("cannot open \(path)"); continue
    }
    pages.append(Page(file: (path as NSString).lastPathComponent,
                      corrected: try read(image, corrected: true),
                      plain: try read(image, corrected: false)))
    print("read \(path)")
}
try JSONEncoder().encode(pages).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
