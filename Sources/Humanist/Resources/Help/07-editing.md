# Editing books

The editor is for correcting a converted book and for changing any EPUB. Open it from the reader with *Edit Source…* (⌥⌘O), from a book's right-click menu in the Library, or with *Show Editor* (⌘3). To open every book in it, choose *Source Editor* in Settings → Reader.

## The panes

Show the ones you need. They follow each other by page and paragraph.

| Pane | Show or hide | Bring the others here |
|---|---|---|
| Original, the scanned or printed PDF | ⌃⌘1 | ⌃⌥⌘1 |
| Source, the book's XHTML | ⌃⌘2 | ⌃⌥⌘2 |
| Preview, the finished page | ⌃⌘3 | ⌃⌥⌘3 |
| WYSIWYG, where you edit the page as it looks | ⌃⌘4 | ⌃⌥⌘4 |
| Chat | ⌃⌘5 | |

The preview and WYSIWYG panes catch up with the source when you save. If the book is open in the reader too, the reader offers to reload it.

## Edit text

- The bar above the source, and the *Format* and *Insert* menus, add bold, italics, headings (⌥⌘1 to ⌥⌘6), lists, quotations, links, special characters and footnotes.
- *Find in All Files* (⇧⌘F) searches and replaces in every chapter.
- *Check Document Spelling…* is in the Edit menu.
- *Tidy Source*, *Normalize Typography* and *Convert Quotes to Smart Quotes* are in the Format menu.
- *Customize Style…* in the Tools menu sets the book's font, size and colors.

## Chapters and notes

The *Document* menu splits a chapter at the cursor (⇧⌘K), merges it with the next (⇧⌘J), moves it up or down (⌥⌘ and an arrow key), and makes the table of contents again. You can also drag chapters in the sidebar. Links inside the book are corrected for you.

*Chapter Manager…* shows all chapters in order, and what each one is, such as a preface or an index.

*Link Footnotes in Chapter* in the Tools menu finds note numbers and ties them to their notes. *Footnote Manager…* in the Insert menu lists those that are left.

## Check a book against its scan

These are in the Tools menu, and need the original PDF. If Humanist can't find it, choose *Attach Original…* in the Document menu.

- **Proofread Against Scan…** reads each page again with two engines and steps through the words they disagree about, with the scan enlarged beside each one. Checked pages are remembered in the EPUB.
- **Re-OCR Current Page With** reads one page again with the engine you choose. Pictures stay, and so do the lines that belong to the page before or after.
- **Re-OCR PDF Selection With** does the same for the part you selected in the Original pane.
- **Re-OCR All Pages With** reads the whole book again. Pages you have edited are left alone.

## Validate and compare

- **Validate EPUB…** (⌃⌘V) checks the book against the EPUB standard. It needs epubcheck: `brew install epubcheck`.
- **Compare EPUBs…** shows two EPUBs side by side with their differences. To read two editions of a work beside each other, use *Compare with Another Edition…* in the Library instead.
- **Show Correction Trail…** is for books converted by earlier versions. It lists the suggestions of a cleanup pass that has since been removed.

## Join and split files

The File menu joins and splits files without opening the editor: *Join PDFs…*, *Split PDF…*, *Split Two-Up PDF…*, *Join EPUBs…* and *Split EPUB…*.
