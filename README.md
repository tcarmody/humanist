# Humanist

A native Mac app for people who work with books. It reads, annotates and organizes EPUBs and PDFs, searches inside every book you own, answers questions with citations you can click, turns scans and documents into clean EPUBs, and gives you a place to write with your sources beside the text.

It is built for scholarly material: polytonic Greek, footnotes, tables, formulas, early print and handwriting. It works just as well on an ordinary paperback.

- **Needs** macOS 26 or later on a Mac with Apple silicon.
- **Private by default.** Pages are read on your Mac. Cloud models are optional and use your own API key. See [Privacy](#privacy).
- **Free and open source**, under the [MIT License](LICENSE).

## Install

**Build it yourself** to get everything described here. See [Build and run](#build-and-run).

**Or download the beta.** The [releases page](https://github.com/tcarmody/humanist/releases) has one from May 2026. It is well behind this README. Unzip it and drag `Humanist.app` to Applications. Apple hasn't notarized it, so macOS blocks it the first time: try to open it, then go to System Settings → Privacy & Security, scroll to Security, and click *Open Anyway*.

To open an EPUB from Finder, right-click it and choose *Open With → Humanist*. Books stays your default EPUB app unless you change that in Finder's *Get Info*.

## What it does

### Read

- EPUBs open in a quiet reader with contents, your marks and a chat beside the page. Scroll or turn pages, and choose the font, spacing, margins and a page that matches the app's theme, or Sepia or Dark.
- Highlight in five colors, write notes, and bookmark. *Notes and Highlights* (⌘6) lists the marks from all your books.
- Footnotes open in a pop-up over the page. Find (⌘F) covers the whole book.
- *Copy with Citation* (⇧⌘C) gives the source in Chicago, MLA or APA style, with the printed page where the book marks its pages.
- *Related Passages* (⌥⌘R) shows where your other books discuss the same thing.
- *Compare with Another Edition…* puts two editions or translations side by side, passage by passage.
- PDFs have a reader of their own, with the same highlights, notes and bookmarks. Humanist never changes the PDF.

### Organize

- Drop EPUBs, PDFs, Word files or whole folders on the Library. Humanist fills in titles and authors where it can, and finds duplicates and missing files.
- Group books in collections you make, smart collections that fill themselves from conditions, and automatic ones by author, genre and kind.
- Mark books as *Want to Read*, *Reading* or *Finished*.
- Look up a book's details online, or export books to Zotero (RIS) and BibTeX.
- Share the library between Macs through iCloud Drive, Dropbox or another synced folder. Highlights, notes, reading positions and writing projects come along.

### Search

- *Inside Books* (⇧⌘L) finds words or an exact "quoted phrase" in the full text of every book. Capitals and accents don't matter, so `μηνιν` finds *μῆνιν*.

### Ask

- Chat with one book, a selection, a collection or the whole library. Every citation opens the book at the paragraph it cites.
- *Ask each book separately* gives one answer per book, for comparing what they say.
- Library chat can look through your own highlights and notes.
- *Topics* lists the people, places and works that recur across your books.
- Use Claude, or a model on your Mac through [Ollama](https://ollama.com).
- Claude's desktop app and Claude Code can search and quote your library too, without being able to change it.

### Write

- *Writing* (⌘7) holds essays and books: an outline with synopses, status and word targets, an editor with real footnotes, and the books and notes you gathered.
- Citations become Chicago notes, full the first time and short after that, with a bibliography that follows the text.
- *Chat* answers questions about your draft. *Check* compares your quotations with the books they come from, on your Mac and without AI. Neither can change your text.
- Import Word files. Export to Word, or to EPUB with a cover, title page and contents.

### Follow research

- *Find Papers* shows new papers from Hugging Face and DAIR.AI's *AI Papers of the Week*, and turns them into EPUBs with their formulas, tables and figures. It can add new ones by itself.

### Convert

- Turn PDFs, Word, RTF, HTML, ODT, Markdown and plain text into EPUB 3 with chapters, linked footnotes, tables, pictures and code blocks.
- Read scans on your Mac with Apple Vision and Tesseract, or with Surya 2.5 for columns and tables.
- For the hardest pages, use Claude or Gemini, with a cost estimate first and a spending limit per book. There are modes for 15th to 18th century print and for handwriting.
- Also save text, Markdown, HTML, Word and a searchable PDF.

### Edit

- Correct a book in an editor that shows the original page, the source, a preview and a WYSIWYG view in step.
- *Proofread Against Scan* steps through the words two OCR engines disagree about, with the scan enlarged beside each one.
- Split, merge, move and rename chapters, manage footnotes, and validate the EPUB.

The in-app help (⌘?) explains all of this in detail. Its pages are also [in this repository](Sources/Humanist/Resources/Help).

## How a PDF becomes an EPUB

1. **Look at the file.** Two-page scans are split, with your OK. The language is detected. A good built-in text layer is used as it is; a broken one is read again from the page images.
2. **Read the pages**, with one of these:

   | Reader | Where | Cost | Best for |
   |---|---|---|---|
   | Apple Vision and Tesseract | Your Mac | Free | Ordinary print. Tesseract takes Greek, Latin, Hebrew and other scripts it reads better |
   | Surya 2.5 | Your Mac | Free | Columns and tables. About 10 to 20 seconds a page |
   | Gemini 3.5 Flash-Lite | Cloud | About ½¢ a page | Many pages at a low price |
   | Claude Sonnet 5.5 | Cloud | About 4¢ a page | Hard scripts, and Early Print mode |
   | Claude Opus 5.6 | Cloud | Shown before you start | Manuscript mode, for handwriting |

   Pages a cloud model refuses, or that would pass your spending limit, are read on your Mac, and the summary says how many.
3. **Rebuild the text.** Lines become paragraphs, hyphenated words are joined, running heads go, and italics and bold stay.
4. **Find the parts.** Chapters, notes, tables, pictures, code and facing-page translations are marked as what they are.
5. **Write the files.** You get an EPUB, and the other formats you switched on.

Check important figures in anything read from a scan. Surya 2.5 and the cloud models can write a wrong digit without warning. To measure accuracy on your own books, use [`compare-corpus`](Sources/HumanistCLI/README.md#compare-corpus); past results are in [Tools/spike-results](Tools/spike-results).

## Privacy

**Conversion** runs in Private mode unless you change it: every page is read on your Mac. In Cloud mode (Settings → AI), the pages and passages needed for the work go to the provider you chose.

**Chat** has its own setting. It is set to Claude Haiku 5.5 and does nothing until you add an API key. Then your question and the passages it needs go to Anthropic. Choose *Local (Ollama)* in Settings → Chat to keep chat on your Mac.

**The search index for chat** is made on your Mac unless you choose Voyage AI or Gemini to make it. Those receive the text of the books you index and the questions you ask.

**Some features use the internet when you use them.** Looking up a book's details asks Open Library and Google Books. Find Papers asks Hugging Face, GitHub and arXiv. An AI app you connect to the library receives the passages it finds.

API keys are kept in the macOS Keychain. Humanist collects no usage data.

## Command line

`humanist-cli` converts, compares and validates files, searches your library, and maintains its indexes.

```sh
Scripts/install-cli.sh                       # build, and install in ~/.local/bin

humanist-cli convert book.pdf                # book.epub, next to the PDF
humanist-cli convert book.pdf -f md,docx     # other formats
humanist-cli convert scan.pdf --surya-2.5 --private
humanist-cli search "speech act"             # an exact phrase in every book
humanist-cli compare old.epub new.epub
```

See the [full reference](Sources/HumanistCLI/README.md).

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

You don't need an Apple developer account. To keep the app, drag `build/Humanist.app` to Applications. Don't use `swift run`: it leaves out files the app needs, such as the source editor.

To run the tests:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

### Optional extras

| What | Why | How |
|---|---|---|
| Anthropic API key | Claude for chat and page reading | Get one at <https://console.anthropic.com>, then Settings → API Keys |
| Google AI key | Gemini for page reading and the chat index | Get one at <https://aistudio.google.com>, then Settings → API Keys |
| Voyage AI key | A chat index that is strong on academic English | Get one at <https://voyageai.com>, then Settings → Chat |
| Ollama and a model, such as `gemma4:12b-mlx` (7.7 GB) | Chat on your Mac | Settings → Chat → *Set Up Local Chat…* |
| Surya 2.5 (about 1.5 GB) | Better reading of columns and tables | Pick it in the converter's *OCR Engine* menu |
| More Tesseract languages | English, ancient Greek, Latin and Hebrew are built in | `brew install tesseract-lang` |
| epubcheck | Validating EPUBs | `brew install epubcheck` |

Surya's model is free for personal use, research and companies under $5M. Larger ones need a licence from Datalab.

## Where your data is

Your books are in the output folder you choose in Settings → Conversion, or in `~/Documents/Humanist Library`. The rest is in `~/Library/Application Support/Humanist/`:

| Path | What |
|---|---|
| `library.json`, `snapshots/` | The catalog, and its 20 latest copies |
| `Annotations/`, `ReadingPositions/`, `ReadingStatus/` | Highlights, notes and bookmarks, where you stopped, and reading statuses |
| `SmartCollections/`, `Editions/`, `Papers/` | Smart collections, matches you fixed between editions, and what Find Papers has added |
| `Writing/` | Writing projects, earlier versions and daily copies |
| `Chats/`, `Briefings/` | Conversations and pre-reading briefings |
| `Embeddings/`, `Search/` | The indexes for chat and for *Inside Books*. Both can be rebuilt from the books |
| `Covers/`, `Concepts/`, `aliases.json` | Covers you replaced, topics found in books, and your own search terms |

With *Share library across machines* on, the catalog, search terms, marks, reading statuses and writing projects are shared through `.humanist/` in the output folder. Each Mac writes only its own marks files, so two Macs can't overwrite each other's notes. Indexes, chats and briefings stay on each Mac.

EPUBs that Humanist makes or edits also carry small files in `META-INF/` that other readers ignore:

| File | What |
|---|---|
| `com.humanist.pagemap.json` | Which page of the original each passage came from |
| `com.humanist.paragraph-map.json` | The same for each paragraph, with its place on the page |
| `com.humanist.proofread.json` | Pages checked with *Proofread Against Scan* |
| `com.humanist.parsed-toc.json` | The printed table of contents, as read |
| `com.humanist.correction-trail.json` | From earlier versions only: suggestions of a cleanup pass that has been removed |

## Source layout

| Folder | What |
|---|---|
| `Sources/Humanist` | The app: library, readers, editor, chat, writing, papers, converter, settings |
| `Sources/HumanistCLI` | `humanist-cli` |
| `Sources/Document` | The model of a book that everything else shares |
| `Sources/PDFIngest` | Rendering PDFs, judging their text layer, detecting language and two-page scans |
| `Sources/OCR`, `Sources/Layout` | Vision, Tesseract and Surya 2.5; finding pictures on scans |
| `Sources/Pipeline` | The path from a source file to an EPUB and the other formats |
| `Sources/EPUB` | Reading, writing, editing, comparing and validating EPUBs |
| `Sources/AI` | Clients for Claude, Gemini, Voyage, Ollama and Apple Intelligence |
| `Sources/LibraryIndexing` | Indexes, full-text search, citations, and the connection for AI apps |
| `Sources/Writing` | Writing projects, without their windows |
| `Tests` | About 1,900 tests. GitHub runs them on every push |
| `Scripts`, `Tools`, `Sidecars` | Building and maintenance, the writing editor's page and test results, and Surya's helper |

## Documentation

| Document | For |
|---|---|
| [DOCTRINE.md](DOCTRINE.md) | What Humanist is for, and the rules that decide what goes in |
| [In-app help](Sources/Humanist/Resources/Help) | Using the app |
| [Command-line reference](Sources/HumanistCLI/README.md) | Using `humanist-cli` |
| [PLANS.md](PLANS.md) | What may come next, and the record of what was built and why |
| [MACUX.md](MACUX.md) | Interface rules to read before adding a window, menu or control |
| [RELEASES.md](RELEASES.md) | Signing, notarizing and shipping a build |
| [SPELLING.md](SPELLING.md) | Options for a faster spell check |
