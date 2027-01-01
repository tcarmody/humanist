import Foundation
import XCTest
@testable import Writing

final class CitationTests: XCTestCase {

    private func check(
        _ reference: String, _ note: String, _ short: String, _ entry: String? = nil,
        line: UInt = #line
    ) {
        let forms = SourceForms(reference: reference)
        XCTAssertEqual(forms.note, note, line: line)
        XCTAssertEqual(forms.short, short, line: line)
        if let entry { XCTAssertEqual(forms.entry, entry, line: line) }
    }

    func test_notesFromReferences() {
        check(
            "Ong, Walter J. Orality and Literacy: The Technologizing of the Word. London: Methuen, 1982.",
            "Walter J. Ong, *Orality and Literacy: The Technologizing of the Word* (London: Methuen, 1982)",
            "Ong, *Orality and Literacy*",
            "Ong, Walter J. *Orality and Literacy: The Technologizing of the Word*. London: Methuen, 1982."
        )
        check(
            "Foucault, Michel. Discipline and Punish: The Birth of the Prison. Translated by Alan Sheridan. 2nd ed. New York: Vintage, 1995.",
            "Michel Foucault, *Discipline and Punish: The Birth of the Prison*, trans. Alan Sheridan, 2nd ed. (New York: Vintage, 1995)",
            "Foucault, *Discipline and Punish*"
        )
        check(
            "Binder, Amy J., and Jeffrey L. Kidder. The Channels of Student Activism. University of Chicago Press, 2022.",
            "Amy J. Binder and Jeffrey L. Kidder, *The Channels of Student Activism* (University of Chicago Press, 2022)",
            "Binder and Kidder, *Channels of Student Activism*"
        )
        check(
            "Smith, Ann, Bo Jones, and Simone de Beauvoir, eds. What Is Reading? Chicago: Press, 2001.",
            "Ann Smith et al., eds., *What Is Reading?* (Chicago: Press, 2001)",
            "Smith et al., *What Is Reading?*"
        )
        check(
            "The Epic of Gilgamesh. Translated by Andrew George. London: Penguin, 1999.",
            "*The Epic of Gilgamesh*, trans. Andrew George (London: Penguin, 1999)", "*Epic of Gilgamesh*"
        )
        check(
            "Fitzgerald, F. Scott. The Great Gatsby. New York: Scribner, 1925.",
            "F. Scott Fitzgerald, *The Great Gatsby* (New York: Scribner, 1925)", "Fitzgerald, *Great Gatsby*"
        )
        check(
            "King, Martin Luther, Jr. Why We Can’t Wait. New York: Harper, 1964.",
            "Martin Luther King Jr., *Why We Can’t Wait* (New York: Harper, 1964)", "King, *Why We Can’t Wait*"
        )
        check(
            "Plato. Phaedrus. Translated by R. Hackforth. Cambridge: Cambridge University Press, 1952.",
            "Plato, *Phaedrus*, trans. R. Hackforth (Cambridge: Cambridge University Press, 1952)", "Plato, *Phaedrus*"
        )
    }

    func test_notesForOtherKinds() {
        check(
            "Dittmar, Emily L., and Ann Smith. “Reading on Paper: A Study.” Reading Research 54, no. 1 (2017): 40–60. https://doi.org/10.1/x.",
            "Emily L. Dittmar and Ann Smith, “Reading on Paper: A Study,” *Reading Research* 54, no. 1 (2017):",
            "Dittmar and Smith, “Reading on Paper”",
            "Dittmar, Emily L., and Ann Smith. “Reading on Paper: A Study.” *Reading Research* 54, no. 1 (2017): 40–60. https://doi.org/10.1/x."
        )
        check(
            "Goody, Jack, and Ian Watt. “The Consequences of Literacy.” In Literacy in Traditional Societies, edited by Jack Goody, 27–68. Cambridge: Cambridge University Press, 1968.",
            "Jack Goody and Ian Watt, “The Consequences of Literacy,” in *Literacy in Traditional Societies*, ed. Jack Goody (Cambridge: Cambridge University Press, 1968)",
            "Goody and Watt, “Consequences of Literacy”"
        )
        check(
            "Carr, Nicholas. “Is Google Making Us Stupid?” The Atlantic, July 2008.",
            "Nicholas Carr, “Is Google Making Us Stupid?” *The Atlantic*, July 2008",
            "Carr, “Is Google Making Us Stupid?”"
        )
        check(
            "Smith, Ann. “Margins.” PhD diss., Yale University, 2010.",
            "Ann Smith, “Margins” (PhD diss., Yale University, 2010)", "Smith, “Margins”"
        )
    }

