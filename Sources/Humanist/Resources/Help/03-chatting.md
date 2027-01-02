# Chatting with books

Humanist has three chat surfaces, all sharing one engine:

- **Editor chat pane** (⌃⌘5 in any editor window) — per-book by default; a scope picker flips to library-wide.
- **Library chat pane** (⌘/ in the Library window) — library-wide. First-class citations open the cited book in the reader.
- **Reader chat sidebar** (⌥⌘C toggles) — locked to the current book.

All three have full chrome parity: long-form synthesis toggle, briefing button (per-book surfaces only), pop-out-to-window, retrieval-detail toggle, export, clear-transcript.

Press Return to send a question, and ⇧Return to start a new line in it. This is the same in every chat, also in the Writer window.

## How retrieval works

Hybrid retrieval fuses four signals via reciprocal rank fusion:

- **BM25** — keyword precision over chapters
- **Vector embeddings** — semantic recall across paragraphs
- **Hierarchical structure** — chapter / section title matches boost paragraphs in scope
- **Named entities** — Apple `NLTagger` over every paragraph; user-editable alias dictionary covers terms NER misses (medieval scribal abbreviations, classical names, etc.)

With a cloud model, a short book (up to about 80 pages) is sent whole with each question, so nothing is missed.

## Ask each book separately

The split-square button at the top of library chat gives one answer per book in place of a blend. Use it to compare: "What does each of these say about promises?"

- Select books in the Library and choose *Chat with Selected* to pick them, up to 12 at a time. Without a selection, the 8 books with the closest passages are asked.
- Each answer comes from that book's own passages only, with its own citations. Books that say nothing about the question are listed at the end.
- With a model on your Mac, allow about half a minute per book. Every book is a separate request, so with a cloud model a question costs about as many small requests as there are books.
- An earlier question is passed along, so a follow-up works; earlier answers aren't.

## Ask about your own notes

Library chat can look through your highlights and the notes you wrote on them. Ask "What have I marked about memory?" or "What did I note in the books on ritual?". Marks are found by meaning, not only by their words, and each comes with a citation that opens the passage.

With a cloud model, the marks it looks up are sent to that model, as passages from your books are. To keep them out, turn off *Let library chat read my highlights and notes* in Settings → Chat.

## Citations

Every reply with retrieval has clickable citation chips. Clicking a chip:

- **Always opens the cited book in the reader** (regardless of the Settings → Reader *Double-click opens books in* picker)
- **Snaps to the cited paragraph** via the paragraph anchor

Copied citations and exported transcripts name the author, publisher, year and printed page where the EPUB gives them, in the style chosen in Settings → Appearance.

Right-click any citation chip to **exclude that book** from the rest of the conversation — useful when one entry keeps misfiring.

## Pre-reading briefings

Per-book chat surfaces (editor + reader) expose a **closed-book toolbar glyph** that streams a one-shot briefing:

1. **What the book is doing** — central argument or aim, drawn from the front matter
2. **Tradition and stakes** — intellectual lineage, debate, why it matters
3. **Cross-references you own** — picked from your library catalog via embedding-retrieved nearest neighbors (top 40 distinct books from the federated index)
4. **What to watch for** — concrete things to keep an eye on while reading

Briefings are **persisted to disk** (`Application Support/Humanist/Briefings/<sha256>.json`) so reopening is instant. The header shows *"Saved 2 days ago · model-name · Retry to regenerate"* when you're seeing a cached briefing. The Retry button forces a fresh regenerate that overwrites the cached copy.

If you're on Ollama and haven't run library chat yet (so no federated index exists on disk), section 3 (cross-references) is skipped — the briefing stays book-focused. Run library chat once on any query to seed the index; subsequent briefings will pull cross-refs.

## Topics

The Library window's **tag toolbar button** (sparkles-style sheet popup) opens **Topics** — an entity-map inversion across every indexed book that surfaces the people, places, and works recurring across your catalog. Per-topic book counts; one click jumps to the passages where each topic appears.

The same data feeds the `search_topic` tool the library chat agentic loop can call mid-conversation.

## Agentic tool use

Both library chat and per-book chat run an agentic loop on **Cloud Sonnet / Haiku** and on **Ollama**, with a model that can use tools. Most recent ones can. One that can't still answers, from the passages Humanist finds for your question first.

