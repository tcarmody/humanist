# Finding misread words, 2026-12-29

What tells us which words of a scanned page to check? Tested on the 45
proofread pages of `surya2.5-2026-12-29.md`.

## First test: which signal finds errors

Apple Vision's text, line by line: 29,692 words, 408 of them wrong.

| Signal | Flags per page | Flags that are errors | Errors found |
|---|---|---|---|
| Tesseract reads it differently | 17.8 | 42% | 83% |
| Not in the Mac's dictionary | 17.0 | 23% | 42% |
| Vision's second guesses differ | 120.0 | 4% | 54% |
| Has a digit | 32.3 | 11% | 41% |
| Vision without language correction differs | 4.0 | 26% | 11% |
| Vision's confidence is low | 0.5 | 0% | 0% |

Vision's confidence was 1 for every word it got wrong. So the app reads
the page again with Tesseract and compares.

## As built into Humanist

Whole pages of text after reflow, which is harder than single lines: 675 of
29,503 words count as wrong. "Default" is what the window stops at.

| Vision's text | Pages | Wrong words | Flags per page | Flags that are errors | Errors found |
|---|---|---|---|---|---|
| Walden | 10 | 8 | 0.8 | 88% | 88% |
| Britannica | 9 | 183 | 20.7 | 76% | 77% |
| Babbage | 8 | 75 | 6.8 | 78% | 56% |
| Economic Journal | 6 | 69 | 10.5 | 79% | 72% |
| **These four** | 33 | 335 | 9.4 | 77% | 72% |
| Britannica, table pages | 6 | 254 | 30.7 | 74% | 54% |
| Popular Science, half tables | 4 | 85 | 15.0 | 62% | 44% |
| Verse | 2 | 1 | 0 | – | 0% |
| **All** | 45 | 675 | 12.3 | 74% | 61% |

Surya's text has fewer errors, so there is less to find: on the first four
books 90 wrong words, 4.8 flags per page, 33% of them errors, 59% of the
errors found. On all 45 pages: 345, 8.5, 33%, 36%.

Including words that aren't in the dictionary finds 79% instead of 72% in
the first four books, but gives 20.7 flags per page instead of 9.4. Only
one in sixteen of the extra ones is an error, so it is off by default.

The rules were tuned on these same pages. Expect somewhat less on others.

## The rules

- Tesseract's word is looked up by its place on the page, not its order.
- A number is doubtful whenever the readings differ.
- Another word is doubtful when the other reading is a real word that looks
  similar, or when the text isn't a word. For text from another engine,
  both readers must differ from a real word.
- A reading that is only a neighbour, half of the word, or the word
  without its accents doesn't count.
- When the readers agree on a non-word that one common confusion explains
  ("inakes" for "makes", "2oth" for "20th"), it is doubtful too.

## What it can't catch

- Errors both readers make that give a real word: "pot" for "not".
- Vision's inventions where Tesseract sees nothing, such as a line of
  nonsense at the edge of a page.
- Names both readers get wrong, unless words not in the dictionary are included.
- Words left out, and text in the wrong order. Many of the "errors" missed
  in tables are right words in the wrong place.

On pages Tesseract reads badly, right words are flagged. In one table it
read a clear 25 as 20 or 29 five times.

## How it was scored

A word is right when it stands next to the same neighbour as in the
proofread text, ignoring case, punctuation and kinds of dashes. Broken
words at line ends and words whose neighbours are both misread are
allowed for. Lines that aren't in the proofread text were left out. The
running heads of three books were added to it, as it lacks them.

## Commands

    HUMANIST_PROOF_IMAGES=<folder of page images> \
    HUMANIST_PROOF_OUT=<result.json> \
    HUMANIST_PROOF_TEXT=<{"page": "text"}.json, for another engine's text> \
    swift test --filter ProofreaderTests/test_probe_on_scans

It takes about two seconds a page and writes every word with its flag. An
early version of the scripts for the first test and the scoring is in the
git history, in `Tools/proofreading-test` at 35b967c. It lacks the later
corrections: words broken across lines, dashes, misread neighbours and
running heads.