    func test_harderReferences() {
        check(
            "Bell, Ann K., Bo Lu, Jill K. Stone, and Cara Dean. “Title.” Journal 3, no. 1 (2001): 1–9. (Confirm.)",
            "Ann K. Bell et al., “Title,” *Journal* 3, no. 1 (2001):", "Bell et al., “Title”",
            "Bell, Ann K., Bo Lu, Jill K. Stone, and Cara Dean. “Title.” *Journal* 3, no. 1 (2001): 1–9."
        )
        check(
            "X, Malcolm, with Alex Haley. The Autobiography of Malcolm X. New York: Grove Press, 1965.",
            "Malcolm X with Alex Haley, *The Autobiography of Malcolm X* (New York: Grove Press, 1965)",
            "X, *Autobiography of Malcolm X*"
        )
        check(
            "Bell, Ann. Signs. Translated by D. W. Smith Jr. Press, 1958.",
            "Ann Bell, *Signs*, trans. D. W. Smith Jr. (Press, 1958)", "Bell, *Signs*"
        )
        check(
            "Bell, Ann. “On Numbers.” Proceedings of the Society, ser. 2, 42 (1937): 230–65.",
            "Ann Bell, “On Numbers,” *Proceedings of the Society*, ser. 2, 42 (1937):", "Bell, “On Numbers”"
        )
        check(
            "Bell, Ann. “Signs.” Translated with notes by Bo Lu. Journal 4 (1990): 3–9.",
            "Ann Bell, “Signs,” translated with notes by Bo Lu, *Journal* 4 (1990):", "Bell, “Signs”",
            "Bell, Ann. “Signs.” Translated with notes by Bo Lu. *Journal* 4 (1990): 3–9."
        )
        check(
            "Lund, Ann. Paper Cities. 2nd ed. Translation revised by Bo Lu. New York: D. D. Harbour, 1999.",
            "Ann Lund, *Paper Cities*, 2nd ed., translation revised by Bo Lu (New York: D. D. Harbour, 1999)",
            "Lund, *Paper Cities*"
        )
        check(
            "Lund, Ann. “A Visit from Cara Dean, Esq.” Journal 2 (1990): 1–3.",
            "Ann Lund, “A Visit from Cara Dean, Esq.,” *Journal* 2 (1990):", "Lund, “Visit from Cara Dean, Esq.”"
        )
        check(
            "Bell, Ann. Signs. Revised by Bo Lu. Yale U. Press, 1990.",
            "Ann Bell, *Signs*, revised by Bo Lu (Yale U. Press, 1990)", "Bell, *Signs*"
        )
        check(
            "Bell, Ann. “Margins.” PhD diss., Yale University, 2010. (Add pages.)",
            "Ann Bell, “Margins” (PhD diss., Yale University, 2010)", "Bell, “Margins”",
            "Bell, Ann. “Margins.” PhD diss., Yale University, 2010."
        )
    }

