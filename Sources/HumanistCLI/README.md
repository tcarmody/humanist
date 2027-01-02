# humanist-cli

Command-line interface to the Humanist conversion pipeline. Same engines
as the SwiftUI app — Apple Vision, Tesseract, optional Surya 2.5 / Claude,
EPUB writers, sibling outputs — exposed as a single binary so conversions
can run in scripts, CI, and shell pipelines.

## Build

This needs the full Xcode 26 or later and Homebrew's Tesseract; see [Build and run](../../README.md#build-and-run). `Scripts/install-cli.sh` builds it and copies it to `~/.local/bin`. By hand:

```sh
swift build --product humanist-cli -c release
```

The release binary lands under `$(swift build --show-bin-path -c release)`. Put it anywhere on `$PATH`, with `Humanist_Pipeline.bundle` in the same folder. The bundle holds the word lists that conversions need:

```sh
cp "$(swift build --show-bin-path -c release)/humanist-cli" ~/.local/bin/humanist-cli
cp -R "$(swift build --show-bin-path -c release)/Humanist_Pipeline.bundle" ~/.local/bin/
```

(Use `--show-bin-path` rather than hardcoding `.build/release/` — when the project has been built once with an arch-explicit flag, e.g. via `Scripts/build-app.sh`, the output lands under `.build/arm64-apple-macosx/release/` and the bare `.build/release/` symlink isn't created.)

## Subcommands

```
humanist-cli convert  <input> [options]   Convert a file to EPUB/MD/HTML/DOCX/TXT/searchable-PDF
humanist-cli compare  <left> <right>      Diff two EPUBs at chapter/paragraph level
humanist-cli compare-corpus --dir <dir>   Score OCR accuracy against reference texts
humanist-cli validate <epub>              Run epubcheck and report issues
humanist-cli search   <words>             Find words or phrases inside every book in the library
humanist-cli library-dedupe               Find, and optionally remove, EPUBs with the same contents
humanist-cli reindex --backend <name>     Build the index for library chat
humanist-cli clear-outdated --backend <name>
                                          Delete indexes made with another backend
humanist-cli extract-concepts             Find the topics in books, with Apple Intelligence
humanist-cli refresh-entity-index         Rebuild topics and names, without indexing again
humanist-cli mcp                          Serve the library to Claude and other AI apps
```

`convert` is the default subcommand — `humanist-cli book.pdf` is the same as `humanist-cli convert book.pdf`.

## Convert

### Inputs

`pdf` · `txt` · `md` · `markdown` · `rtf` · `html` · `htm` · `docx` · `doc` · `odt`

PDF inputs run through the full OCR pipeline (Apple Vision or Tesseract, or a whole-page reader you choose, plus chapter splitting and figure/table extraction). Other inputs go through `DocumentIngest`, which extracts paragraphs, headings, and inline emphasis without running OCR.

### Outputs (`-f` / `--formats`)

| Format | Description |
|---|---|
| `epub` | EPUB 3 with full nav, figures, tables, footnotes (default) |
| `md` | GitHub-flavored Markdown with footnote definitions |
| `txt` | Plain text — no markup |
| `html` | Self-contained HTML5 with inline CSS |
| `docx` | Microsoft Word OOXML |
| `searchable-pdf` | Source PDF with invisible OCR text overlay (PDF input only) |

Comma-separate or repeat `-f`:

```sh
humanist-cli book.pdf -f epub,md,html
humanist-cli book.pdf -f epub -f md -f html
```

### Examples

```sh
# Default: write book.epub next to book.pdf
humanist-cli convert book.pdf

# Markdown only, no EPUB
humanist-cli convert paper.pdf -f md

# Everything, into ./out/
humanist-cli convert book.pdf -f epub,md,html,docx,searchable-pdf -o ./out

# A/B compare two settings — same input, different outputs
humanist-cli convert book.pdf --output-suffix local
humanist-cli convert book.pdf --output-suffix claude --claude-page-ocr
humanist-cli compare "book local.epub" "book claude.epub"

# DOCX → Markdown (no OCR, no EPUB)
humanist-cli convert paper.docx -f md

# Force OCR on a specific page range
humanist-cli convert mixed.pdf --force-ocr-pages "1-20,150-160"

# Read whole pages with Surya 2.5, the best local choice for columns and tables
humanist-cli convert scan.pdf --surya-2.5 --private

# Read whole pages with Claude, spending at most $5
humanist-cli convert book.pdf --claude-page-ocr --spending-limit 5

# Make no cloud calls, even with an API key set
humanist-cli convert book.pdf --private
```

### Cloud-mode setup

With an API key set and no `--private`, Claude Haiku fills in the book's details from its first pages and reads the printed contents page when the PDF has no bookmarks. That costs a fraction of a cent. Add `--claude-page-ocr` to have Claude Sonnet read the pages too, for about 4¢ each.

`--spending-limit` is the most one book may cost, in US dollars (default 10). Pages past the limit are read on this Mac.

The Anthropic API key is read from `ANTHROPIC_API_KEY` by default. Override the env var name with `--api-key-env MY_VAR`.

### Apple Intelligence

When Apple Intelligence is available, chapters are labelled on this Mac (`epub:type` values such as `chapter`, `preface` and `bibliography`), and with `--private` it also fills in the book's details. Nothing is sent anywhere.

### Output naming

```
[output-dir]/[output-name OR input-stem][ output-suffix].[ext]
```

- `--output-dir DIR` — defaults to the input file's directory
- `--output-name NAME` — defaults to the input's basename (without ext)
- `--output-suffix STR` — appended with a leading space, e.g. `book claude.epub`

### Logging modes

| Flag | Effect |
|---|---|
| (default) | Single-line live progress on TTY; line-by-line elsewhere |
| `-q` / `--quiet` | Errors only |
| `-v` / `--verbose` | Per-page detail |
| `--json` | Newline-delimited JSON events on stdout |

## Compare

```sh
humanist-cli compare old.epub new.epub
humanist-cli compare old.epub new.epub -o report.diff.txt
humanist-cli compare old.epub new.epub --summary-only
```

Exit code 0 when the EPUBs are identical at the paragraph level, 1 when they differ. Useful in CI to gate "did this conversion change?" checks.

## Compare corpus

Scores converted text against references you trust. Put each PDF in a folder next to an EPUB, DOCX, RTF, HTML, Markdown or plain-text file with the same name.

```sh
# Compare on-device engines on 10 pages from the middle of each book (free)
humanist-cli compare-corpus --dir ~/corpus --mode local,surya-2.5 --sample-pages 10

# See what a cloud comparison would cost; nothing is sent
humanist-cli compare-corpus --dir ~/corpus --mode claude,gemini-flash-lite --sample-pages 10

# Run it, spending at most about $5
humanist-cli compare-corpus --dir ~/corpus --mode claude,gemini-flash-lite --sample-pages 10 --max-cost 5
```

| Column | Meaning |
|---|---|
| `CER`, `WER` | Character and word errors as a share of the reference. Case, accents and punctuation count; quote and dash styles don't |
| `miss`, `extra` | Words lost or added anywhere, ignoring order |
| `repeat` | Words in passages that appear more often than in the reference |
| `order` | Share of matching passages in the reference's order |
| `fallbk` | Pages the chosen engine failed on, which were read on-device instead |

Modes: `local`, `vision`, `apple-document`, `surya-2.5`, `claude`, `gemini-flash-lite`, `early-print`, `manuscript`. Each reads the pages as images and leaves out book details and chapter labels, so scores compare the OCR engines rather than a finished conversion. `vision` and `apple-document` run one Apple engine with nothing behind it; `local` is what a Private conversion uses, including its on-device tables. Without `--mode`, books are converted once with your saved app settings, which use a PDF's text layer when it is good.

Whole-book scores also include real differences between the PDF and the reference, such as an index that only one of them has. Page samples avoid most of that. A PDF exported by the publisher is cleaner than a scan, so expect higher error rates on scans.

Cloud modes read their keys from `ANTHROPIC_API_KEY` and `GEMINI_API_KEY`. `--max-cost` is checked against estimates before each book, so actual spending can run slightly over on dense pages.

## Validate

```sh
humanist-cli validate book.epub
humanist-cli validate book.epub --errors-only
humanist-cli validate book.epub --json
```

Wraps `epubcheck` (`brew install epubcheck` first). Exit codes:

- `0` — passed (no FATAL or ERROR messages)
- `1` — failed validation
- `2` — `epubcheck` not installed

## Search

```sh
humanist-cli search speech act                 # both words in one passage
humanist-cli search "speech act"               # the exact phrase
humanist-cli search μηνιν --books 20 --passages 5
humanist-cli search                            # only update the index
humanist-cli search "speech act" --no-update   # skip checking for changed books
```

Capitals and accents are ignored. Each run first indexes books that are new or changed; the first run reads the whole library. The index is `~/Library/Application Support/Humanist/Search/passages.sqlite` and can be deleted at any time. Books that are missing, or in iCloud and not downloaded, are skipped until they are on this Mac.

## Library maintenance

These work on the app's library. Add `--catalog <path>` to use another `library.json`, and `--limit 5` to try an index command on five books first.

```sh
humanist-cli library-dedupe                          # report only
humanist-cli library-dedupe --apply                  # move duplicates to the Trash and update the catalog

humanist-cli clear-outdated --backend gemini         # report only
humanist-cli clear-outdated --backend gemini --apply # delete indexes made with another backend

humanist-cli reindex --backend gemini                # build what is missing
humanist-cli reindex --backend gemini --force        # build everything again
humanist-cli reindex --backend ollama --reread       # also rebuild books with chapters earlier versions missed

humanist-cli extract-concepts                        # topics for books that have none yet
humanist-cli refresh-entity-index                    # after editing the alias dictionary
```

`--backend` is `apple`, `ollama`, `voyage` or `gemini`. Choose the one set in Settings → Chat, or chat won't use the index. Voyage and Gemini are paid services that receive the text of the books; the CLI uses the keys saved in the app. `library-dedupe` and `clear-outdated` have no `--limit`.

More options for `reindex`:

| Option | Meaning |
|---|---|
| `--parallel 3` | Books to work on at once (default 1) |
| `--per-book-timeout-seconds 7200` | For very long books with a local model (default 180) |
| `--retry-cooloff-seconds 0` | Wait before retrying books that failed (default 60; 0 skips the retry) |
| `--ollama-model`, `--voyage-model`, `--gemini-dim` | Another model, or shorter Gemini vectors (768, 1536 or 3072) |
| `--store-root <path>` | Another folder for the indexes |

Long runs are safer inside `caffeinate -i`, which keeps the Mac awake. `Scripts/reindex-force.sh`, `Scripts/reindex-clear-and-fill.sh`, `Scripts/extract-concepts.sh` and `Scripts/refresh-entity-index.sh` do that for you.

## Claude and other AI apps

`humanist-cli mcp` lets an AI app search and quote the library over the Model Context Protocol. The app starts it; set it up in Settings → Chat → *Claude and other AI apps*. Its tools are `search_library`, `find_text`, `list_books`, `list_chapters`, `read_passages` and `cite_passage`. All of them only read.

## Dependencies

The CLI inherits the same external dependencies as the SwiftUI app, with the same setup model — install when you need them, skip when you don't:

- **Surya 2.5** (optional) — for `--surya-2.5`. The app shows the install command: OCR Engine → Surya 2.5. `install-cli.sh` puts Surya's helper script in `~/.local/share/humanist-cli`. If you copy the tool by hand, copy `Sidecars/surya2/sidecar.py` to `../share/humanist-cli/surya2-sidecar/` next to the folder the tool is in.
- **Tesseract** (optional) — `brew install tesseract tesseract-lang`. Without it, Greek, Latin and Hebrew are read by Apple Vision alone.
- **epubcheck** (optional) — `brew install epubcheck`. Required for `humanist-cli validate`.
- **Anthropic API key** (optional) — set `ANTHROPIC_API_KEY` for cloud features.
