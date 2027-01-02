# Writing Projects

A writing project holds an essay or a book: its outline of parts, chapters and sections, the text of each, and the sources gathered for it. Open the window with *Window → Show Writing* (⌘7).

## Start a project

*New Project*, below the list of projects, makes an empty one or starts from a Word file. To start from Google Docs, download the document as *Microsoft Word (.docx)* first. Scrivener and Ulysses can export Word files too.

When you import a file, Humanist takes its headings as the outline. You choose:

- **Import**: the whole file, or one part of it, such as the chapter summaries of a book proposal.
- **Make sections from**: how many levels of headings become sections. Lower headings stay in the text.
- **Use the text as**: the draft itself, or synopses of what you will write.

You can also import a file into a project you have, or inside the selected section. Emphasis, quotations, lists, links and notes are kept. Pictures and comments are not, and the window tells you what it leaves out.

## Work on the outline

- Add sections with **+**, or right-click a section to add one after or inside it.
- Drag a section to move it with everything inside it. It takes the level of the section it is dropped in front of. *Move* in the toolbar moves it up, down, inside the one above, or out (⌃⌘ and an arrow key).
- Moving and deleting can be undone with ⌘Z.
- The number beside a section counts its words and those of the sections inside it. Notes don't count. With a word target it shows both.
- The inspector on the right has the synopsis, status, word target and sources of the section you are writing in. *Project* shows the author, the target and the progress of the whole.

## Write

Select a section to write in it. It is shown with everything inside it, so a chapter is one continuous text, and *Whole Draft* at the top of the outline is the whole book. The titles in the text are those of the outline: change one in either place. An empty section shows its synopsis until you write.

- The bar above the text has paragraph styles (⌥⌘0 to ⌥⌘4), **bold**, *italic*, underline and more, links (⌘K) and footnotes (⌥⌘F).
- A footnote is written in a small box below its number. Escape returns to the text. Click a number to open its note again.
- At the start of a paragraph, type `- ` for a list, `1. ` for a numbered one, `> ` for a quotation or `# ` for a subheading. Tab moves a list item in, ⇧Tab out.
- Quotation marks, dashes (`--`) and ellipses are set as you type. Press Delete right after to have what you typed.
- Text pasted from Word keeps its footnotes, and text from Google Docs its formatting.
- Deleting text never deletes a section. Do that in the outline.
- *Find* (⌘F) searches what is shown, with its titles and notes, and can replace.
- *Focus* (⇧⌘F) hides everything but the text. Font and size are at the right of the bar and only for the screen.

## Cite sources

Humanist writes notes and the bibliography in Chicago style. A citation is tied to its source, so the first note gives the whole reference and later ones the short form, and that changes by itself when you move or delete sections.

- *Cite a Source* (⌥⌘C) opens a list of the project's sources. Type an author or title to find any book in your library, add the page and press Return. In the text this makes a footnote; in an open footnote the citation goes where the cursor is, so you can write around it.
- Right-click a source beside the text and choose *Cite…*, or *Quote and Cite* for a highlight. That puts the passage in quotation marks, or sets it off if it has a hundred words or more, and fills in the page if the book says where its pages are.
- Click a citation in a note to change its source or page. Hold ⌘ and click to open the book there.
- *Bibliography*, at the end of the outline, lists what you cite. *Edit…* corrects how a source is written in notes and in the list. For books you gathered from a bibliography of your own, Humanist keeps your wording.

Humanist works out the notes for articles and chapters from your reference, so look those over. The year of a library book is often that of the e-book.

## Nothing gets lost

Humanist saves as you type. It also keeps:

- **Earlier versions** of a section, from before the first change of each day and before much is deleted. *Earlier Versions…* in the inspector shows what changed since and brings one back. There you can also keep the present text under a name, for example before sending it to someone.
- **A daily copy** of each project, for the last 30 days you worked on it. Right-click the project and choose *Open Daily Copy*. It opens as a project of its own.

