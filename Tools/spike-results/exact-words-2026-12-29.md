# Exact words and scraps in library chat, 2026-12-29

Library chat ranks passages by meaning. Two changes were tested on a copy of
a real library: looking up exact words in the full-text index, and moving
passages under 60 characters (headings, index lines) behind the others.

**Result:** quoted phrases are looked up, scraps go last. Single words of a
question are not looked up.

## How it was tested

- 3,450 books and 10.5 million passages in the full-text index. Only 6 books
  (27,235 passages) had embeddings.
- 40 questions about those 6 books. The first 24 led to the final rules, so 16
  new ones were written before their rankings were seen.
- The first 12 passages of every ranking were pooled, shuffled and marked
  relevant or not without showing which ranking gave them.
- The probe is `LibraryRankingTests.test_probe_ranking`.

In the tables, each cell is: relevant passages in the first 12 / questions
with none / mean reciprocal rank.

## Final comparison

First 24 questions:

| Ranking | Names (8) | Numbers (5) | Phrases (3) | Ideas (8) | All |
|---|---|---|---|---|---|
| Before | 29 / 2 / 0.59 | 8 / 2 / 0.33 | 5 / 2 / 0.17 | 24 / 3 / 0.42 | 66 / 9 / 0.43 |
| Phrases | 29 / 2 / 0.59 | 8 / 2 / 0.33 | 11 / 0 / 0.33 | 24 / 3 / 0.42 | 72 / 7 / 0.45 |
| No scraps | 30 / 2 / 0.67 | 8 / 2 / 0.43 | 6 / 2 / 0.17 | 37 / 1 / 0.60 | 81 / 7 / 0.53 |
| **Both** | 30 / 2 / 0.67 | 8 / 2 / 0.43 | 14 / 0 / 0.58 | 37 / 1 / 0.60 | **89 / 5 / 0.58** |

16 new questions:

| Ranking | Names (4) | Numbers (3) | Phrases (4) | Ideas (5) | All |
|---|---|---|---|---|---|
| Before | 10 / 1 / 0.58 | 11 / 1 / 0.40 | 3 / 2 / 0.38 | 10 / 0 / 0.37 | 34 / 4 / 0.43 |
| Phrases | 10 / 1 / 0.58 | 11 / 1 / 0.40 | 13 / 0 / 0.79 | 10 / 0 / 0.37 | 44 / 2 / 0.53 |
| No scraps | 10 / 1 / 0.50 | 11 / 1 / 0.67 | 3 / 2 / 0.50 | 13 / 0 / 0.42 | 37 / 4 / 0.50 |
| **Both** | 10 / 1 / 0.50 | 11 / 1 / 0.67 | 16 / 0 / 0.81 | 13 / 0 / 0.42 | **50 / 2 / 0.58** |

- No question lost relevant passages with both changes. In one name question
  the first relevant passage moved from place 1 to place 2.
- Before, 143 of the 480 places went to passages under 60 characters, none of
  them relevant. With both changes it is 7.
- Of the few short passages that hold a quoted phrase, 2 were relevant. The
  rule moves them back too.
- Phrase lookup took 0.06 to 0.11 s (median) and 0.5 s at worst. A question
  without a quotation is not looked up.

## Single words, tried first and dropped

Names, numbers and other rare words of the question were looked up too, on the
first 24 questions. Scraps were not moved in this comparison.

| Ranking | Names (8) | Numbers (5) | Phrases (3) | Ideas (8) | All |
|---|---|---|---|---|---|
| Before | 29 / 2 / 0.59 | 8 / 2 / 0.33 | 5 / 2 / 0.17 | 24 / 3 / 0.42 | 66 / 9 / 0.43 |
| 12 exact, books with embeddings | 30 / 1 / 0.59 | 7 / 2 / 0.25 | 6 / 1 / 0.33 | 18 / 2 / 0.25 | 61 / 6 / 0.37 |
| 6 exact, books with embeddings | 31 / 1 / 0.57 | 9 / 2 / 0.27 | 6 / 1 / 0.33 | 18 / 3 / 0.22 | 64 / 7 / 0.36 |
| 12 exact, all books | 30 / 2 / 0.59 | 8 / 2 / 0.30 | 10 / 1 / 0.28 | 19 / 3 / 0.41 | 67 / 8 / 0.43 |
| 3 exact, all books | 30 / 2 / 0.59 | 9 / 2 / 0.30 | 8 / 1 / 0.28 | 21 / 3 / 0.42 | 68 / 8 / 0.43 |
| 6 exact, rare words only | 30 / 2 / 0.58 | 7 / 2 / 0.33 | 5 / 2 / 0.17 | 24 / 3 / 0.42 | 66 / 9 / 0.43 |
| 12 exact, half weight | 29 / 2 / 0.59 | 8 / 2 / 0.33 | 5 / 2 / 0.17 | 24 / 3 / 0.42 | 66 / 9 / 0.43 |

Ordinary words brought in passages that share a word with the question but not
its subject, and pushed out better ones. Questions about ideas suffered most.
That draft also judged a phrase by its rarest word, so a rare phrase made of
common words was never looked up. Now the phrase itself is counted.

## Limits

- The test is small: 40 questions, 7 of them with a phrase, 6 books, one judge.
  Differences of a few passages mean little.
- Several books quote the same sentence, and each copy counts as relevant.
  That makes the gain for phrases look larger.
- Marking was blind, except for one phrase passage added to the marks after
  the scores of the single-word comparison were seen.
