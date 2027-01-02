# Managing your library

The Library window (⌘2) is a primary surface, not a sidebar. Every conversion lands here automatically. Cover thumbnails, sortable columns, language filter, multi-selection.

## Adding books

- **From a conversion** — every PDF/DOCX/etc. job auto-catalogs on completion.
- **Auto-catalog on editor open** — opening any `.epub` (even one not yet in the catalog) adds it.
- **Drop Word files and other documents** on the Library window — they are converted to EPUB and appear when they are ready.
- **Import existing EPUBs** (⇧⌘I) — multi-select picker. Folders work too (walked recursively). Drag-drop on the Library window accepts both files and folders.

- **Add PDFs as they are** (⇧⌘I, or drop them on the Library window and choose *Keep as PDF*) — no conversion. PDFs in a dropped folder are always added this way. See *PDFs in your library* below.

When an EPUB is imported it is opened, paragraph anchors are injected, the on-device AFM metadata extractor populates title/author/year/publisher/ISBN from the front matter (when Apple Intelligence is enabled and the toggle is on), the chapter classifier labels each `<body>` with the matching `epub:type`, the result is repacked into the configured Books folder, catalogued, and its embedding sidecar is built so library chat sees it immediately.

**Re-imports are idempotent.** Already-imported books short-circuit (file + catalog row + matching sidecar = skip). Mid-batch cancel responds in seconds.

For really big batches, Settings → Conversion → EPUB import → *Skip embedding index build on import* defers the per-book embedding work to a separate bulk-index run.

## PDFs in your library

