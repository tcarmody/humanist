# Command-line interface

`humanist-cli` exposes the same Pipeline and EPUB engines as the SwiftUI app — same quality, no GUI surface. Useful for CI, batch jobs, cron / launchd setups, and shell pipelines.

## Build the binary

The app contains a copy: `/Applications/Humanist.app/Contents/MacOS/humanist-cli`. To have the command everywhere, run this in the folder with Humanist's source code. It builds the tool and puts it in `~/.local/bin`, with the word lists it needs:

```sh
Scripts/install-cli.sh
```

## Conversion

```sh
humanist-cli convert paper.pdf                        # → paper.epub
humanist-cli convert paper.pdf -f md                  # markdown only
humanist-cli convert book.pdf -f epub,md,html,docx -o ./out
humanist-cli convert paper.docx -f md                 # DOCX → MD, bypasses OCR
humanist-cli convert book.pdf --private               # no cloud calls
humanist-cli convert book.pdf --claude-page-ocr --spending-limit 5
```

`--claude-page-ocr` reads whole pages with Claude, for about 4¢ a page. `--spending-limit` is the most the book may cost, $10 unless you set it; pages past the limit are read on this Mac.

`--private` makes no cloud calls. API key reads from `$ANTHROPIC_API_KEY`. JSON output mode (`--json`) for CI / scripts.

## Quality comparison

```sh
humanist-cli compare old.epub new.epub                # paragraph-level diff
humanist-cli compare-corpus --dir <corpus> --limit 3  # quality-regression harness
```

`compare-corpus` walks a directory of paired `<stem>.pdf` + `<stem>.epub`, converts each PDF, and emits regression metrics (Jaccard word similarity, `<code>`/`<pre>`/`<em>`/`<strong>` retention, character-count ratio). Local-only — don't ship the corpus.

Always start with `--limit 3` while iterating; the full corpus takes ~30 minutes. Send progress messages to a file to keep the report readable:

```sh
humanist-cli compare-corpus --dir <corpus> --limit 3 \
  2>/tmp/corpus-stderr.log
```

## Validation

```sh
humanist-cli validate book.epub                       # epubcheck wrapper
```

## Search

```sh
humanist-cli search speech act                        # both words in one passage
humanist-cli search "\"speech act\""                  # the exact phrase
```

This finds what *Inside Books* finds in the Library window.

## Library maintenance

```sh
humanist-cli library-dedupe                                  # content-hash dedupe report
humanist-cli library-dedupe --apply                          # actually merge

humanist-cli clear-outdated --backend gemini                 # dry-run: what would be deleted
humanist-cli clear-outdated --backend gemini --apply         # actually delete

humanist-cli reindex --backend gemini                        # build missing sidecars
humanist-cli reindex --backend gemini --force                # rebuild every sidecar
humanist-cli reindex --backend gemini --reread               # also rebuild books with chapters earlier versions missed
humanist-cli reindex --backend gemini --limit 5              # smoke-test first
```

`clear-outdated` deletes embedding sidecars whose backend doesn't match the chosen one — e.g. when you switch from Apple NL → Gemini and want to re-index just the books that weren't already on Gemini. Dry-run by default; `--apply` is the destructive step.

`reindex` is the headless equivalent of the Library window's *Build Missing Indexes* / *Rebuild All Indexes* toolbar. Walks the catalog, constructs the chosen `EmbeddingBackend`, and loops `BookSidecarBuilder.buildIfNeeded` per book.

For long-running cycles, wrap in `caffeinate -i` so the Mac doesn't idle-sleep mid-job:

```sh
caffeinate -i humanist-cli reindex --backend gemini
```

Two more commands keep *Topics* up to date, and neither changes the index for chat:

```sh
humanist-cli extract-concepts                                # find topics in books that have none yet
humanist-cli refresh-entity-index                            # after you edit the alias dictionary
```

Useful reindex flags:

- `--gemini-dim 768|1536|3072` — Matryoshka dim for Gemini
- `--voyage-model voyage-4` / `--ollama-model embeddinggemma-2:270m` — model override
- `--per-book-timeout-seconds 7200` — for very long books with a local model; the default is 180
- `--parallel 3` — work on several books at once
- `--catalog <path>` — point at a non-default `library.json`
- `--store-root <path>` — point at a non-default embeddings root
- `--app-bundle-id com.tcarmody.Humanist` — keychain lookup ID; defaults to the standard app bundle ID so the CLI finds keys the app stored

## Claude and other AI apps

`humanist-cli mcp` lets an AI app search and quote your library over the Model Context Protocol. The AI app starts it. Settings → Chat → *Claude and other AI apps* sets it up; see *Use your library from Claude* in the chat help. For any other app that takes a command, use the full path of the `humanist-cli` inside `Humanist.app/Contents/MacOS`, with the argument `mcp`.

## Headless auto-scan

`Scripts/auto-scan-input.sh` walks the configured Input folder via `humanist-cli` and reads the same defaults the launcher uses from `defaults read com.humanist.macos humanist.conversion.default*`. Wire it into cron, launchd, or a watch job for unattended ingestion.

## Full reference

`Sources/HumanistCLI/README.md` in the source tree explains every command. Or run `humanist-cli <subcommand> --help` for the per-subcommand reference.
