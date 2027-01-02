# Humanist

Native macOS app (macOS 26+) for turning PDFs and other documents into well-formatted EPUBs you can read, edit, search, and ask questions about. Built for academic content — mathematical formulas, polytonic Greek, mixed-script footnotes, printed tables of contents, figures with captions — but works just as well on contemporary trade books or technical articles.

## Install

Humanist needs **macOS 26 or later on a Mac with Apple silicon**.

**Download.** The [releases page](https://github.com/tcarmody/humanist/releases) has a beta from May 2026, which is well behind this README. Unzip it and drag `Humanist.app` to Applications. It isn't notarized by Apple, so macOS blocks it the first time: try to open it, then go to System Settings → Privacy & Security, scroll to Security, and click *Open Anyway*.

**Build it yourself** to get everything described here. See [Build and run](#build-and-run).

To open an EPUB from Finder, right-click it and choose *Open With → Humanist*. Books stays your default EPUB app unless you change it: select an EPUB, choose File → Get Info, pick Humanist under *Open with*, and click *Change All*.

## What it does

- **Converts almost anything into clean EPUB 3.** Drop PDFs, Word documents, RTF, HTML, ODT, plain text, or Markdown onto the Library or the converter (`⌘1`) and you get a properly-structured EPUB out the other end — real chapter navigation, table of contents, EPUB 3 popup footnotes, figures with captions, italic / bold preservation, semantic `epub:type` labels for front-matter and back-matter sections.

- **Reads scanned books faithfully.** Apple Vision and Tesseract (for Greek, Latin, Hebrew and other scripts it reads better) read every page on your Mac. For harder scans, choose a reader that takes the whole page at once: **Surya 2.5** (on your Mac, free; good with columns and tables), **Claude Sonnet 5.5** (about 4¢ a page; best on hard scripts) or **Gemini 3.5 Flash-Lite** (about ½¢ a page). Two-up scans get auto-split. **Early Print mode** (Sonnet 5.5) handles 15th–18th c. printed books: it modernizes long-s, u/v, i/j and ligatures, preserves period spelling, and covers Roman, Blackletter (Fraktur) and Italic typefaces. **Manuscript mode** (Claude Opus 5.6) handles handwriting with prompts for 16th–17th c. secretary hand (diplomatic transcription, abbreviations expanded in italics), 18th c. round hand, 19th–early 20th c. cursive, and modern handwriting.

- **Gives you a real editor for the result.** Five-pane editor (original PDF, XHTML source, live preview, WYSIWYG, chat) with cross-pane synchronization at page and paragraph granularity. Find / replace across all chapters, formatting toolbar, spell check, footnote manager, chapter split / merge / move / rename with automatic internal-link rewriting, customizable per-book styling, EPUB validation via epubcheck.

- **And a real reader, too.** Opening an `.epub` defaults to a distraction-free reader window — three-column layout (TOC sidebar | reading pane | chat sidebar), scroll *or* paginated layout (CSS-columns; ←/→/space page navigation, "page N / M" indicator), and reading preferences (font face, line spacing, margins, System / Sepia / Dark themes) that live-update without a chapter reload. Position is persisted per-book (resumes at the exact sub-chapter offset you left at; survives reopen and crashes), and the Library window shows a *Reading* column with "Ch. N · 2 d ago"-style status per row. Bookmarks (⌘D), highlights (⌃⌘H), and passages-with-notes are unified in an annotations sidebar with copy-with-citation (⇧⌘C); right-click selected text for the same actions. Find-in-chapter (⌘F). The chat sidebar is the same engine as Library chat, locked to the current book — citations snap the reading pane to the cited paragraph. The Editor is one click away via *Edit Source…* (⌥⌘O); if you save in the Editor while the Reader is open, the Reader shows a "Book changed on disk — Reload" banner instead of silently going stale.

- **Chats with one book or your whole library.** Hybrid retrieval (BM25 keyword + vector embedding + structural-hierarchy + named-entity) finds the right passages; the configured backend composes an answer with clickable citations that **always open the cited book in the reader and snap to the paragraph cited** (regardless of which default surface you've chosen — citations are anchored navigation, not a chrome preference). Markdown formatting in replies, model-suggested follow-up questions you can click to send, long-form synthesis toggle, retrieval-debug surface for diagnosing misfires. Per-book chat also exposes a **pre-reading briefing** (closed-book toolbar glyph): one-shot streamed overview of *what the book is doing*, *the tradition it sits in*, *cross-references you already own*, and *what to watch for* — cross-references are embedding-retrieved from your federated library index (top-40 nearest neighbors, not the full catalog) so the briefing names books actually adjacent to the read. Briefings persist to `~/Library/Application Support/Humanist/Briefings/` so reopening is instant; a Retry button forces a regenerate when the cache should bust.

- **Customizable chat appearance.** Settings → Chat → Appearance has three knobs that apply across all three chat surfaces (editor, library, reader): **font family** (System / Serif — New York on macOS 26), **font size** (Small / Medium / Large / Extra Large), and **color scheme** (Match System / Light / Dark — forces the chat panes regardless of the surrounding window). Changes propagate without a window relaunch.

- **Library-scope chat with first-class navigation.** The library window has its own chat pane that pulls across every indexed book. Cite a passage and one click opens that book in the reader at the cited paragraph. Scope to a selection ("compare these five books on X"), save recurring scopes as named **collections** ("Foucault corpus"), exclude a book that keeps misfiring, or chat against your whole catalog. Bulk-index command pre-builds embeddings for every book in one go. **Tool-use chat** (agentic loop) is wired into both library scope and per-book scope: the model can call `search_library` / `search_topic` / `find_text` (library; the last looks up exact words and phrases in the *Inside Books* index) or `search_book` / `expand_chapter` / `list_chapter_titles` (per-book) mid-conversation to fetch passages it didn't see in the first retrieval pass — same path on Cloud (Sonnet / Haiku) and on Ollama (qwen3.5:9b is the new default; gemma4:26b can't do tool calls).

- **Works from Claude, too.** Settings → Chat → *Claude and other AI apps* connects your library to Claude's desktop app or Claude Code, which can then search and quote your books, with `humanist://` links that open the passage. Access is read only, and the passages found are sent to the app you connect.

- **Topics index.** A library-wide concept rollup ("Topics") lives behind the toolbar tag button (sparkles-style sheet popup) — entity-map inversion across every indexed book surfaces the people / places / works that recur, with per-topic book counts and a one-click jump to the passages where each topic appears. Same data feeds the `search_topic` tool the library chat agentic loop can call.

- **Searches inside every book.** In the Library window, choose *Inside Books* under the search field (or press ⇧⌘L) to find words or an exact "quoted phrase" in the full text of your library. Capitals and accents are ignored, so `μηνιν` finds *μῆνιν*. Click a passage to open the book there with the words highlighted. The index builds in the background, stays on each Mac, and follows new, edited and removed books. `humanist-cli search` does the same from the command line.
- **Keeps PDFs as PDFs, too.** Add a PDF to the library without converting it (`⇧⌘I` or drag it in) and it joins *Inside Books* search and opens in a PDF reader with find, contents, bookmarks (⌘D), highlights (⌃⌘H), notes, and a saved page. The file itself is never changed. Library chat, topics, and genres still need an EPUB, which is one right-click away (*Convert to EPUB*); so does searching a scan that has no text layer.
- **Organizes a personal library.** Every conversion is catalogued. Cover thumbnails, language filter, sortable columns, durable named **collections** as a sidebar, cross-book bulk find / replace, multi-selection that drives both bulk editing and chat scoping. **Auto-generated collections** — Print / Manuscript / Early Print / Digital buckets by conversion type; one per author with 3+ books in your library (threshold configurable); per-genre via an on-device closed-taxonomy AFM classifier covering humanities (Poetry, Drama, Fiction sub-genres, Philosophy, History, Religion, Linguistics, Arts) and technical material (Mathematics, Science sub-genres, Technology sub-genres including Computing, Social Science sub-genres). One click in the sidebar header to refresh from existing metadata; a separate Classify button (`wand.and.stars`) runs the genre classifier on books without a genre stamp. **Import existing EPUBs** (`⇧⌘I`, drag-drop, or a whole folder full of subfolders) that didn't come from a PDF conversion — anchors get injected, on-device AFM extracts title + author from the front matter when Apple Intelligence is available, the book lands in the Books folder, and it joins the federated chat right away. The catalog can also **sync across Macs** via a cloud folder: enable *Share library across machines* in Settings → Conversion and `library.json` + the alias dictionary move into `<output folder>/.humanist/`. Both Macs see the same books, same custom vocabulary, same per-book metadata + collection memberships. Embedding sidecars stay machine-local — each Mac builds its own — but a per-source-hash claim list on the shared catalog stops two Macs from converting the same Input/ PDF simultaneously. Auto-catalog on editor-open means every EPUB you open joins the library automatically.

- **Runs entirely offline if you want.** Private mode is the default: Vision, Tesseract and, if you install it, Surya 2.5 read everything on your Mac. With Apple Intelligence turned on, chapter labels and book details are worked out on your Mac too. A local chat backend (Ollama) keeps the chat pane on-device as well.

- **Cloud reading when you want it.** Turn on Cloud mode, choose a page reader and set the most one book may cost ($10 unless you change it). Each queue row shows an estimate before you convert. When a book reaches its limit, the rest of its pages are read on your Mac. Half-price batches are a per-book choice.

- **Four embedding backends for chat retrieval.** Apple's on-device `NLEmbedding` (default; free; offline), Ollama (local; better quality on technical text), Voyage AI (cloud; best on academic English), and Google's `gemini-embedding-2` (cloud; best on multilingual / classical-script content). Each backend's API key has its own Test Connection button.

- **Produces a stack of output formats from one conversion.** EPUB, plain text, Markdown, self-contained HTML, DOCX, and a searchable PDF (your original with an invisible OCR text overlay — Cmd+F searchable, no visual change). All siblings stay in sync when you save edits.

- **Scriptable from the shell.** `humanist-cli convert / compare / validate` — same engines as the app, no GUI surface required. Useful for CI checks, batch jobs, or "run this on every PDF in the folder while I'm at lunch." On macOS 26+ in `--private` mode, the CLI has the same on-device chapter labels and book details as the app.

- **Embeds the file-system tools you'd need anyway.** PDF Join / Split, EPUB Join / Split, side-by-side EPUB diff, epubcheck wrapper. All under File Tools without needing to open an editor window.

## Inputs

| Format | Path |
|---|---|
| `.pdf` | Full OCR pipeline — scan detection, OCR, chapters, EPUB build |
| `.txt` `.md` `.rtf` | Text ingest — paragraph detection, heading + emphasis preservation, direct EPUB build |
| `.docx` `.doc` `.odt` `.html` | Attributed-text ingest — heading styles, bold/italic from font traits, direct EPUB build |
| `.epub` | Library import — paragraph-anchor injection + cataloging + embedding sidecar (no re-OCR) |
| Folder | Queues every supported file inside |

## What the PDF pipeline does

Each PDF job runs through:

- **Two-up scan detection** — facing-page scans get auto-split with a confirmation prompt.
- **Language auto-detect** — `NLLanguageRecognizer` samples body pages and overrides the picker when confident.
- **Pre-flight cost estimate** — Cloud-mode jobs show the likely cost before you click Convert.
- **Embedded-text trust scoring** — clean text layers pass through untouched; broken `ToUnicode`, mojibake, or language-mismatched layers trigger full re-OCR.
- **Reading on your Mac** — Apple Vision, or Tesseract for the languages it reads better. Columns, running heads and footnotes are worked out from where the lines are on the page.
- **Whole-page reading** (optional) — one model reads the page and returns structured text. Surya 2.5 runs on your Mac; Claude Sonnet 5.5 and Gemini 3.5 Flash-Lite run in the cloud, four pages at a time. Pages with good built-in text aren't sent. A page the model refuses or fails on is read on your Mac, and the summary says how many.
- **Reflow** — joins lines into paragraphs, repairs hyphenation across lines and pages, and normalizes typography (ligatures, dashes, smart quotes).
- **Figure extraction** — pictures placed in the PDF are taken from where the PDF puts them; on scans, Humanist looks for large inked areas outside the text. A large picture on the first page becomes the cover.
- **Code and callout boxes** — listings keep their line breaks and indentation as `<pre><code>`, and code words inside sentences become `<code>`. In born-digital PDFs this is measured from character spacing, on-device and free; for scans it needs a whole-page cloud reader, which also keeps note, tip, warning, and sidebar boxes as `<aside>`.
- **Table extraction** — Apple's document reader finds the tables on scanned pages, except in Greek, Latin, and other languages that go to Tesseract. Whole-page readers return tables themselves. They become proper `<table>` markup with headers and merged cells.
- **Footnote linking** — EPUB 3 popup notes: `<aside epub:type="footnote">` + `<a epub:type="noteref">`, so e-readers pop them up in place.
- **Printed contents page** — in Cloud mode, when the PDF has no bookmarks, one Haiku call turns the printed table of contents into chapter titles and navigation.
- **Chapter labels** — Apple Intelligence labels each section with `epub:type`, on your Mac. Turn it off with *Organize books with Apple Intelligence* in Settings → AI.
- **Book details** — title, author, year, publisher and ISBN are read from the front matter, by one Haiku call in Cloud mode or by Apple Intelligence on your Mac, and written to the OPF.
- **Italic/bold preservation** — per-word font attributes from Tesseract, Vision flags, and typographic heuristics flow through the full cascade to the output XHTML.
- **Facing-page bilingual detection** — Loeb Classical Library style editions (verso = classical original, recto = English translation) are auto-detected post-OCR via Unicode-script ratios for Greek / Hebrew, a Latin function-word fingerprint, and `NLLanguageRecognizer` for everything else. Each page anchor gets a `data-facing-page` attribute pointing to its partner so spreads stay linked in the EPUB. Conservative thresholds (≥80% alternation, classical L1 only) — auto-detect doesn't fabricate bilinguals. The launcher's *Per-job overrides* has a **Facing-page bilingual** toggle that relaxes the gates for edge cases (modern-language bilinguals, alternation broken by footnotes); CLI parity via `--force-bilingual-facing-page`.

## Outputs

Every conversion produces:

| File | Description |
|---|---|
| `<basename>.epub` | Primary output — EPUB 3 with full nav, figures, tables, footnotes |
| `<basename>.txt` | Plain-text sibling — flat paragraphs, footnotes in a per-chapter Notes section |
| `<basename>.md` | Markdown sibling — headings, GFM tables, `[^N]:` footnote definitions |
| `<basename>.html` | Self-contained HTML5 sibling — inline CSS, opens in any browser without unzipping |
| `<basename>.docx` | Microsoft Word OOXML — opens in Word, Pages, Google Docs |
| `<basename>.searchable.pdf` | Source PDF with an invisible OCR text overlay — Cmd+F searchable, no visual change |

The launcher splits sibling outputs into two toggles: **`.txt + .md`** (cheap, on by default) and **`.html + .docx`** (heavier, off by default). All siblings are regenerated whenever you save the EPUB in the editor. An optional **configurable output folder** (Settings → Conversion) routes each format into its own subfolder (`Books/`, `Searchable PDFs/`, `Text Files/`, `Markdown/`, `HTML/`, `Word Documents/`). Settings → Conversion also holds **Conversion defaults** — toggles that seed the launcher's per-conversion switches (cloud page reading, Force OCR, Private mode, Save log, sibling formats) each session; per-session changes in the launcher don't persist back. The same folder also gets an `Input/` subfolder used by the optional **auto-scan** feature: enable *Automatically scan Input folder for new PDFs* in Settings → Conversion and any PDF you drop into `Input/` while Humanist is running is enqueued with those defaults — same code path as a drag-drop conversion. The scanner skips PDFs that match an existing catalog entry's source-hash, PDFs the user has explicitly tombstoned via the remove dialog's *Trash & Don't Re-scan Source* button, and PDFs another Mac is currently converting (via the in-flight claim list on the shared catalog). The conversion queue can be paused / resumed any time from the launcher toolbar; a *Start paused on launch* preference in Settings → Conversion → Queue lets you keep the queue quiescent until you explicitly resume each session. `Scripts/auto-scan-input.sh` is the headless companion for cron / launchd setups; it walks the same folder via `humanist-cli` and reads the same defaults from `defaults read com.humanist.macos humanist.conversion.default*`.

## Editor

Every produced EPUB opens in a five-pane editor:

| Pane | Key | Description |
|---|---|---|
| Original | ⌃⌘1 | PDF source, synced to the source cursor via page anchors |
| Source | ⌃⌘2 | XHTML markup in CodeMirror — formatting toolbar, find/replace, spell check |
| Preview | ⌃⌘3 | Live rendered EPUB preview, auto-updates on save |
| WYSIWYG | ⌃⌘4 | Contenteditable WebView rendered with the book's own CSS — formatting toolbar, syncs with Source on save |
| Chat | ⌃⌘5 | Per-book chat with hybrid retrieval — see [Chat-with-book](#chat-with-book) below |

**Source pane** features:
- Formatting toolbar: Bold, Italic, Code, Sup/Sub, H1–H3, Blockquote, Lists, HR, Link, Language tag, Smart Quotes
- Format / Insert / Edit / View menus with full keyboard shortcut coverage
- Find in all files (cross-chapter search + replace, ⇧⌘F)
- Spell check with per-book alternatives dictionary
- Go to Line, Special Character picker

**Chapter management:**
- Split / Merge / Move Up / Move Down / Rename Chapter (with automatic internal link rewriting)
- Drag-and-drop reorder in the sidebar
- Regenerate Table of Contents
- Footnote Manager — scans for unlinked `<sup>N</sup>` callsites, matches against end-of-chapter definitions, applies EPUB 3 noteref/aside markup
- Chapter Manager — spine overview with `epub:type` picker and reorder controls

**Other editor tools:**
- Proofread Against Scan — reads each page of the original again with two engines, and steps through the words they dispute with the scan enlarged beside each one. Checked pages are remembered in the EPUB
- Re-OCR Current Page — reads one page again with Apple Vision, Tesseract or Surya 2.5. Pictures stay, notes the reader finds are linked, and paragraphs that run over a page break keep the lines on the other page
- Re-OCR All Pages — the same for the whole book; pages you have edited are left alone
- Correction Trail — in books converted by earlier versions, review / apply / revert the suggestions of a cleanup pass that has since been removed
- Validate EPUB (`epubcheck` wrapper)
- Customize Style (per-book font, size, and theme stored in `book.css`)
- Equalize Panes / visible pane dividers
- Save-on-close dialog when the document has unsaved changes

## Reader

Opening an `.epub` (Library double-click, File → Open, drag-drop, Recents) routes to the reader scene by default; the editor is reachable via the reader's *Edit Source…* (⌥⌘O) action or the Window menu's *Show Editor* (⌘3). Settings → **Reader** has a *Double-click opens books in* picker to flip the default to **Source Editor** instead — applies to every open path that goes through `OpenRouter.open` (so library double-click and File → Open stay consistent). The reader is its own window class (*Show Reader* — ⌘5) with sibling per-URL window-reuse semantics, so opening the same book twice reveals the existing window.

**Layout:**

- Three-column `NavigationSplitView` — **TOC sidebar** (parsed `nav.xhtml`, clickable; sub-chapter scroll inside a chapter as well) | **reading pane** (WKWebView with the book's own CSS) | **chat sidebar** (collapsible, on by default; toggle with ⌥⌘C).
- **Scroll layout** (default) or **paginated layout** (⌥⌘P toggles) — paginated uses CSS multi-column to lay out one viewport-sized page at a time; ←/→/space page nav, "page N / M" indicator.
- **Sidebar tabs** — *Contents* (TOC) and *Marks* (annotations list, grouped + counted). Tab choice and collapse state persisted per `@AppStorage` so a user who lives in the annotations list stays there on reopen.

**Reading preferences** (toolbar popover, ⌃⌘A; live-updates without chapter reload):

- Font face — Serif (Iowan Old Style → Hoefler → Georgia), New York, Sans-serif (San Francisco / Helvetica Neue), Monospace (SF Mono / Menlo)
- Font size, line spacing (1.2×–2.2×), margin width (0–8em)
- Theme — System / Sepia / Dark

**Position persistence:**

- Reading position is keyed by EPUB content-hash, stored at `Application Support/Humanist/ReadingPositions/<sha256>.json`. Survives Library purges; non-library opens resume too.
- Records chapter + sub-chapter scroll fraction (and page index in paginated mode), debounced ~500 ms.
- The Library window's **Reading** column reads the same store and shows three states per row: *Not started*, *Started*, or *Ch. N · 2 d ago*-style status with chapter + abbreviated relative time.

**Annotations** (all keyed by content hash; sidecar at `Application Support/Humanist/Annotations/<sha256>.json`):

- **Bookmarks** (⌘D) — chapter + nearest paragraph anchor, no selection required.
- **Highlights** (⌃⌘H) — span wrapped around the selection in one of five colors (yellow, green, blue, pink, purple; the toolbar's *Highlight Color* menu sets it for new highlights in both readers); restored on chapter reload via the persisted text + char-offsets (text match first, offsets second so minor edits don't strand the highlight).
- **Passages** — a highlight with a note attached; gets an additional underline accent and persists the note alongside.
- **Annotations sidebar** — per-chapter rows with kind icon, preview text, jump-to action; right-click *Highlight Color* / *Add Note…* / *Edit Note…* / *Delete* on any row.
- **Right-click in the reading pane** — when text is selected, the WKWebView's context menu adds *Highlight* / *Highlight Color* / *Add Note…* / *Copy with Citation* above the system items; on a highlight, it offers its color, its note, and *Remove Highlight*. *Add Note…* creates the highlight and opens the note editor immediately, so selection → passage with note is one gesture.

**Links and notes:**

- A click on a note mark shows the note in a pop-up over the page, also when the notes are in another file of the book. *Go to Note* opens it in place; Esc or a click elsewhere closes it.
- Links to other chapters open them, and web links open in your browser.
- *Back* (⌘[) returns to where you were before a link, a contents entry, a mark or a search.

**Find:**

- ⌘F searches the whole book, starting from where you are, and shows which match you are on and how many there are ("3 of 128"). ⌘G / ⇧⌘G go to the next and previous one, across chapters. Capitals, accents and curly quotes don't matter. Esc closes the bar and *Back* returns to where you started.

**Related Passages** (⌥⌘R):

- Select a paragraph to list where your other books discuss the same thing, compared by meaning with the library chat's index. A click opens the book at the passage. No chat model is called; with Apple's or Ollama's embeddings it runs on your Mac.

**Copy with Citation** (⇧⌘C):

- Copies the selection with its source in Chicago, MLA or APA style: author, title, translator, publisher, year, and the page of the printed book where the EPUB marks its pages (otherwise the chapter). *Cite* in the Library exports books for Zotero (RIS) or as BibTeX.

**Chat sidebar — current book only:**

- Same `BookChatViewModel` + retrieval pipeline as the editor's chat pane, locked to `.currentBook` scope (no scope picker, no exclusion row, no federated-index status — those stay in the Library window's chat). Citation chips snap the reading pane to the cited spine index + paragraph anchor.
- **Full chrome parity** with the editor and library chat surfaces: long-form synthesis toggle, pre-reading briefing, pop-out to dedicated `book-chat` window (read and chat side-by-side), retrieval-debug toggle, export, clear. Chat appearance (font / size / theme) follows the same `@AppStorage` keys as the other surfaces — change in Settings and all three update without relaunching.

## Chat-with-book

Each editor's chat pane and the dedicated library chat window share one engine. Hybrid retrieval combines four signals via reciprocal rank fusion:

- **BM25** — keyword precision over chapters
- **Vector embeddings** — semantic recall across paragraphs (four backend choices: Apple `NLEmbedding`, Ollama, Voyage AI, Gemini)
- **Hierarchical structure** — when the query mentions a chapter or section title, paragraphs in that scope get boosted
- **Named entities** — Apple `NLTagger` over every paragraph; querying a person / place / org boosts paragraphs that mention it. User-editable alias dictionary covers terms NER misses (medieval scribal abbreviations, classical names, etc.)

**Chat surfaces:**

- **Per-book chat** (`⌃⌘5` in the editor) — scoped to the open EPUB. A scope picker flips between "Current book" and "Whole library" without leaving the editor.
- **Library chat** (`⌘2` to show the Library, `⌘/` to reveal its chat pane) — first-class corpus chat. Citations carry the book + chapter, and one click opens the cited book in a new editor window. Multi-selection in the library table feeds a "Chat with Selected (n)" action that scopes the next session to those rows.

**Per-conversation features (full chrome parity across editor / library / reader):**

- **Markdown formatting** in replies (bold, italic, headings, lists, code, blockquotes, fenced code blocks)
- **Suggested follow-ups** — model emits 2-3 next questions; one click sends as the next user turn
- **Long-form synthesis toggle** — switches the system prompt + lifts maxTokens for a few-paragraph essay-shaped reply when the question warrants it
- **Pre-reading briefing** (per-book surfaces only) — closed-book glyph streams a one-shot briefing; embedding-retrieved cross-references; persisted to disk so reopening is instant; Retry button regenerates
- **Pop out to window** — `macwindow.badge.plus` opens the chat in the dedicated `book-chat` / `library-chat` window scene (smoother on long transcripts; the embedded pane stays put)
- **Export transcript** — `square.and.arrow.up` writes the conversation as Markdown with resolved citations to the clipboard
- **Clear transcript** — trash icon wipes the persisted transcript for this surface
- **Your own notes** — ask "What have I marked about memory?" and library chat looks through your highlights and notes (Settings → Chat turns this off)
- **Ask each book separately** — the split-square button gives one answer per book in place of a blend, for the books selected or the eight closest
- **Per-book exclusion** — right-click any citation chip to remove that book from the rest of the conversation
- **Retrieval debug surface** — toggle to show why each paragraph was picked (BM25 rank, embedding rank, hierarchy / entity matches)
- **Persistent transcripts** — per-book and library transcripts persist independently across sessions

**Answering backends** — pick one in Settings → Chat → Book Chat:

- **Cloud (Haiku 5.5)** — fast, cheap (~$0.01/query at typical scope)
- **Cloud (Sonnet 5.5)** — better synthesis on comparative questions (~$0.17/query)
- **Local (Ollama)** — on your Mac. Settings → Chat lists the installed models with what they can do, and suggests others that suit the Mac's memory, with a download button. Models with tool use can search again while they answer; the others answer from the first retrieval. The default is **gemma4:12b-mlx**. The suggestions are a short list kept by hand in `Sources/AI/LocalChatSuggestion.swift`; `Scripts/time-local-models.py` measures candidates for it.

## Library

The library window is a primary surface, not a sidebar. Every conversion lands here automatically. Cover thumbnails per row, sortable by title / language / added / last-opened, language filter, multi-selection.

- **Collections sidebar** — durable named groupings ("Foucault corpus", "for the chapter on biopolitics"). Right-click any row → *Add to Collection ▸* to drop it into an existing group or create a new one from the current selection. Click a collection in the sidebar to filter the table to its members; the filter bar swaps "Chat with Selected" for "Chat with {Collection}" so the whole group seeds the next chat in one click.
- **Add Books to Library…** (`⇧⌘I`) — multi-select picker brings existing `.epub` files into the catalog; folders work too (walked recursively for `.epub` descendants), and drag-drop on the Library window accepts both files and folders. Each source is opened, `<p>` paragraph anchors are injected where missing, the on-device AFM metadata extractor populates `<dc:title>` / `<dc:creator>` / `<dc:date>` / `<dc:publisher>` / ISBN from the front matter when Apple Intelligence is available (ISBN goes in as a separate `<dc:identifier>urn:isbn:…</dc:identifier>` so the package's unique-identifier stays untouched), the on-device chapter classifier labels each `<body>` with the matching `epub:type` (preserving any publisher-set label), the result is repacked into the configured Books folder (or `~/Documents/Humanist Library/Books/`), catalogued, and its embedding sidecar is built so library chat sees it immediately. Re-runs short-circuit on already-imported books (file + catalog row + matching sidecar = skip the whole pipeline); mid-batch cancel responds in seconds. For really big batches (hundreds–thousands of books), Settings → Conversion → EPUB import has a *Skip embedding index build on import* toggle that defers the per-book embedding work to a separate overnight bulk-index run.
- **PDFs in the library** — *Add Books to Library…* and drag-drop also take PDFs. For a dropped PDF, Humanist asks whether to convert it or keep it; in folders they are kept. Each kept PDF is copied to `<output folder>/PDFs/` (or `~/Documents/Humanist Library/PDFs/`) and catalogued as it is; the sidebar's **PDFs** row lists them. A PDF and an EPUB made from it are separate entries, not duplicates. Highlights and notes are kept in `Annotations/<sha256>.json`, never written into the file.
- **Bulk find / replace** across selected books — runs through `BulkEditor` over the EPUBs' XHTML resources.
- **Bulk index** for the chat embeddings — walks every catalog entry and builds (or refreshes) its sidecar against the user's chosen backend, with cancellable progress and per-book failure list.
- **Re-scan with current settings** — right-click any catalog row → *Re-scan with Current Settings…*. Probes for the original source PDF (sibling, configured output root, OPF `<dc:source>`, prior drop paths) and falls through to a file picker when nothing auto-resolves. Re-runs the OCR pipeline with the launcher's current toggles and overwrites the existing EPUB, preserving the catalog row + your metadata edits + collection memberships. The old EPUB is copied to `<basename>.bak.epub` first for one-click rollback.
- **Papers** — *Window → Find Papers* lists new research papers from Hugging Face and DAIR.AI's *AI Papers of the Week*. Pick some, and Humanist makes EPUBs from arXiv's web versions, with formulas, tables and pictures, or adds the PDF when there is none. They have their own section and stay out of library chat unless you include them.
- **Reading status and smart collections** — books are *Not Started*, *Want to Read*, *Reading* or *Finished* (right-click a row, or the reader's toolbar), and reading on in a book moves it to *Reading*. **Smart collections** fill themselves from conditions: status, genre, year of first publication (read from the copyright page), author, title, language, kind and date added. Both sync between Macs.
- **Writing projects** — *Window → Show Writing* (⌘7) is for writing an essay or a book: an outline with synopses, status and word targets, a text editor with real footnotes that shows one section or the whole draft as one text, earlier versions of each section, and the books, highlights and notes gathered for it. Citations of library books and other sources become Chicago notes, full the first time and short after that, with a bibliography that follows the text. A book has numbered parts and chapters, front matter, a title page and contents. Exports to EPUB and Word, imports Word files with headings and footnotes, matches a bibliography to the library, limits search and chat to a project's books, and syncs between Macs.
- **Reading column** — alongside title / language / added / last-opened, every row carries a Reading-progress cell sourced from the reader's per-book `ReadingPositionStore`: *Not started* / *Started* / *Ch. N · 2 d ago*. Updates in real time as the reader scrolls.
- **Find Missing Files…** (File menu) — books whose file can't be found stay in the library marked *File not available*; this is where you remove the ones that are gone for good. It walks the catalog, runs `fileExists` and `EPUBPackage.open` against each entry, and opens a review sheet listing the broken ones (badge: *Missing* or *Won't open*, with the error message for unopenable files, last-opened date, full path). Default-checked checkbox per row so users on temporarily-offline volumes can uncheck and keep their entries. Apply removes via the standard `LibraryStore.remove(_:)` so collection memberships clean up alongside.
- **Embedded chat pane** (`⌘/` to toggle) — see [Chat-with-book](#chat-with-book).
- **Opens where you left off** — the windows that were open when you quit, or else the Library. A book opened from Finder comes up alone.
- **Window-switcher chords** — `⌘1` to `⌘6` reveal Converter / Library / most-recent Editor / Queue / most-recent Reader / Notes and Highlights.

## File Tools

Four file-system utilities that work without opening any editor window:

- **PDF Join** — concatenate N PDFs into one
- **PDF Split** — extract page ranges into separate PDFs
- **EPUB Join** — merge N EPUBs, each source under its own subdirectory
- **EPUB Split** — split one EPUB into chapter-range parts

## Command-line interface

A second executable target — `humanist-cli` (currently 1.2.0) — exposes the same Pipeline and EPUB modules as a scriptable shell tool. Same engines, same conversion quality, no GUI surface.

```sh
Scripts/install-cli.sh        # build and copy to ~/.local/bin; needs the same tools as the app

humanist-cli convert paper.pdf                                # default → paper.epub
humanist-cli convert paper.pdf -f md                          # markdown only
humanist-cli convert book.pdf -f epub,md,html,docx -o ./out
humanist-cli convert paper.docx -f md                         # DOCX → MD, bypasses OCR
humanist-cli convert book.pdf --private                       # no cloud calls
humanist-cli compare old.epub new.epub                        # paragraph-level diff
humanist-cli compare-corpus --dir <corpus> --limit 3          # quality-regression harness
humanist-cli validate book.epub                               # epubcheck wrapper
humanist-cli library-dedupe                                   # content-hash dedupe report
humanist-cli clear-outdated --backend gemini --apply          # delete sidecars off the current backend
humanist-cli reindex --backend gemini --limit 5               # headless rebuild via BookSidecarBuilder
```

`--claude-page-ocr` reads whole pages with Claude, `--spending-limit` caps what a book may cost, and `--private` makes no cloud calls. API key reads from `$ANTHROPIC_API_KEY`. JSON output mode (`--json`) for CI / scripts. Long-running `reindex` / `clear-outdated` cycles are safe to wrap in `caffeinate -i` so the Mac doesn't idle-sleep mid-job. Full reference at [Sources/HumanistCLI/README.md](Sources/HumanistCLI/README.md).

## Setup wizards

Tesseract (libtesseract + libleptonica + transitive image-format dylibs + eng/grc/lat/heb traineddata) is **bundled inside the .app** as of 2026-05-15 — ~19 MB added to the bundle in exchange for "drag to /Applications, it works." The dylibs are weak-linked, so the app boots even if a bundle is shipped without them. No Homebrew required for the default OCR path.

External dependencies that *are* installed by the user on first launch via in-app wizards (kept out of the bundle for size or licensing reasons):

- **Surya 2.5** (~1.5 GB) — optional engine that reads whole pages on the Mac, for scans with columns or tables. It lives in `~/Library/Application Support/Humanist/Surya 2.5` and runs its model in its own copy of `llama.cpp`. Pick it in the launcher's *OCR Engine* menu (or `humanist-cli convert --surya-2.5`); the first time, a sheet shows the install command. On 45 scanned test pages it got 3.7% of characters wrong, against 36% for Apple Vision on its own. It can write a wrong digit or repeat a passage without warning. The model is free for personal use, research and companies under $5M; larger ones need a licence from Datalab.
- **Additional Tesseract languages** — eng/grc/lat/heb ship bundled; other languages (Arabic, Chinese, Japanese, Korean, Sanskrit, Coptic, Syriac, etc.) can be added via `brew install tesseract-lang` and Humanist picks them up automatically once the data is on disk.
- **Ollama and a chat model** (8 to 20 GB) — local chat backend. Optional; the chat pane defaults to Cloud (Haiku). *Settings → Chat* lists and downloads models; *Set Up Local Chat…* there walks through installing Ollama.

Each wizard mirrors the same three-step flow: install the package manager (Homebrew / uv / Ollama), install the dependency, verify. Live streamed install output, contextual error messages, and a "Skip" option that's always honored.

## Privacy posture

**Private mode is the default.** Everything runs locally (Vision, Tesseract, Surya 2.5, Apple Intelligence) and no data leaves your machine.

Cloud models are used for conversion only when you set Settings → AI → Mode to Cloud and add an Anthropic or Google key in Settings → API Keys (stored in the macOS Keychain). The spending limit is the most one book may cost. Chat has its own choice of model in Settings → Chat, and Voyage and Gemini can be chosen there to index books.

## Build and run

You need:

- A Mac with Apple silicon and macOS 26 or later.
- **The full Xcode, version 26 or later**, from the App Store. Open it once so it can finish installing. The Command Line Tools alone aren't enough: they stop with `FoundationModelsMacros not found`.
- [Homebrew](https://brew.sh) and its Tesseract. Without it the build stops with `tesseract/capi.h file not found`. The second package adds Greek, Latin and Hebrew:

```sh
brew install tesseract tesseract-lang
```

Then, from the repository folder:

```sh
Scripts/run-app.sh          # build, sign for this Mac, and open build/Humanist.app
```

You don't need an Apple developer account. To keep the app, drag `build/Humanist.app` to Applications.

To run the tests:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

`Scripts/run-app.sh` is the only supported launch path. `swift run` / `swift build` produce a bare binary without the bundled `Resources/` directory — the editor's CodeMirror source pane and Surya 2.5 won't load.

### Cloud-mode setup (optional)

1. Get an Anthropic API key from <https://console.anthropic.com>.
2. Open Settings (⌘,) → **API Keys** and paste the key. It's stored in the macOS Keychain. For Gemini, get a key from <https://aistudio.google.com> and paste it in the same place.
3. In Settings → **AI**, set **Mode** to Cloud, choose the **page reader** and set the **spending limit**.
4. In the launcher's *OCR Engine* menu, pick Claude or Gemini for the books you want read in the cloud, then drop a PDF on the launcher. The queue row shows the likely cost before it starts.

Claude reads a 300-page scan for about $12 and Gemini 3.5 Flash-Lite for about $1.60, or half that as a batch. With the default $10 limit, a long scan read by Claude finishes on your Mac.

### Chat embedding setup (optional)

The default embedding backend is Apple's on-device `NLEmbedding` — free, offline, no setup. To upgrade:

- **Voyage AI** (best on academic English) — get a key at <https://voyageai.com>; paste under Settings → Chat → Voyage. Test Connection button runs a one-token probe.
- **Gemini Embedding 2** (best on multilingual / classical-script content) — get a key at <https://aistudio.google.com>; same pattern. Matryoshka output (truncate to 768 / 1536 / full ~3072 dim) for storage / quality tradeoffs.
- **Ollama embeddings** — pull `embeddinggemma-2:270m` (the default; Google's EmbeddingGemma 2) or another embedder; paste the model tag under Settings → Chat.

## Source layout

```
ocr/
├── Package.swift
├── Sources/
│   ├── Humanist/                    SwiftUI app — launcher, editor, library, settings, file tools, setup wizards
│   │   ├── Editor/Chat/             31 files: per-book + library chat (with agentic tool-use loop), BM25 + embedding +
│   │   │                             hierarchy + entity indexes, Topics rollup, alias dictionary, follow-up parser,
│   │   │                             Markdown rendering, retrieval debug, briefing service + persistent store
│   │   ├── Reader/                  Distraction-free reader window — TOC + reading pane + chat sidebar
│   │   └── Library/                 Library window (browser + bulk index + chat pane)
│   ├── HumanistCLI/                 `humanist-cli` executable — convert/compare/validate from the shell
│   ├── Document/                    Canonical IR — Book / Chapter / Block / InlineRun / Footnote
│   ├── PDFIngest/                   PDFKit rendering, embedded-text scoring, two-up detection, language profiler
│   ├── OCR/                         OCREngine protocol — Vision, Tesseract, embedded-text gap-filler
│   ├── Layout/                      Surya 2.5 connection + picture detection
│   ├── Pipeline/                    Orchestration: source → OCR → reflow → chapters → EPUB + siblings + DOCX
│   │                                Includes shared protocol-conforming engines (Cloud + on-device)
│   ├── EPUB/                        Book IR → EPUB 3 zipfile; XHTML / nav / OPF writers; in-memory editor model;
│   │                                differ + validator
│   └── AI/                          28 files: Anthropic + Ollama + Voyage + Gemini + Apple Foundation Models clients,
│                                    streaming + agentic-loop wire shapes, embedding backends, settings, key stores
├── Tests/                           1600+ unit tests across 151 test files
├── Resources/
│   └── codemirror/                  Vendored CodeMirror 5 for the editor's source pane
├── Sidecars/
│   └── surya2/sidecar.py            Surya 2.5 whole-page OCR, model in llama.cpp
├── BundleAssets/
│   ├── Info.plist
│   └── Humanist.entitlements
└── Scripts/
    ├── build-app.sh                 swift build + assemble .app + sign
    ├── run-app.sh                   build + open
    └── build-icon.sh
```

### Per-EPUB sidecars

Humanist writes editor-only JSON files inside `META-INF/` alongside the standard EPUB structure:

| Path | Purpose |
|---|---|
| `com.humanist.pagemap.json` | Per-page anchor → chapter file map. Drives PDF/source/preview alignment commands. |
| `com.humanist.paragraph-map.json` | Per-paragraph anchor → PDF page + bbox. Drives paragraph-level Re-OCR + finer source/preview sync. |
| `com.humanist.correction-trail.json` | Written by earlier versions only: suggestions of the removed cleanup pass, for the correction-trail review sheet. |
| `com.humanist.proofread.json` | Pages checked with Proofread Against Scan, each with a fingerprint of its text, so a page that changes counts as unchecked again. |
| `com.humanist.parsed-toc.json` | Haiku-parsed printed TOC + inferred page offset. Used for nav.xhtml chapter hrefs. |

Standard EPUB readers ignore unknown `META-INF` files, so these round-trip through other tools cleanly.

### Application Support sidecars

Editor / chat state that's user-scoped rather than book-scoped lives outside the EPUB at `~/Library/Application Support/Humanist/`:

| Path | Purpose |
|---|---|
| `Chats/<sha256>.json` | Per-book chat transcript, keyed by canonical EPUB path. |
| `Chats/library.json` | Library chat transcript (one per user). |
| `Briefings/<sha256>.json` | Per-book cached pre-reading briefing (Markdown + generation timestamp + model identifier). Loaded synchronously on sheet reopen; user-invalidated via the Retry button. |
| `Embeddings/<uuid>.json` | Per-book embedding sidecar — paragraph vectors + hierarchy index + entity index, keyed by library entry UUID. |
| `Covers/<uuid>.jpg` | Per-entry cover override (when the user has replaced the EPUB's bundled cover). |
| `aliases.json` | Per-library alias dictionary for entity retrieval. |
| `library.json` | Library catalog. |
| `Search/passages.sqlite` | Full-text search index. Safe to delete; it's rebuilt from the books. |
| `snapshots/library-*.json` | Rolling pre-save snapshots of the catalog (20 latest, ≥60 s apart). |
| `queue.json` | Conversion queue snapshot. |

Storing chat / embedding state outside the EPUB keeps the file portable (a copy you give to someone else doesn't carry your chat history) and avoids re-zipping the EPUB on every save.

**When *Share library across machines* is enabled** (Settings → Conversion), `library.json` and `aliases.json` relocate to `<configured output folder>/.humanist/` so a second Mac sharing that folder via iCloud Drive / Dropbox / SyncThing reads the same catalog. Library entries store a `relativePath` from the configured root, so the same JSON resolves correctly even when the absolute root path differs per machine. `Embeddings/`, `Covers/`, `snapshots/`, per-book chat transcripts, and the queue snapshot all stay machine-local — at library scale (tens of GB of embedding sidecars) iCloud Drive's metadata-coordinated reads made every federated-index rebuild a multi-minute stall, so each Mac builds + caches its own indexes from the shared catalog. Marks and reading positions are shared as one file per book and Mac under `.humanist/Reading/`, so no two Macs write the same file; each Mac keeps its own full copy in Application Support and merges the others into it. The catalog also carries an in-flight claim list (`{sourceHash, hostName, claimedAt}`) so two Macs sharing the Input/ folder can't both start converting the same PDF — the second Mac sees the claim and skips.

## Plans

[PLANS.md](PLANS.md) tracks remaining work in detail with a top-of-doc Sequencing section anchoring priorities to current drivers. The history below includes passes that were removed on 2026-12-29. Shipped this cycle in addition to everything above: **R-Briefing** (per-book pre-reading briefing with embedding-retrieved top-K cross-references against the federated library index, hardened "ONE book is the subject" framing so local models stay book-focused, on-disk caching at `Application Support/Humanist/Briefings/<sha256>.json` with Retry as the explicit invalidator, backend-aware routing through `ChatBackend` so Ollama users get a local briefing without `missingAPIKey`), **R-Chat-Parity** (full chrome parity across editor / library / reader chat surfaces — closed-book briefing glyph, pop-out-to-window, retrieval-detail, export, clear-transcript, all live in all three; chat appearance — font family / size / color scheme — shared via `@AppStorage` keys so a Settings change updates all surfaces without relaunching), **R-Citation-Open-Reader** (citation links from any chat surface force-open in the reader at the cited paragraph anchor regardless of the default-surface picker; reader observes `humanistOpenAtParagraph` and consumes a pending-jump on `load()` so the snap survives a cold book load), **R-Chat-Cross-Corpus Phases 1–3** (`LibraryConceptGraph` rollup over the entity index; Topics sidebar moved to a `sparkles`-style sheet popup behind the toolbar tag button; `Concepts` → `Topics` user-facing rename including the `search_topic` tool wire-name; `search_topic` agentic-loop tool in library chat), **R-Chat-Agentic** (per-book agentic loop with `search_book` / `expand_chapter` / `list_chapter_titles` on Cloud and Ollama; library chat's `search_library` / `search_topic` tools on both; default Ollama model bumped to qwen3.5:9b for tool-call support), **EPUBImporter idempotence fix** (File → Update Library from Output Folder no longer creates `<stem> (2).epub` duplicates when the source already sits at the canonical destination — the suffix-loop is short-circuited via a `base.canonicalForFile == source.canonicalForFile` check), **CLI sidecar lifecycle** (`humanist-cli clear-outdated --backend <choice>` deletes sidecars off the current backend; `humanist-cli reindex --backend <choice>` rebuilds via `BookSidecarBuilder`; both honor `--limit`, dry-run by default for clear-outdated). Older work shipped this cycle: library chat performance (embeddings off iCloud → local disk, on-disk federated-index cache, packed-Float32 binary sidecar format), auto-scan / multi-Mac coordination (source-hash tombstones, in-flight claims to prevent two Macs converting the same PDF, source-hash backfill covering converted PDFs + legacy imports), chapter splitting (TOC-driven splitter with title-matching primary path that survives ambiguous page offsets, ratio-based level-override in the heuristic splitter for Part/Chapter hierarchies), R-Library-Rescan (re-scan an existing catalog row with the launcher's current settings, preserving manual title edits + collection memberships, with `.bak.epub` rollback), queue UX (always-visible Pause/Resume + a "Start paused on launch" preference), the library window's empty-state explainer for collection∩search misses, R-Library-Chat-Plus Tier 2 (citation + conversation export), L-Foundation-Models Phase 2.5 (on-device post-OCR cleanup), R-EPUB-Import coherence pass (text-node-only path), U-HIG-Pass (full Mac HIG / Liquid Glass conformance audit), Q-Hard-Captures Tier 1 (italic-skip, Vision-backfill batch, refused-fallback surface), T-Real-Corpus (`humanist-cli compare-corpus` regression harness), R-Split-Filename-Sanity (bounded chapter-split filename growth), R-Library-Dedupe (content-hash dedupe at import + scan, plus `humanist-cli library-dedupe`), P-Page-Provider-Choice (Gemini 2.5 Flash + Gemini 3 Flash preview alongside Claude Sonnet for page OCR; per-provider key store), P-Doc-OCR-Cascade (Google Cloud Vision `DOCUMENT_TEXT_DETECTION` as Stage 2.5 between Tesseract and Claude), Q-Refusal-Rate (per-page refusal classification — refused / empty / api-error — with provider tag, surfaced in stats panel + claude-pages.txt header), **P-Bundled-Tesseract** (libtesseract + libleptonica + 13 transitive image-format dylibs + eng/grc/lat/heb traineddata bundled inside the .app via weak-linked dylibs with `@rpath` resolution against `Contents/Frameworks/`; app boots even when dylibs are absent thanks to a `dlsym(RTLD_DEFAULT)` runtime gate, so Homebrew is no longer load-bearing for the default OCR path), **P-Bilingual-FacingPage Phase (a)** (Loeb Classical Library style facing-page bilingual detection via Unicode-script ratios for Greek/Hebrew + Latin function-word fingerprint + NLR; each page anchor gets a `data-facing-page` attribute pointing to its partner; per-book *Facing-page bilingual* override in the launcher's Per-job overrides for edge cases), and **R-Reader** (full distraction-free EPUB reader — three-column scene with TOC sidebar + reading pane + chat sidebar; scroll *and* paginated layouts; reading preferences popover with font face / line spacing / margins / theme; per-content-hash position persistence with sub-chapter scroll fraction; bookmarks + highlights + passages-with-notes via a unified `AnnotationStore` sidecar; copy-with-citation at paragraph granularity; right-click context menu with Highlight / Add Note… / Copy with Citation; edit-reader staleness banner when the editor saves over an open book; Library *Reading* column; *Find Missing Files in Library…* maintenance tool that flags missing or unopenable EPUBs with per-row review). Active items:

- **P-Bilingual-FacingPage Phase (b)** — parallel chapter-tree reorganization. With Phase (a) shipped, a confirmed-bilingual book could emit two parallel chapter sequences in one EPUB (original-text spine + translation spine), a dual-tree TOC in nav.xhtml, and a "Jump to Facing Translation" editor command. Ship-or-revise after evaluating Phase (a)'s detected-bilingual rate on real Loeb material.
- **R-Appearance Phase 2** — reader appearance customization on the same `@AppStorage` keys the chat surfaces already use. Inject font-family / font-size / color-scheme CSS into the reader's WKWebView so a single Settings change cascades through every reading surface. Phase 1 (chat) shipped; Phase 2 sketched in PLANS.
- **R-Library-Migrate** — Settings wizard to move library.json + snapshots/ + Covers/ between locations (local ↔ cloud, or cloud → cloud). Embeddings stay local per Mac.
- **L-Foundation-Models Phase 3** — on-device printed-TOC parsing.
- **R-Library-Chat-Plus Tier 2 remainder** — pinned passages, ask-each-book mode.
- **R-Chat-Agentic follow-ups** — cloud streaming during tool rounds (Ollama side shipped; cloud attempt reverted pending SSE trace logging + synthetic-event tests); `list_books_by_author` + `expand_paragraph_context` library tools.
- **Q-Hard-Captures Tier 2/3** — code-block preservation, layout-aware figure caption snapping, polytonic Greek accuracy lift.
- **Distribution polish** — Developer ID cert, notarization, DMG, GitHub Releases. See [RELEASES.md](RELEASES.md).
- **R-Help Phase 2** — native Apple Help Book bundle so Help Viewer.app handles ⌘? with Spotlight-indexable search. Phase 1 (in-app Markdown + WKWebView, shipped `3dce0d5`) covers the content side; Phase 2 is the build-step wiring.

Phase 9 (RTL / Hebrew / Syriac / Coptic) is deferred indefinitely — corpus doesn't justify the bidi-rendering and per-script accuracy lifts.
