# Reading in Humanist

Opening any `.epub` — by Library double-click, File → Open, drag-drop, or Recents — routes to the reader window by default. The editor is one click away via the reader's *Edit Source…* (⌥⌘O) action or *Show Editor* (⌘3) in the Window menu.

Settings → Reader has a *Double-click opens books in* picker if you'd rather have the source editor as the default surface.

## Layout

Three columns inside one window:

- **TOC sidebar** (left) — parsed `nav.xhtml`, clickable; sub-chapter rows scroll inside a chapter too. Two tabs: *Contents* (TOC) and *Marks* (annotations list).
- **Reading pane** (center) — WKWebView rendering the book's own CSS.
- **Chat sidebar** (right) — collapsible, on by default. Toggle with ⌥⌘C. Locked to *current book* scope; same engine as the library chat.

**Scroll vs. paginated** — ⌥⌘P toggles. Paginated uses CSS multi-column to lay out one viewport-sized page; ← / → / space for page nav, with a "page N / M" indicator.

## Reading preferences

Toolbar popover or ⌃⌘A. Changes apply live without a chapter reload.

- **Font face** — Serif (Iowan Old Style → Hoefler → Georgia), New York, Sans-serif (San Francisco / Helvetica Neue), Monospace
- **Font size**, **line spacing** (1.2×–2.2×), **margin width** (0–8em)
- **Theme** — Match App / Sepia / Dark. *Match App* gives the page the colors of the theme chosen in Settings → Appearance.

## Annotations

All annotations are keyed by the EPUB's content hash and stored at `Application Support/Humanist/Annotations/<sha256>.json`. They survive Library purges and non-Library opens. To see them on your other Macs, turn on *Share library across machines*; see *Multi-Mac sync* in the library help.

- **Bookmarks** (⌘D) — chapter + nearest paragraph anchor; no selection required.
- **Highlights** (⌃⌘H) — in yellow, green, blue, pink or purple. The *Highlight Color* menu in the toolbar sets the color for new ones, in both readers. Restored on chapter reload via persisted text + char-offsets (text match first, offsets second — minor edits to the book don't strand the highlight).
- **Passages** — a highlight with a note attached. Underlined accent. Persists the note alongside.
- **Annotations sidebar** — per-chapter rows with kind icon, preview text, jump-to action. Right-click any row to add or edit its note, change its color, or delete it.
- **Right-click on selected text** — the WKWebView context menu adds *Highlight / Highlight Color / Add Note… / Copy with Citation / Find Related Passages* above the system items. *Add Note…* creates the highlight + opens the editor in one gesture.
- **Right-click on a highlight** — change its color, edit its note, or remove it.

## Links and notes

- Click a **note mark** to read the note in a pop-up over the page. *Go to Note* opens it in place. Press Esc or click elsewhere to close it.
- **Links** to other chapters open them, and web links open in your browser.
- **Back** (⌘[) returns to where you were before a link, a contents entry, a mark or a search.

## Find

⌘F searches the whole book, starting from where you are, and shows which match you are on and how many there are, such as "3 of 128".

- **⌘G** and **⇧⌘G** go to the next and previous match, across chapters.
- Capitals, accents and curly quotes don't matter.
- **Esc** closes the find bar. *Back* returns to where you started.

## Related passages

Select a paragraph and press ⌥⌘R, or right-click it and choose *Find Related Passages*. A list on the right shows where your other books discuss the same thing, closest first and at most two passages a book. Click one to open that book there. ⌥⌘R with nothing selected shows or hides the list.

- Books are compared by meaning, with the index that library chat uses. Build it in the Library window first. No chat model is called.
- Other copies of the book you are reading, and passages with the same words, are left out.
- If you indexed your books with Ollama, Ollama must be running.

## Copy with citation

Select a passage and press ⇧⌘C, or right-click it and choose *Copy with Citation*. The passage is copied with its source:

“Visibility is a trap.” Michel Foucault, *Discipline and Punish*, trans. Alan Sheridan (Vintage, 1995), 200.

- Choose Chicago, MLA or APA in Settings → Appearance → *Citations*. Citations copied from chat, chat transcripts and exported marks use the same style.
- **Page numbers** are those of the printed book, when the EPUB marks them. Without them the chapter is named instead. In a book Humanist converted from a PDF the page is given as *PDF p. 35*, because the number printed on the page can be different.
- The author, translator, publisher and year come from the EPUB. Some EPUBs give the year of the e-book, not of the printed edition, so check it before you publish. To correct it, right-click the book in the Library and choose *Edit Metadata…*.

## Two editions side by side

Right-click a book in the library and choose **Compare with Another
Edition…** to read it next to another edition or a translation. Humanist
suggests books with the same title or author, and you can search for any
other EPUB, because translated titles differ. With two books selected, the
menu says **Compare These Two Editions**.

Each passage stands beside its match, so the two always scroll together.
Long stretches that only one book has, such as an introduction, are folded.
Click the line to open them.

- **Click a paragraph** to see what it matches. A question mark between the
  two means that only their place in the book speaks for the match.
- **These Match…** fixes a wrong match: select a paragraph, choose the
  button, and click the paragraph it belongs with. The passages around it
  are matched again. **Undo Match** takes it back. Your fixes are kept, and
  shared between your Macs if you share your library.
- **Copy Both with Citations** (⇧⌘C) copies the two passages, each with its
  own source and page.
- **Read**, above each book, opens it in the reader at the same place.
  Highlights and notes belong to one book, so make them there.

The matching happens on your Mac without any AI model. It works best for
books whose two versions share names and numbers or a related language, and
less well for short, abstract texts in unrelated scripts. Books you have
compared are no longer offered as duplicates only for having the same
title. PDFs have to be converted first.

## Position persistence

Reading position is keyed by EPUB content hash and stored at `Application Support/Humanist/ReadingPositions/<sha256>.json`. Records chapter + sub-chapter scroll fraction (and page index in paginated mode), debounced ~500 ms.

The Library window's **Reading** column reads the same store and shows it for each book:

- *Not started*
- *Started*
- *Ch. 3 · 2 d ago*

Books you mark as *Want to Read* or *Finished* show that instead. Set a book's status with the **Reading Status** button in the reader's toolbar.

## Editor handoff

The reader and editor open the same book independently — saving in the editor while the reader is open triggers a *Book changed on disk — Reload* banner in the reader. Click Reload to pick up the saved changes; ignore it and the reader keeps the in-memory state until the next chapter navigation.

## Reading PDFs

A PDF opens in its own reader window. The sidebar shows its pages, its contents, and your marks.

- **Find** (⌘F, then ⌘G for the next match) searches the whole document. It ignores capitals and accents, and it finds words that are split across two lines.
- **Highlight** (⌃⌘H) marks the selected text in the color chosen in the toolbar. Right-click a selection to add a note, or a highlight to change its color.
- **Bookmark** (⌘D) marks the current page.
- The reader returns to the page you left.

Highlights and notes are kept by Humanist, not written into the PDF, so other apps won't show them. Use the More menu to copy them as Markdown.
