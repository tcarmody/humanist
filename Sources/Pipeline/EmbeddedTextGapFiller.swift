import Foundation
import CoreGraphics
import OCR
import PDFIngest

extension TextObservation {
    /// A line of the PDF's own text layer.
    init(_ line: EmbeddedTextExtractor.Line, confidence: Double) {
        self.init(
            text: line.text, confidence: confidence, box: line.box,
            source: .embedded, fixedPitch: line.fixedPitch
        )
    }
}

/// Compare-don't-replace merge of Vision OCR observations and the PDF's
/// embedded text layer.
///
/// Strategy: trust Vision wherever it produced an observation; fall back
/// to the embedded text layer only for lines Vision missed entirely.
/// "Missed" means no Vision observation overlaps the embedded line both
/// vertically and horizontally; such a line is added as a
/// synthetic observation tagged `source: .embedded`.
///
/// We deliberately do NOT do fuzzy text matching — Vision's text
/// content is treated as authoritative inside its observation regions.
/// This keeps Vision's OCR quality (which the user has confirmed beats
/// the embedded layer on this corpus) intact, while recovering the
/// occasional line Vision drops on the floor.
struct EmbeddedTextGapFiller {
    /// Two boxes "vertically overlap" if the overlapping height is at
    /// least this fraction of the smaller box's height. 0.5 = they
    /// share at least half a line vertically.
    var verticalOverlapThreshold: CGFloat = 0.5

    func fill(
        visionObservations: [TextObservation],
        embeddedLines: [EmbeddedTextExtractor.Line]
    ) -> [TextObservation] {
        guard !embeddedLines.isEmpty else { return visionObservations }

        var merged = visionObservations
        for line in embeddedLines {
            if Self.isCovered(embedBox: line.box, by: visionObservations,
                              threshold: verticalOverlapThreshold) {
                continue
            }
            // Synthetic confidence: neither Vision-confident nor obviously
            // wrong.
            merged.append(TextObservation(line, confidence: 0.5))
        }
        return merged
    }

    /// True if any Vision observation covers the same text as the
    /// embedded line. The widths may differ (Vision can return a line
    /// in pieces, or one piece spanning more), but they must overlap:
    /// a line at the same height in the other column doesn't count.
    static func isCovered(
        embedBox: CGRect,
        by visionObs: [TextObservation],
        threshold: CGFloat
    ) -> Bool {
        visionObs.contains {
            embedBox.coversSameText(as: $0.box, verticalThreshold: threshold)
        }
    }
}