A PDF you add is copied to the `PDFs` folder in your output folder (or `~/Documents/Humanist Library/PDFs` if you haven't chosen one). Your original stays where it was, and Humanist never changes the PDF file. The **PDFs** row in the sidebar shows them all.

PDFs are covered by library search, collections, and duplicate checks, and they open in the PDF reader. Library chat, topics, and genres still need an EPUB: right-click a PDF → **Convert to EPUB**. The PDF stays in your library beside the EPUB.

A scan that has no text in it can be read and bookmarked, but it can't be searched until it is converted.

## Update Library from Output Folder

File menu — walks the configured output folder and adds any `.epub` files not yet in the catalog. Idempotent on already-cataloged books (skip via file + catalog + sidecar). No fresh copies are made — the file stays where it sits.

## Collections

Durable named groupings ("Foucault corpus", "for the chapter on biopolitics"). Sidebar in the Library window.

- **Right-click any row → Add to Collection ▸** — drop into an existing group or create a new one from the current selection.
- **Click a collection in the sidebar** — filters the table to its members.
- The filter bar swaps "Chat with Selected" for **"Chat with {Collection}"** so the whole group seeds the next chat in one click.

**Auto-generated collections:**

- **Print / Manuscript / Early Print / Digital** — buckets by conversion type.
- **Per author** — one collection per author with 3+ books in your library (threshold configurable).
- **Per genre** — on-device closed-taxonomy AFM classifier covers humanities (Poetry, Drama, Fiction sub-genres, Philosophy, History, Religion, Linguistics, Arts) and technical material (Mathematics, Science sub-genres, Technology, Social Science).

One click in the sidebar header refreshes from existing metadata. The Classify button (`wand.and.stars`) runs the genre classifier on books without a genre stamp.

## Papers

**Window → Find Papers**, or *Find Papers…* in the sidebar, shows new research papers from two lists:

- **Hugging Face Papers** — the past week, day by day, with the papers that have the most votes first.
- **AI Papers of the Week** — DAIR.AI's ten papers a week, each with a summary, for the past four weeks.

Click a paper to read its whole summary, and **Add** to put it in your library. To add several, select them and click **+**. A paper on both lists says so. The few that aren't on arXiv open in your browser instead.

- **What you get** — arXiv's web version made into an EPUB, with its formulas, tables, pictures, notes and references. Click a reference or note number to see it. If arXiv has no web version, the PDF is added as it is; full-text search covers it, but library chat doesn't.
- **Where papers are** — under *Papers* in the sidebar, not in *All Books* or the automatic collections. The files are in the `Papers` folder of your library.
- **Chat** — a new paper is indexed for chat as soon as it is added. If that needs Ollama and Ollama isn't running, the Find Papers window says so. Library chat leaves papers out until you click **Include** at the top of the chat. To ask only papers, right-click *Papers* → **Chat with These Papers**.

### Papers that come by themselves

In Find Papers, choose a list, click the tray button and switch on **Add new papers to my library automatically**.

- **Hugging Face Papers** adds the papers of each day with the most votes, once the day is over: five a day unless you choose another number.
- **AI Papers of the Week** adds all of the week's papers that are on arXiv.
- To get only some subjects, type words or phrases with commas between them. A paper needs one of them in its title, summary or authors.

It starts with the newest day or week, not with everything on the list. Humanist looks twice a day while it is open, adds at most twenty papers at a time, and goes back over the past week if it was closed. New papers are counted next to *Papers* in the sidebar until you open them. One you remove doesn't come back.

One Mac does the adding, and your other Macs get the papers through the shared library. To change which, open the same panel on the other Mac and click **Use This Mac Instead**.

arXiv asks programs to wait between requests, so a paper with many pictures takes a little while. The lists are checked when you open the window, at most every three hours.

## Reading status

Every book is *Not Started*, *Want to Read*, *Reading* or *Finished*. Right-click one or more books → **Reading Status**, or use the button in the reader's toolbar. The sidebar lists the books you are reading, want to read and have finished.

Humanist moves a book to *Reading* by itself when you read on in it. A finished book stays finished, so looking something up in it changes nothing.

## Smart collections

A smart collection fills itself with every book that meets its conditions, such as *Reading status is Not Started*, *Genre is Philosophy* and *First published before 1950*. Choose **+ → New Smart Collection…** at the top of the sidebar. Right-click a smart collection to edit it, delete it, or chat with its books. Deleting it never touches the books.

- **Conditions** can be about reading status, genre, the year of first publication, author, title, language, kind (print, digital, PDF…) and when a book was added. A book has to meet all of them, or any, as you choose.
- **The year** comes from each book's copyright page, and otherwise from the date in the EPUB, which is often that of the e-book. An old work whose edition only names its own date therefore counts as new. The first smart collection about years reads every book once, which takes a while.
- **Genres** have to be there first: the wand button above the collections adds them.

Reading statuses and smart collections are shared between Macs, as marks are.

## Bulk operations

- **Bulk find/replace** — across selected books, via `BulkEditor` over the EPUBs' XHTML resources.
- **Bulk index** — walks every catalog entry and builds (or refreshes) its embedding sidecar against the current backend. Cancellable; per-book failure list shown when done.
- **Duplicates** — *File → Detect Duplicates in Library…* groups books that look like copies of each other and lets you choose which to keep. `humanist-cli library-dedupe` finds files with the same contents.
- **Export** — *File → Export Selected Books…* (⇧⌘E) copies the selected books to a folder.

## Re-scan with current settings

Right-click any catalog row → **Re-scan with Current Settings…**. Probes for the original source PDF (sibling file, configured output root, OPF `<dc:source>`, prior drop paths) and falls through to a file picker when auto-probe fails.

Re-runs the OCR pipeline with the launcher's current toggles and overwrites the existing EPUB, **preserving the catalog row** + your metadata edits + collection memberships. The old EPUB is copied to `<basename>.bak.epub` first for one-click rollback.

## Reading column

Alongside title / language / added / last-opened, every row carries a Reading-progress cell sourced from the reader's per-book `ReadingPositionStore`: *Not started* / *Started* / *Ch. N · 2 d ago*, or *Want to Read* and *Finished* if that is its status. Updates in real time as the reader scrolls.

## Notes and highlights

⌘6, or the highlighter button in the Library toolbar, opens every note, highlight and bookmark you have made, grouped by book with the latest changes first. Search them, or show one kind or one color. Click a mark to open the book there; right-click to edit its note, change its color, copy it or delete it. The Export menu saves the marks that are shown as Markdown.

Marks in books that are no longer in your library are listed too.

## Correct a book's details

Right-click a book and choose **Edit Metadata…** to change its title, author, publisher, year, languages, type or genre. *Look up online…* there asks Open Library and Google Books for the details and a cover.

## Go back to an earlier catalog

Humanist keeps the last 20 copies of the catalog. *File → Restore Library Catalog…* brings one back. This is about the list of books, not the books themselves.

## Find missing files

File menu → **Find Missing Files in Library…**. A book whose file can't be found (deleted, or on a drive that isn't connected) stays in your library marked *File not available*; use this to remove the ones that are gone for good. Walks the catalog, runs `fileExists` and `EPUBPackage.open` against each entry, opens a review sheet listing broken ones (badge: *Missing* or *Won't open*).

Default-checked checkbox per row so users on temporarily-offline volumes can uncheck. Apply removes via the standard `LibraryStore.remove(_:)` so collection memberships clean up alongside.

## Multi-Mac sync

Settings → Conversion → *Share library across machines*. When enabled, `library.json` and `aliases.json` relocate from `Application Support/Humanist/` to `<configured output folder>/.humanist/`. Put that folder on iCloud Drive, Dropbox, or SyncThing and a second Mac reading the same folder sees the same catalog.

**Library entries store a `relativePath`** from the configured root so the same JSON resolves correctly even when the absolute root path differs per machine.

**Embeddings stay machine-local** — each Mac builds its own sidecars. At library scale (tens of GB) iCloud Drive's metadata-coordinated reads made every federated-index rebuild a multi-minute stall.

**Highlights, notes, bookmarks and reading positions are shared too**, for EPUBs and PDFs. Changes are sent a few seconds after you make them, and picked up when you open a book, when Humanist comes forward, and every minute while it runs. If you change the same note on two Macs before they sync, both texts are kept in the note, one after the other. If you delete a highlight on one Mac and edit its note on another, it stays. The most recent reading position wins. Every Mac needs a version of Humanist that shares marks; older versions keep theirs to themselves.

**In-flight claim list** prevents two Macs from converting the same PDF — when one Mac claims a source-hash, the other sees the claim and skips. Stale claims (older than 30 minutes) are automatically reaped.

## Window-switcher chords

- ⌘1 → Converter
- ⌘2 → Library
- ⌘3 → most-recent Editor
- ⌘4 → Queue
- ⌘5 → most-recent Reader
- ⌘6 → Notes and Highlights
- ⌘7 → Writing

Each opens (or reveals if already open) the named window.

## Cite books in Zotero and elsewhere

Select books, right-click and choose *Cite*. You can copy citations in your chosen style, or export the books as **RIS** (Zotero, EndNote, Mendeley) or **BibTeX** (LaTeX, and Zotero too). In Zotero, use *File → Import…* or double-click the file. Humanist reads authors, editors, translators, publisher, year and ISBN from each EPUB, and uses the title and author from the library where you corrected them.