Per-book tools:

- `search_book` — additional retrieval against the open book
- `expand_chapter` — pull more text from a specific chapter
- `list_chapter_titles` — enumerate the book's spine

Library tools:

- `search_library` — retrieval against the federated index
- `search_topic` — pivot on a Topics entry
- `search_notes` — your own highlights and notes, if you allow it in Settings → Chat
- `find_text` — exact words or a quoted phrase in the full text of every book, using the same index as the Library window's *Inside Books* search. It also covers PDFs and books you haven't indexed for chat.

The model decides whether to call a tool based on what it needs; you'll see a tool-call card in the transcript when one fires.

## Answering backends

Choose one in Settings → Chat → Chat Model. Claude needs an Anthropic key (Settings → API Keys). The choice applies to the chat with a book, with the library and with your draft:

- **Cloud (Haiku 5.5)** — fast, cheap (~$0.01/query at typical scope)
- **Cloud (Sonnet 5.5)** — better on comparative questions (~$0.17/query)
- **Local (Ollama)** — on your Mac, free of charge. *Ollama model* lists what you have installed and says which models can't search your books or are too large for your Mac's memory. *Suggested models for this Mac* lists a few that suit chat; **Download** gets one and **Use** switches to it. They were chosen by a test: other small models answered sooner but made things up or didn't search. A model marked *cloud* runs on Ollama's servers, so your questions and passages are sent there.

*Thinking* sets how long the model thinks before it answers. Each model keeps its own level, and the list shows only the levels that model takes. Thinking longer can help with questions that compare or weigh things. With a local model it can take several times as long; with a cloud model it also costs more. Cloud models don't think unless you choose a level.

*Use a different model for each kind of chat* lets single books, the library and your writing each have their own model, for example a quick one for a book and a thorough one for the library. It is off at first. Two local models take a lot of memory. If your Mac can't keep both loaded, Ollama loads the other one each time you change chats, and with a large model that answer can take up to a minute longer.

## Other per-conversation features

- **Markdown formatting** in replies — bold, italic, headings, lists, code blocks, blockquotes
- **Suggested follow-ups** — model emits 2–3 next questions; one click sends as the next user turn
- **Retrieval debug surface** (toggle) — shows BM25 rank, embedding rank, hierarchy / entity matches per paragraph
- **Persistent transcripts** — per-book and library transcripts persist independently across sessions
- **Pop out** — `macwindow.badge.plus` opens the chat in its own window (smoother on long transcripts; the embedded pane stays put)
- **Export** — writes the conversation as Markdown with resolved citations to the clipboard
- **Clear** — wipes the persisted transcript for this surface

## Embedding backends

Used for retrieval, independent of the answering backend. Pick under Settings → Chat → Answers and search:

| Backend | Cost | Notes |
|---|---|---|
| Apple `NLEmbedding` | Free | On-device; default. |
| Ollama (`embeddinggemma-2:270m`) | Free | Local; Google's EmbeddingGemma 2, 100+ languages. Pull once with `ollama pull embeddinggemma-2:270m`. |
| Voyage AI | Cloud | Best on academic English. |
| Gemini Embedding 2 | Cloud | Best on multilingual / classical-script content. |

Switching backends invalidates existing sidecars — re-index with the Library's bulk-index command.

## Appearance

Settings → Chat → Chat Appearance has three settings that apply across all three chat surfaces:

- **Font family** — System / Serif (New York on macOS 26)
- **Font size** — Small / Medium / Large / Extra Large
- **Color scheme** — Match System / Light / Dark (forces the chat panes regardless of the surrounding window)

Changes propagate without a window relaunch.

## Use your library from Claude

Claude's desktop app and Claude Code can look things up in your library and quote it. In Settings → Chat → *Claude and other AI apps*:

- **Add to Claude…** opens Claude's desktop app, which shows the extension and asks before installing it.
- **Copy Command for Claude Code** copies a command to paste into Terminal.

Claude can then search by meaning, find exact words, list books and chapters, read on from a passage, and give its citation. It can't change anything. The passages it finds are sent to Claude. Links that begin with `humanist://` open the book at the passage. If your books are indexed with Ollama, searching by meaning needs Ollama running; finding exact words doesn't.
