import Foundation
import CoreGraphics
import Vision

/// Apple Vision-backed OCR. Best for modern Latin-script languages.
/// Phase 3 introduces a Tesseract sibling for ancient/non-Latin scripts.
///
/// **Two-pass strategy.** A single Vision pass reliably misses isolated
/// short lines (e.g. one-word paragraphs at the end of a column) when
/// `usesLanguageCorrection` is on — the language model rejects fragments
/// it can't fit into a sentence and discards the whole observation. We
/// run a second pass with language correction disabled and language
/// auto-detection on, then merge any pass-2 observations that don't
/// cover the same text as a pass-1 observation. Pass-1 stays authoritative
/// (it benefits from the language model on long lines); pass-2 is a
/// gap-filler. Passages that both leave out are read once more on their
/// own: see `SkippedText`.
public struct VisionOCREngine: OCREngine, WordReader {
    public init() {}

    public func recognize(image: CGImage, hints: OCRHints) async throws -> OCRResult {
        var lines = try await read(image, hints: hints)
        lines = try await readingSqueezed(lines, in: image, hints: hints)
        lines += try await skippedLines(in: image, among: lines, hints: hints)
        let mean = lines.isEmpty
            ? .nan : lines.map(\.confidence).reduce(0, +) / Double(lines.count)
        return OCRResult(
            text: lines.map(\.text).joined(separator: "\n"),
            meanConfidence: mean, observations: lines
        )
    }

    /// Both passes over one picture.
    private func read(_ image: CGImage, hints: OCRHints) async throws -> [TextObservation] {
        async let pass1 = recognizeOnePass(
            image: image, hints: hints,
            usesLanguageCorrection: true,
            automaticallyDetectsLanguage: false
        )
        async let pass2 = recognizeOnePass(
            image: image, hints: hints,
            usesLanguageCorrection: false,
            automaticallyDetectsLanguage: true
        )
        return try await Self.merge(
            primary: pass1.observations, secondary: pass2.observations
        )
    }

    /// The lines, with the ones that are several lines read as one read
    /// again on their own.
    private func readingSqueezed(
        _ lines: [TextObservation], in image: CGImage, hints: OCRHints
    ) async throws -> [TextObservation] {
        var lines = lines
        for line in SkippedText.squeezed(in: lines) {
            let others = lines.filter { $0 != line }
            let found = try await read(line.box, of: image, among: lines, hints: hints)
            let passage = SkippedText.passage(found, in: line.box, among: others)
            if !passage.isEmpty { lines = others + passage }
        }
        return lines
    }

    /// The passages both passes left out, read again on their own.
    private func skippedLines(
        in image: CGImage, among lines: [TextObservation], hints: OCRHints
    ) async throws -> [TextObservation] {
        var out: [TextObservation] = []
        for hole in SkippedText.holes(in: lines) {
            let found = try await read(hole, of: image, among: lines, hints: hints)
            out += SkippedText.passage(found, in: hole, among: lines + out)
        }
        return out
    }

    /// One place on the page, read alone. The boxes are those of the page.
    private func read(
        _ place: CGRect, of image: CGImage, among lines: [TextObservation], hints: OCRHints
    ) async throws -> [TextObservation] {
        let size = CGSize(width: image.width, height: image.height)
        let part = SkippedText.crop(
            for: place, lineHeight: SkippedText.median(lines.map(\.box.height))
        )
        let pixels = CGRect(
            x: part.minX * size.width, y: (1 - part.maxY) * size.height,
            width: part.width * size.width, height: part.height * size.height
        ).integral.intersection(CGRect(origin: .zero, size: size))
        guard !pixels.isEmpty, let crop = image.cropping(to: pixels) else { return [] }
        return try await read(crop, hints: hints).map { line in
            var line = line
            line.box = CGRect(
                x: (pixels.minX + line.box.minX * pixels.width) / size.width,
                y: 1 - (pixels.minY + (1 - line.box.minY) * pixels.height) / size.height,
                width: line.box.width * pixels.width / size.width,
                height: line.box.height * pixels.height / size.height
            )
            return line
        }
    }

    // MARK: - one pass

    private func recognizeOnePass(
        image: CGImage,
        hints: OCRHints,
        usesLanguageCorrection: Bool,
        automaticallyDetectsLanguage: Bool
    ) async throws -> OCRResult {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<OCRResult, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try Self.recognizeSync(
                        image: image, hints: hints,
                        usesLanguageCorrection: usesLanguageCorrection,
                        automaticallyDetectsLanguage: automaticallyDetectsLanguage
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func recognizeSync(
        image: CGImage,
        hints: OCRHints,
        usesLanguageCorrection: Bool,
        automaticallyDetectsLanguage: Bool
    ) throws -> OCRResult {
        // Wrap in an explicit autoreleasepool. The dispatch queue this
        // runs on has its own pool, but it only drains between work
        // items — bulk OCR runs queue many items back-to-back and
        // VNRecognizeTextRequest / VNImageRequestHandler / VNRecognized-
        // TextObservation pile up (each holding pixel-buffer references)
        // until the queue idles. Draining per-call keeps the host
        // process's resident memory bounded across long bulk runs.
        try autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = (hints.quality == .accurate) ? .accurate : .fast
            request.usesLanguageCorrection = usesLanguageCorrection
            request.automaticallyDetectsLanguage = automaticallyDetectsLanguage
            if !automaticallyDetectsLanguage {
                request.recognitionLanguages = hints.languages.map(\.rawValue)
            }

            let handler = VNImageRequestHandler(cgImage: image)
            try handler.perform([request])

            let observations = (request.results ?? [])
            var collected: [TextObservation] = []
            collected.reserveCapacity(observations.count)
            var confidenceSum: Double = 0

            for obs in observations {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let conf = Double(candidate.confidence)
                confidenceSum += conf
                collected.append(
                    TextObservation(text: candidate.string, confidence: conf, box: obs.boundingBox)
                )
            }

            let mean = collected.isEmpty ? .nan : confidenceSum / Double(collected.count)
            let text = collected.map(\.text).joined(separator: "\n")
            return OCRResult(text: text, meanConfidence: mean, observations: collected)
        }
    }

    // MARK: - words

    public func readWords(image: CGImage, hints: OCRHints) async throws -> [[ReadWord]] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try autoreleasepool {
                        let request = VNRecognizeTextRequest()
                        request.recognitionLevel = .accurate
                        request.usesLanguageCorrection = true
                        request.recognitionLanguages = hints.languages.map(\.rawValue)
                        try VNImageRequestHandler(cgImage: image).perform([request])
                        return (request.results ?? []).compactMap { line in
                            line.topCandidates(1).first.map { Self.words(of: $0, in: line) }
                        }
                    }
                })
            }
        }
    }

    private static func words(
        of line: VNRecognizedText, in observation: VNRecognizedTextObservation
    ) -> [ReadWord] {
        line.string.split(whereSeparator: \.isWhitespace).map { word in
            let box = try? line.boundingBox(for: word.startIndex..<word.endIndex)
            return ReadWord(
                text: String(word), box: box?.boundingBox ?? observation.boundingBox
            )
        }
    }

    // MARK: - merge helpers

    /// Add the permissive pass's observations wherever the strict pass
    /// has nothing covering the same text.
    static func merge(
        primary: [TextObservation], secondary: [TextObservation]
    ) -> [TextObservation] {
        var merged = primary
        for candidate in secondary where !merged.contains(where: {
            candidate.box.coversSameText(as: $0.box, verticalThreshold: 0.5)
        }) {
            merged.append(candidate)
        }
        return merged
    }
}
