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
/// gap-filler.
public struct VisionOCREngine: OCREngine, WordReader {
    public init() {}

    public func recognize(image: CGImage, hints: OCRHints) async throws -> OCRResult {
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

        let primary = try await pass1
        let secondary = try await pass2

        let merged = Self.merge(
            primary: primary.observations, secondary: secondary.observations
        )

        let mean: Double
        if merged.isEmpty {
            mean = .nan
        } else {
            mean = merged.map(\.confidence).reduce(0, +) / Double(merged.count)
        }
        let text = merged.map(\.text).joined(separator: "\n")
        return OCRResult(text: text, meanConfidence: mean, observations: merged)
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
