# Surya 2.5 and Apple's document reader, 2026-12-29

45 scanned public-domain pages, with proofread text: Walden (prose),
Encyclopaedia Britannica 11th ed. (two close columns), Babbage's
*Economy of Machinery* (tables, contents, index), *Economic Journal*,
*Popular Science Monthly* and verse. Run on an M5 laptop.

| Engine alone | Characters wrong | Words wrong | Words found |
|---|---|---|---|
| Apple Vision | 36.4% | 44.2% | 93.6% |
| `RecognizeDocumentsRequest` | 44.8% | 53.4% | 91.7% |
| Surya 2.5 | 3.7% | 6.0% | 99.3% |

- On plain prose all three are under 0.2%. Apple's errors are mostly
  reading order: with its lines sorted by column, Britannica drops from
  about 48% to 3%.
- Tables (32 real ones): Surya got 85% of cells right, Apple 12%.
  Reading each table again from a 2× crop more than doubles Apple's
  number of correct cells.
- Apple's paragraphs, titles and lists are unreliable, and its line
  confidence stays near 0.6 even for perfect text.

## Surya 2.5 in practice

- `surya-ocr` 0.24.1 with llama.cpp b13792 and the 1.4 GB GGUF model.
  The faults seen with Surya 2 in June are gone.
- 21 s a page on average (9 s for prose, up to 47 s for dense pages).
  Four pages at once take about half as long per page.
- `llama-server` uses 1.6 to 6 GB, Python up to 1.3 GB.
- It sometimes writes a wrong digit (1866 for 1869), and it repeated one
  60-word passage. Nothing in the output marks these.
- If Python is killed, `llama-server` keeps running. The sidecar stops
  such leftovers the next time it starts.

## As built into Humanist

`compare-corpus --mode surya-2.5` on the same pages: 4.7% of characters
and 7.6% of words wrong, against 8.4% and 12.6% for `local`. It counts
capitals and dot leaders, so its numbers are higher than those above;
the converter itself loses nothing measurable. 86% of table cells are
right, with no false tables. 12 s a page, four pages at a time, and up
to about 8 GB of memory in all.