    func test_pages() {
        XCTAssertEqual(Citation.tidied(" pp. 45-46 "), "45–46")
        XCTAssertEqual(Citation.tidied("chap. 3"), "chap. 3")
        let forms = SourceForms(note: "A, “B,” *C* 1 (2010):", short: "A, “B”", entry: "")
        XCTAssertEqual(forms.spans(isFirst: true, pages: "4").map(\.text), ["A, “B,” ", "C", " 1 (2010): 4"])
        XCTAssertEqual(forms.spans(isFirst: true, pages: "").last?.text, " 1 (2010)")
        XCTAssertEqual(forms.spans(isFirst: false, pages: "4").map(\.text), ["A, “B”, 4"])
        XCTAssertEqual(DraftSpan.marked(#"*M\*A\*S\*H* a\b"#), [DraftSpan("M*A*S*H", .italic), DraftSpan(#" a\b"#)])
    }

    func test_booksFromTheLibrary() {
        let forms = SourceForms(
            title: "Discipline and Punish", authors: [.init(full: "Michel Foucault", inverted: "Foucault, Michel", family: "Foucault")],
            translators: [.init(full: "Alan Sheridan", inverted: "Sheridan, Alan", family: "Sheridan")], made: "Vintage, 1995"
        )
        XCTAssertEqual(forms.note, "Michel Foucault, *Discipline and Punish*, trans. Alan Sheridan (Vintage, 1995)")
        XCTAssertEqual(forms.entry, "Foucault, Michel. *Discipline and Punish*. Translated by Alan Sheridan. Vintage, 1995.")
        XCTAssertEqual(ReadReference.shortTitle("The Work of Art in the Age of Mechanical Reproduction"), "Work of Art")
        XCTAssertEqual(ReadReference.shortTitle("The Printing Press as an Agent of Change"), "Printing Press")
        XCTAssertEqual(ReadReference.shortTitle("The Order"), "The Order")
        XCTAssertEqual(ReadReference.shortTitle("What We Talk About When We Swim"), "What We Talk About")
        XCTAssertEqual(ReadReference.shortTitle("What Is It Like to Swim?"), "What Is It Like")
        XCTAssertEqual(ReadReference.shortTitle("Swimming and the Otter’s Tail"), "Swimming and the Otter’s Tail")
    }

    func test_storingACitation() throws {
        let book = UUID()
        let text = [DraftBlock(.paragraph, [
            DraftSpan("Power"),
            .note([[DraftSpan("See "), .cite(Citation(book, pages: "20–21 & n", text: "Foucault, Discipline")), DraftSpan(".")]]),
        ])]
        XCTAssertEqual(try DraftJSON.decode(try DraftJSON.encode(text)), text)
        let page = SectionText(text).page(title: "One")
        XCTAssertEqual(try SectionText(page: page).blocks, text)
        // An older version sees a link and its words.
        XCTAssertTrue(String(decoding: page, as: UTF8.self).contains(">Foucault, Discipline</a>"))
        XCTAssertEqual(text.wordCount, 1)
    }

    func test_firstAndLaterNotesAndTheBibliography() throws {
        let ong = UUID(), smith = UUID(), unused = UUID()
        var project = WritingProject(title: "Book", by: "a")
        XCTAssertTrue(project.setForms(SourceForms(reference: "Ong, Walter J. Orality and Literacy. London: Methuen, 1982."), of: ong, by: "a"))
        project.setForms(SourceForms(reference: "Éluard, Ann. Margins. Paris: Press, 1990."), of: smith, by: "a")
        XCTAssertFalse(project.setForms(SourceForms(reference: "Éluard, Ann. Margins. Paris: Press, 1990."), of: smith, by: "a"))
        let other = ProjectMaterial(.source, for: nil, bookID: unused, quote: "x", by: "a")
        project.add(other)
        project.setForms(SourceForms(reference: "Zed, Al. Last. Rome: Press, 1991."), of: unused, by: "a")
        func note(_ id: UUID, _ page: String) -> DraftSpan { .note([[.cite(Citation(id, pages: page)), DraftSpan(".")]]) }
        let text = [DraftBlock(.paragraph, [note(ong, "3"), note(smith, ""), note(ong, "9")])]
        let notes = text.withCitations(from: project.sources)[0].spans.map { $0.note?[0].map(\.text).joined() }
        XCTAssertEqual(notes, [
            "Walter J. Ong, Orality and Literacy (London: Methuen, 1982), 3.",
            "Ann Éluard, Margins (Paris: Press, 1990).", "Ong, Orality and Literacy, 9.",
        ])
        XCTAssertEqual(project.bibliography(of: text.citations).map(\.id), [smith, ong])
        XCTAssertEqual(project.bibliography(of: text.citations).map(\.count), [1, 2])
        XCTAssertEqual(project.bibliography(of: text.citations, isComplete: true).map(\.id), [smith, ong, unused])

        // The user's own wording comes first, on the other Mac too.
        var copy = try JSONDecoder().decode(WritingProject.self, from: JSONEncoder().encode(project))
        XCTAssertEqual(copy, project)
        project.setOwnForms(SourceForms(note: "A", short: "B", entry: "C"), of: ong, by: "a")
        copy.merge(project)
        XCTAssertEqual(copy.sources[ong]?.forms.short, "B")
        copy.setOwnForms(nil, of: ong, by: "b")
        project.merge(copy)
        XCTAssertEqual(project.sources[ong]?.forms.short, "Ong, *Orality and Literacy*")
    }

    func test_theBibliographyInWord() throws {
        let parts = WordWriter.parts(
            [DraftBlock(.paragraph, "Text.")], title: nil, author: nil,
            bibliography: [DraftSpan.marked("Ong, Walter. *Orality*. 1982.")]
        )
        let text = try XCTUnwrap(parts.first { $0.path == "word/document.xml" }?.text)
        XCTAssertTrue(text.contains(">Bibliography</w:t>"))
        XCTAssertTrue(text.contains("<w:pStyle w:val=\"Bibliography\"/>"))
        XCTAssertTrue(text.contains("<w:i/></w:rPr><w:t xml:space=\"preserve\">Orality</w:t>"))
        let styles = try XCTUnwrap(parts.first { $0.path == "word/styles.xml" }?.text)
        XCTAssertTrue(styles.contains("w:hanging=\"720\""))
        XCTAssertNotNil(try? XMLDocument(data: Data(styles.utf8)))
    }

    func test_aProjectFromBeforeCitations() throws {
        let project = WritingProject(title: "Book", by: "a")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as? [String: Any])
        json["sources"] = nil
        XCTAssertEqual(try JSONDecoder().decode(WritingProject.self, from: JSONSerialization.data(withJSONObject: json)), project)
    }

    func test_aFirstNameIsNotEnoughForAMatch() {
        let hume = References.Book(id: UUID(), title: "Essays", author: "David Hume")
        let inverted = References.Book(id: UUID(), title: "Essays", author: "Hume, David")
        XCTAssertNil(References.book(for: "Hall, David D. Ways of Writing. Essays. 2008.", in: [hume, inverted]))
        XCTAssertNotNil(References.book(for: "Hume, David. Essays. 1742.", in: [hume]))
        let guin = References.Book(id: UUID(), title: "The Dispossessed", author: "Le Guin, Ursula K.")
        XCTAssertNotNil(References.book(for: "Le Guin, Ursula K. The Dispossessed. 1974.", in: [guin]))
    }
}
