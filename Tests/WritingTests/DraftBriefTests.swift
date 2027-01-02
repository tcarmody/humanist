import Foundation
import Writing
import XCTest

final class DraftBriefTests: XCTestCase {

    func test_theBriefOfASection() {
        var project = WritingProject(title: "On Bridges", by: "a")
        let water = project.add("Water", synopsis: "Rivers forget.", by: "a")
        let inner = project.add("Floods", under: water, by: "a")
        let stone = project.add("Stone", synopsis: String(repeating: "long ", count: 100), by: "a")
        let book = UUID()
        project.add(ProjectMaterial(.source, for: nil, bookID: book, quote: "Ong, Walter J. Orality. London, 1982.", by: "a"))
        project.setForms(SourceForms(note: "Walter J. Ong, *Orality*", short: "Ong, *Orality*", entry: "x"), of: book, by: "a")
        project.add(ProjectMaterial(.mark, for: water, bookID: book, title: "Orality", quote: "The river has no memory at all of us.", by: "a"))
        project.add(ProjectMaterial(.mark, for: inner, bookID: book, title: "Orality", quote: "Nobody crosses twice.", by: "a"))
        project.add(ProjectMaterial(.note, for: water, text: "Ask about ferries", by: "a"))
        project.add(ProjectMaterial(.note, for: stone, text: "Elsewhere", by: "a"))
        let texts = [water: [DraftBlock(.paragraph, [
            DraftSpan("He says \u{201C}the river has no memory\u{201D}"),
            .note([[.cite(Citation(book, pages: "12")), DraftSpan(".")]]), DraftSpan(" and stops."),
        ])], inner: [DraftBlock(.paragraph, "Floods came.")], stone: [DraftBlock(.paragraph, "Granite.")]]

        let brief = DraftBrief(of: project, part: water, texts: texts)
        XCTAssertEqual(brief.subject, "Water. Rivers forget.")
        for wanted in [
            "- Water (9 words) [THE SECTION ASKED ABOUT]: Rivers forget.", "  - Floods (2 words)",
            "no memory\u{201D} [note: Ong, Orality, 12.] and stops.", "## Floods\nFloods came.",
            "(quoted in the draft): \u{201C}The river has", "(not quoted yet): \u{201C}Nobody",
            "The user's note: Ask about ferries",
        ] { XCTAssertTrue(brief.text.contains(wanted), wanted) }
        XCTAssertFalse(brief.text.contains("Granite"))
        XCTAssertFalse(brief.text.contains("Elsewhere"))

        XCTAssertEqual(project.gathered(for: nil, texts: texts).map(\.isUsed), [true, true, false, false, false])
        // A long draft gives the beginning of every section.
        let long = DraftBrief(of: project, part: nil, texts: [
            water: [DraftBlock(.paragraph, String(repeating: "water ", count: 2000))],
            stone: [DraftBlock(.paragraph, String(repeating: "stone ", count: 2000))],
        ], limit: 1000)
        XCTAssertLessThan(long.text.count, 2500)
        XCTAssertTrue(long.text.contains("stone stone"))
        XCTAssertTrue(long.text.contains("isn't shown"))
    }
}
