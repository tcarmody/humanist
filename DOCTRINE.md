# Doctrine

What Humanist is for, and the rules that decide what goes into it. Read this before choosing what to build, and when two good options disagree. If a decision breaks a rule here, change the decision or change the rule, and say why in the same pull request.

## Purpose

Humanist should be the best place to read, organize, search, digitize and edit documents, and to write from them.

It is for people who read for a living or as if they did: scholars, students, writers, and anyone with more books than memory. Its hardest cases are old, footnoted, multilingual and badly scanned. If those work, a paperback will too.

Everything is there to shorten the way from a source to an understanding of it, and from there to a sentence that cites it correctly.

## Principles

### 1. EPUB first

EPUB is the primary, recommended document type. Conversion aims at it, and reading, editing, search, chat and writing are designed for it. PDFs are welcome and can be read, marked and searched as they are, but when a feature can't serve both equally well, build it for EPUB.

### 2. The Mac first, the cloud by choice

Every core task has a way to do it on the Mac, free and offline. Reading pages is private until the person changes it. A cloud model runs only with the person's own key, and the app says what it sends and to whom. What costs money shows its price first and stops at a limit the person set.

### 3. Never lose someone's work

No note may be lost. When two Macs disagree, keep both versions and let the person choose. A missing file is marked as missing, not removed. Drafts keep earlier versions and the catalog keeps snapshots. Prefer a small mess the person can tidy to a clean result that dropped something.

### 4. Leave originals alone

A PDF is never changed. Its marks are kept beside it, and a conversion makes a new file. Rescanning a book keeps the old copy.

### 5. Show the source

An answer without a passage behind it is a guess. Chat cites, and a citation opens the book at the paragraph. The printed page is given only when the book says what it is. Where Humanist is unsure, it shows a question mark instead of a confident mistake.

### 6. Measure, then keep

A step that claims to improve a book has to show it on real pages. On December 29, 2026, a round of AI passes was removed because no recorded test showed any of them improving a book. One comes back only with a test that shows it helps. Record results in [Tools/spike-results](Tools/spike-results), including what didn't work.

### 7. Say what went wrong

Say how many pages the model refused, what an import left out and which books couldn't be read. Falling back quietly to something worse is a bug.

### 8. Few settings

A setting is a question the app puts to everyone. Pick a good default, and add a setting only when people really need different answers. When a feature goes, its settings go with it.

### 9. The writer writes

Chat and Check can read a draft, but they can't change it. AI apps connected to the library can search and quote it, and nothing else. Humanist finds, checks and formats; the words are the author's.

### 10. Nothing is locked in

Books are ordinary EPUBs that open anywhere. Drafts leave as Word or EPUB, citations as RIS or BibTeX, and marks as Markdown. Humanist's own data in an EPUB goes in files that other readers ignore.

### 11. Be a proper Mac app

Everything is in the menu bar, works from the keyboard, and behaves as Mail or Pages would. [MACUX.md](MACUX.md) has the details.

### 12. Be a good guest

Respect the limits of the services Humanist reads from, such as arXiv's wait between requests. Never try to get around a paywall or a sign-in, and never pass on papers fetched for personal use.

## What Humanist doesn't do

- **Collect usage data.** There is no telemetry.
- **Run on Intel Macs or before macOS 26.** One current platform, done well.
- **Ship through the App Store.** It starts helpers such as Surya and reads files anywhere on disk, which the sandbox forbids.
- **Right-to-left books, for now.** Hebrew can be recognized, but proper layout for Hebrew, Syriac and similar scripts is deferred.
- **Real-time collaboration or tracked changes.** Word does those, and drafts go to Word and back.

## How work gets done

1. **Small pull requests, merged when the tests pass.** GitHub runs the full suite on every push.
2. **Try it by hand** when it has a window. Tests don't click.
3. **Test on copies.** Never point a trial build at someone's real library.
4. **Update the documents in the same pull request:**

| What changed | Update |
|---|---|
| Something a person sees or does | The in-app help, in `Sources/Humanist/Resources/Help` |
| A headline feature, a requirement, or where data is kept | [README.md](README.md) |
| A command or option | [Sources/HumanistCLI/README.md](Sources/HumanistCLI/README.md) |
| What is planned, built or dropped | [PLANS.md](PLANS.md) |
| An interface rule | [MACUX.md](MACUX.md) |
| How builds are signed or shipped | [RELEASES.md](RELEASES.md) |
| A principle | This document |

Write all of them in plain words, for someone who wasn't there. Say what a thing does and where its limits are, and leave out how hard it was.