## Gather sources

- In the library, right-click a book (or several selected ones) and choose *Add to Writing Project*, then the project or one of its sections. Do the same with a highlight or note in *Notes and Highlights*, or in the reader's list of marks.
- *Add → Note* writes a note of your own.
- *Add → References from a Word File…* reads a bibliography, one reference to a paragraph, and matches it to your library by title and author. References to books you don't have stay in the list, marked *Not in your library*.
- Right-click something you gathered to open it, move it to another section or remove it. Removing it here never changes the book or your marks.

The project's books also appear in the library's sidebar under *Writing Projects*. Choose the project there and titles, *Inside Books* search and library chat all keep to its books.

## Ask and check while you write

Both are in the inspector, beside *Section* and *Project*. Neither can change your draft.

**Chat** answers questions about the section you are in, or about the whole draft: what is missing, which notes you haven't used, what speaks against you. It knows the outline, the synopses, the text and what you gathered, and looks for passages in the project's books. *Answer from* widens that to the whole library. Click a source below an answer to open it there, or right-click it and choose *Cite in Draft…*. *Keep as Note* puts an answer with the notes of the section. Chat uses the model chosen in *Settings → Chat*, the same as for books and the library. With a cloud model, the text you ask about is sent to it with your question. With a local one (Ollama), your draft stays on your Mac.

**Check** compares the quotations in the selected section, or in the whole draft, with the books they are from. It reads the books on your Mac and asks no model. It lists:

- quotations that differ from the book, and in which words
- quotations that aren't in the book they cite, or that are on another page, if the book says where its pages are
- quotations without a citation, and the book of the project they are from
- highlights you haven't quoted and sources you haven't cited

It compares words, not punctuation or capitals. Words you left out with an ellipsis or changed in square brackets count as right. Between quotation marks it takes four words or more, since shorter ones are mostly terms. It can't read PDFs, and numbers that stand in the book but not in your quotation are passed over, because they may be note or page numbers.

## Make it a book

*Project* in the inspector says whether the project is written as an **essay** or a **book**. Until you choose, it is a book from a word target of 40,000 on.

In a book, what is at the top of the outline is a chapter, and the chapters are numbered in the outline and in what you export. The numbers follow when you move something. Humanist reads some titles by itself: *Introduction*, *Preface*, *Conclusion*, *Appendix* and the like have no number, *Part One* is a part, and the chapters inside it count on from the part before. *In the book* in the inspector changes what a section is:

- **Chapter** and **Part** have a number, which is left out if the title says it already.
- **Without a Number** is for an introduction or a conclusion.
- **Page without a Title** is for a dedication or an epigraph. It gets a page of its own before the contents.

An exported book has a title page with your name, a list of contents, and every chapter on a new page with its notes counted from 1. In Word the pages are numbered, and Word keeps count of the chapters, so the numbers stay right if you move one there. If Word asks to update the fields when it opens the file, answer *Yes*, and it fills in the page numbers of the contents. If you import the file again, the contents are left out.

## Export

*Export* saves the whole project or one section as a Word file, with real headings and footnotes, or as an EPUB to read on any device or in Humanist. Google Docs, Scrivener and Ulysses open the Word file too. For sections without text you can include the synopsis, only the title, or leave them out. Citations become ordinary text in the notes, and the bibliography follows the text if you want it.

An EPUB gets a cover. Humanist makes one from the title and your name, in a design and color you choose, or you can use a picture of your own: choose *Picture* or drop one on the cover. It is kept with the project for the next export and shared with your other Macs. *None* leaves the cover out.

## Two Macs

With *Share library across machines* on in Settings, projects sync through the same folder as the library. Changes to different things are combined; if both Macs changed the same title or synopsis, the later change counts. If both Macs changed the text of the same section, both versions are kept, the section is marked with a triangle, and you choose which to keep.
