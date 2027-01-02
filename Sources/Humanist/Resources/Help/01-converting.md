# Converting documents into EPUB

Humanist accepts PDFs, Word documents, RTF, HTML, ODT, plain text, Markdown, and existing EPUBs (the last gets imported into the library without re-OCR).

## Four ways to start a conversion

- **Drop a file on the Library window** — Humanist asks whether to convert a PDF or keep it. Word files and other documents are converted without asking. The finished EPUB appears in the library.
- **Drop files or folders on the converter** (⌘1), also called the launcher. It has the options for each book. PDFs in folders inside a folder are found too.
- **File → Convert PDF to EPUB…** (⇧⌘O) — choose one PDF.
- **Auto-scan** — Settings → Conversion → Auto-scan Input folder. Anything dropped into `<output folder>/Input/` while Humanist is open is enqueued with the current defaults. `Scripts/auto-scan-input.sh` is the headless companion for cron.

The queue (⌘4) shows progress per job; Pause/Resume is always visible in the launcher toolbar.

## Conversion modes (per job)

The launcher's *Per-job overrides* lets you pick the mode for each PDF:

- **Print** — typeset books, born-digital or scanned. The default.
- **Early Print** — 15th–18th c. printed books. Silently modernizes long-s, u/v, i/j, ligatures. Preserves period spelling. Handles Roman, Blackletter (Fraktur), and Italic typefaces.
- **Manuscript** — handwritten material. Uses Claude Opus 5.6 (provider-pinned — handwriting needs Opus's visual reasoning). Hand-family prompts for 16th–17th c. secretary, 18th c. round hand, 19th–early 20th c. cursive, modern.
- **Facing-page bilingual** — Loeb-style facing-page editions. Tags each page anchor with its partner via `data-facing-page`. Auto-detect is conservative; this toggle relaxes the gates.

## Private vs. Cloud

**Private mode is the default** — Apple Vision, Tesseract and Apple Intelligence do everything on your Mac. Nothing leaves your machine.

For scanned books with columns or tables, pick **Surya 2.5** in the launcher's OCR Engine menu. It reads whole pages on your Mac, free and in Private mode, at around 10 to 20 seconds a page. The first time, Humanist shows how to install it (about 1.5 GB). Check important figures: it can write a wrong digit or repeat a passage without warning.

**Cloud mode** (Settings → AI → Mode) lets a cloud model read whole pages. Choose the reader there:

| Page reader | Cost per page | Notes |
|---|---|---|
| Claude Sonnet 5.5 | about 4¢ | Best on hard scripts |
| Gemini 3.5 Flash-Lite | about ½¢ | About an eighth of the price |

Then pick **Claude** or **Gemini** in the launcher's OCR Engine menu for the books you want read that way. Pages whose built-in text is already good aren't sent, unless you turn on Force OCR. Four pages are read at a time. **Half-price batch** sends the pages in one go for half the price. Most finish within an hour, but one can take up to two days.

In Cloud mode, Humanist also fills in the book's title, author, year, publisher and ISBN from its first pages, and reads the printed contents page when the PDF has no bookmarks. Both cost a fraction of a cent.

**Organize books with Apple Intelligence** (Settings → AI) labels chapters and works out genres and topics. It runs on your Mac, in either mode.

## Cost control

In Cloud mode, each queue row shows an **estimated cost** before the conversion starts.

The **spending limit** (Settings → AI) is the most one book may cost, $10 unless you change it. When a book reaches it, the rest of its pages are read on your Mac.

The **post-conversion summary** says how many pages the cloud model refused, and how many were read on your Mac because the limit was reached.

## What you get

Every conversion makes an EPUB. The others are made when they are switched on:

- `<basename>.epub` — always
- `<basename>.txt` — plain text
- `<basename>.md` — Markdown
- `<basename>.html` — self-contained HTML
- `<basename>.docx` — Word OOXML
- `<basename>.searchable.pdf` — your source PDF with an invisible OCR text overlay; Cmd+F searchable, visually identical

The converter has a switch each for **`.txt` + `.md`** (on by default), **`.html` + `.docx`** (off by default) and **Searchable PDF**. Settings → Conversion sets how they start. All siblings stay in sync when you save edits in the editor.

**Code and callout boxes.** Program listings keep their line breaks and indentation, and code words inside sentences are marked as code. PDFs made from digital text need no AI for this. For scans, use a cloud page reader, which also keeps note, tip, warning, and sidebar boxes apart from the text around them.
