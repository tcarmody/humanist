# Welcome to Humanist

Humanist is a library for your books and papers. Read, annotate, search and chat with them, write with them beside you, and turn PDFs and other documents into well-formatted EPUBs. Books are read and converted on your Mac unless you turn on the cloud. Chat uses Claude once you add a key, or a model on your Mac if you prefer.

This help is structured around the surfaces you'll use most:

- **Converting** — turning PDFs, Word documents, or scans into EPUB
- **Reading** — the reader window, preferences, annotations
- **Editing** — correcting a book, checking it against its scan
- **Chatting** — per-book and library-wide chat, briefings, citations
- **Library** — your catalog, collections, multi-Mac sync
- **Writing** — essays and books, with your sources beside the text
- **Command line** — `humanist-cli` for scripting

## What opens at the start

Humanist opens the windows that were open when you quit: your books, your writing project, the Library. If none were, it opens the Library. A book you open from Finder comes up alone. The converter opens when you ask for it (⌘1).

## First-launch checklist

1. **Choose a Books folder.** Settings → Conversion → Output folder. Everything imported or converted lands here.
2. **Optional: install Surya 2.5.** Worth it for scans with columns or tables. Pick it in the OCR Engine menu of the converter (⌘1) and Humanist shows how to install it.
3. **Optional: enable Cloud.** Settings → AI → Mode → Cloud, then add an Anthropic or Google key in Settings → API Keys.
4. **Drop a PDF or EPUB on the Library window.** Humanist asks whether to convert a PDF or keep it as it is; an EPUB is added to the library.

## What gets stored where

| Where | What |
|---|---|
| Books folder you chose | The EPUBs themselves + sibling outputs (`.txt`, `.md`, etc.) |
| `~/Library/Application Support/Humanist/` | Catalog, highlights and notes, reading positions, writing projects, chats, briefings, search indexes |
| Keychain | API keys (Anthropic, Gemini, Voyage) |

EPUBs are portable — give one to a friend and they get the book, not your chat history. Annotations, reading position, and chat live next to the catalog under Application Support.

## Getting help

This window is searchable via the topic sidebar on the left. The Help menu also exposes individual topics if you want to jump straight to one. **Show Welcome…** in the Help menu re-opens the first-launch welcome sheet if you want to revisit the setup wizards.
