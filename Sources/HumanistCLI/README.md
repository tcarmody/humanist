# humanist-cli

Command-line interface to the Humanist conversion pipeline. Same engines
as the SwiftUI app — Vision OCR, Surya layout, optional Tesseract / Claude,
EPUB writers, sibling outputs — exposed as a single binary so conversions
can run in scripts, CI, and shell pipelines.

## Build

This needs the full Xcode 26 or later and Homebrew's Tesseract; see [Build and run](../../README.md#build-and-run). `Scripts/install-cli.sh` builds it and copies it to `~/.local/bin`. By hand:

```sh
swift build --product humanist-cli -c release
```

The release binary lands under `$(swift build --show-bin-path -c release)`. Drop it anywhere on `$PATH`:

```sh
cp "$(swift build --show-bin-path -c release)/humanist-cli" ~/.local/bin/humanist-cli
```

(Use `--show-bin-path` rather than hardcoding `.build/release/` — when the project has been built once with an arch-explicit flag, e.g. via `Scripts/build-app.sh`, the output lands under `.build/arm64-apple-macosx/release/` and the bare `.build/release/` symlink isn't created.)

## Subcommands

```
humanist-cli convert  <input> [options]   Convert a file to EPUB/MD/HTML/DOCX/TXT/searchable-PDF
humanist-cli compare  <left> <right>      Diff two EPUBs at chapter/paragraph level
humanist-cli compare-corpus --dir <dir>   Score OCR accuracy against reference texts
humanist-cli validate <epub>              Run epubcheck and report issues
humanist-cli search   <words>             Find words or phrases inside every book in the library
```

`convert` is the default subcommand — `humanist-cli book.pdf` is the same as `humanist-cli convert book.pdf`.

## Convert

### Inputs

`pdf` · `txt` · `md` · `markdown` · `rtf` · `html` · `htm` · `docx` · `doc` · `odt`

PDF inputs run through the full OCR pipeline (Vision → Surya → Tesseract → optional Claude, plus layout analysis, chapter splitting, and figure/table extraction). Other inputs go through `DocumentIngest`, which extracts paragraphs, headings, and inline emphasis without running OCR.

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

# Use Surya for high-accuracy local OCR
humanist-cli convert greek.pdf --surya -l grc

# Cloud-mode features individually
humanist-cli convert book.pdf --no-claude-tables --no-coherence-pass

# Force Private mode (disable every Cloud feature, even with API key set)
humanist-cli convert book.pdf --private
```

### Cloud-mode setup

Cloud features (Claude OCR, table extraction, post-OCR cleanup, TOC parsing, semantic classification, coherence pass, metadata extraction) are on by default whenever `--private` isn't set. Each can be disabled individually with `--no-<feature>`.

The Anthropic API key is read from `ANTHROPIC_API_KEY` by default. Override the env var name with `--api-key-env MY_VAR`.

### Private-mode on-device features (macOS 26+)

Starting in CLI version 1.1.0, `--private` conversions on macOS 26 with Apple Intelligence enabled get three on-device features for free, via Apple's Foundation Models framework: chapter classification (`epub:type` labels for `chapter` / `preface` / `bibliography` / etc.), front-matter metadata extraction (title / author / year / publisher / ISBN written into the OPF), and a coherence pass that proposes guarded global rewrites for recurring OCR errors. No API key, no network calls — runs entirely on the user's Mac. Falls back gracefully (no-op) on systems where Apple Intelligence isn't available.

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
humanist-cli compare-corpus --dir ~/corpus --mode local,surya --sample-pages 10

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

Modes: `local`, `vision`, `apple-document`, `surya`, `surya-2.5`, `cascade`, `claude`, `gemini-flash-lite`, `gemini-3-flash`, `gemini-helium`, `landingai`, `early-print`, `manuscript`. Each reads the pages as images and skips the cleanup and math passes, so scores compare the OCR engines rather than a finished conversion. `vision` and `apple-document` run one Apple engine with nothing behind it; `local` is what a Private conversion uses, including its on-device tables. Without `--mode`, books are converted once with your saved app settings, which use a PDF's text layer when it is good.

Whole-book scores also include real differences between the PDF and the reference, such as an index that only one of them has. Page samples avoid most of that. A PDF exported by the publisher is cleaner than a scan, so expect higher error rates on scans.

Cloud modes read their keys from `ANTHROPIC_API_KEY`, `GEMINI_API_KEY` and `VISION_AGENT_API_KEY` (LandingAI). `--max-cost` is checked against estimates before each book, so actual spending can run slightly over on dense pages.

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

## Dependencies

The CLI inherits the same external dependencies as the SwiftUI app, with the same setup model — install when you need them, skip when you don't:

- **Surya** (optional) — `uv tool install 'surya-ocr>=0.17,<0.20'` (pinned below the Surya 2 rewrite). Without it, the cascade falls back to Vision-only.
- **Surya 2.5** (optional) — for `--surya-2.5`. Separate from the Surya above. The app shows the install command: OCR Engine → Surya 2.5. `--surya-2.5` works from the source folder or the copy inside the app; the lone file that `install-cli.sh` installs cannot find its helper script yet.
- **Tesseract** (optional) — `brew install tesseract tesseract-lang`. Without it, the classical-script tier of the cascade is unavailable.
- **epubcheck** (optional) — `brew install epubcheck`. Required for `humanist-cli validate`.
- **Anthropic API key** (optional) — set `ANTHROPIC_API_KEY` for Cloud features.
