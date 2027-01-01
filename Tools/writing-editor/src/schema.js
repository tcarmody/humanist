import { Schema } from "prosemirror-model"

// The same as DraftSpan.Look in Sources/Writing/DraftBlock.swift.
export const looks = {
  strong: 1, em: 2, small_caps: 4, superscript: 8, subscript: 16, struck: 32, underline: 64,
}

const mark = (tag, more = {}) => ({ parseDOM: [{ tag }], toDOM: () => [tag, 0], ...more })

const block = (tag, more = {}) => ({
  group: "block", content: "inline*", defining: true,
  parseDOM: [{ tag }], toDOM: () => [tag, 0], ...more,
})

export const schema = new Schema({
  nodes: {
    doc: { content: "section+" },
    // A piece of the outline. Its title stays when its text is deleted.
    section: {
      content: "title block+", isolating: true, defining: true, selectable: false,
      attrs: { id: { default: "" }, depth: { default: 0 }, hint: { default: "" } },
      parseDOM: [{
        tag: "section",
        getAttrs: dom => ({ id: dom.dataset.id, depth: +dom.dataset.depth, hint: "" }),
      }],
      toDOM: node => ["section", { "data-id": node.attrs.id, "data-depth": node.attrs.depth }, 0],
    },
    title: {
      content: "text*", marks: "", isolating: true, defining: true, selectable: false,
      parseDOM: [{ tag: "h1.title" }], toDOM: () => ["h1", { class: "title" }, 0],
    },
    paragraph: block("p"),
    heading: block("h2", {
      attrs: { level: { default: 1 } },
      parseDOM: [{ tag: "h2", getAttrs: dom => ({ level: +dom.dataset.level || 1 }) }],
      toDOM: node => ["h2", { "data-level": node.attrs.level }, 0],
    }),
    quotation: block("p", {
      parseDOM: [{ tag: "p.quotation", priority: 60 }],
      toDOM: () => ["p", { class: "quotation" }, 0],
    }),
    // Flat, as in DraftBlock: an item knows how deep it is.
    list_item: block("p", {
      attrs: { numbered: { default: false }, level: { default: 0 } },
      parseDOM: [{
        tag: "p.item", priority: 60,
        getAttrs: dom => ({
          numbered: dom.classList.contains("numbered"), level: +dom.dataset.level || 0,
        }),
      }],
      toDOM: node => ["p", {
        class: node.attrs.numbered ? "item numbered" : "item bullet",
        "data-level": node.attrs.level, style: `--level: ${node.attrs.level}`,
      }, 0],
    }),
    text: { group: "inline" },
    hard_break: {
      group: "inline", inline: true, selectable: false,
      parseDOM: [{ tag: "br" }], toDOM: () => ["br"], leafText: () => "\n",
    },
    // Its words aren't here: see cite.js.
    citation: {
      group: "inline", inline: true, atom: true, selectable: false, draggable: false,
      attrs: { source: {}, pages: { default: "" }, text: { default: "" } },
      parseDOM: [], toDOM: () => ["span", { class: "citation" }],
    },
    footnote: {
      // Isolating, so that pasted text which ends with a note isn't joined
      // with what follows inside the note.
      group: "inline", inline: true, atom: true, selectable: false, draggable: false, isolating: true,
      content: "note_line+",
      parseDOM: [{ tag: "span.note" }], toDOM: () => ["span", { class: "note" }, 0],
    },
    note_line: {
      content: "(text | hard_break | citation)*",
      parseDOM: [{ tag: "span.note-line" }], toDOM: () => ["span", { class: "note-line" }, 0],
    },
  },
  marks: {
    link: {
      attrs: { href: {} }, inclusive: false,
      parseDOM: [{ tag: "a[href]", getAttrs: dom => ({ href: dom.getAttribute("href") }) }],
      toDOM: node => ["a", { href: node.attrs.href, title: node.attrs.href }, 0],
    },
    strong: mark("strong"),
    em: mark("em"),
    small_caps: {
      parseDOM: [{ tag: "span.small-caps" }], toDOM: () => ["span", { class: "small-caps" }, 0],
    },
    superscript: mark("sup", { excludes: "superscript subscript" }),
    subscript: mark("sub", { excludes: "superscript subscript" }),
    struck: mark("s"),
    underline: mark("u"),
  },
})
