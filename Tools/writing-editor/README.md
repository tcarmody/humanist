# The page for writing drafts

The text in Humanist's Writing window is written in a web page made from this folder with [ProseMirror](https://prosemirror.net). The built page is `Sources/Humanist/Resources/Writing/editor.html`. It is checked in, so building Humanist doesn't need Node.

After a change here:

```
npm ci
npm run build
npm install --no-save playwright && npx playwright install chromium   # once
npm test
```

- `src/schema.js`: what a draft can contain, the same as `DraftBlock` in `Sources/Writing`.
- `src/blocks.js`: between the page's document and the JSON of `DraftJSON.swift`.
- `src/edit.js`: keys, and what keeps sections apart.
- `src/notes.js`, `src/find.js`, `src/html.js`: footnotes, find and replace, and reading what Word and Google Docs put on the clipboard.
- `src/main.js`: the functions Humanist calls and the messages it gets (`DraftEditor.swift`).
