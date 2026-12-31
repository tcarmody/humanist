# Repeats and lists of sources in library chat, 2026-12-31

Library chat ranked the same passage once for every copy of a book, and put
bibliographies and bare citations high because they name the subject. Now a
passage that repeats one already chosen is left out, and lists of sources come
after prose. The rules are in `PassageSelection.swift`.

## Result

36 questions on a copy of a real library (3,450 books, 6.7 million passages),
first 12 passages, marked without showing which ranking they came from. A
repeated passage counts as relevant once.

| Questions | Repeats | Relevant |
|---|---|---|
| 12 used to write the rules | 16 → 0 | 56 → 71 |
| 12 used to correct them | 20 → 0 | 46 → 56 |
| 12 new ones, final code | 19 → 0 | 68 → 79 |

- Lists of sources on the 12 new questions: 11 → 3.
- One question lost a passage: a citation that also says who made the remark.
- A search takes 0.09 s instead of 0.08 s.
- The search depth must not grow with the number of hits asked for. At 192
  instead of 96, one question fell from 10 relevant passages to 7.

## Limits

- One judge, and mostly questions about literature and philosophy.
- Other translations of a passage aren't noticed as repeats, nor are
  copies divided into much longer or shorter paragraphs.
- Chronology lines, such as a date of birth, can be taken for a citation.
- Index lines of 60 characters or more are mostly not recognized.

The probe is `LibraryRankingTests.test_probe_ranking`.
