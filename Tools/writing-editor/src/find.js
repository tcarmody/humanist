// Finds words in the draft, its titles and its notes.
import { Plugin, PluginKey, TextSelection } from "prosemirror-state"
import { Decoration, DecorationSet } from "prosemirror-view"
import { closeNote, openNoteAt } from "./notes.js"
import { schema } from "./schema.js"

const key = new PluginKey("find")
const none = { text: "", found: [], at: -1, marks: DecorationSet.empty }

/// One letter for one, so that places in the result are places in the text.
function plain(text) {
  let out = ""
  for (const letter of text.replace(/[‘’]/g, "'").replace(/[“”]/g, '"').replace(/\u00a0/g, " ").split("")) {
    const low = letter.toLowerCase()
    out += low.length == 1 ? low : letter
  }
  return out
}

function search(doc, text) {
  const wanted = plain(text), out = []
  if (!wanted) return out
  let note = null
  doc.descendants((node, pos) => {
    if (node.type == schema.nodes.footnote) note = { pos, end: pos + node.nodeSize }
    if (!node.isTextblock) return
    let all = ""
    const places = []
    node.forEach((child, offset) => {
      const from = pos + 1 + offset
      const text = child.isText ? plain(child.text) : child.type == schema.nodes.hard_break ? " " : "\u0000"
      for (let i = 0; i < text.length; i++) places.push(from + i)
      all += text
    })
    for (let i = all.indexOf(wanted); i >= 0; i = all.indexOf(wanted, i + wanted.length)) {
      out.push({
        from: places[i], to: places[i + wanted.length - 1] + 1,
        note: note && pos < note.end ? note.pos : null,
      })
    }
  })
  return out.sort((a, b) => a.from - b.from)
}

function result(doc, text, at) {
  const found = search(doc, text)
  at = Math.min(at, found.length - 1)
  return {
    text, found, at,
    marks: DecorationSet.create(doc, found.map(({ from, to, note }, i) => note == null
      ? Decoration.inline(from, to, { class: i == at ? "found now" : "found" })
      : Decoration.node(note, note + doc.nodeAt(note).nodeSize, { class: i == at ? "found now" : "found" }))),
  }
}

export const finding = new Plugin({
  key,
  state: {
    init: () => none,
    apply(tr, old) {
      const set = tr.getMeta(key)
      if (set) return set.text ? result(tr.doc, set.text, set.at) : none
      return tr.docChanged && old.text ? result(tr.doc, old.text, old.at) : old
    },
  },
  props: { decorations: state => key.getState(state).marks },
})

export const findState = state => {
  const { found, at } = key.getState(state)
  return { count: found.length, at: at + 1 }
}

/// Scrolls there. The keyboard stays in the search field.
function show(view) {
  const { found, at } = key.getState(view.state), match = found[at]
  if (!match) return
  if (match.note != null) {
    const start = match.note + 1
    openNoteAt(view, match.note, { from: match.from - start, to: match.to - start })
  } else {
    closeNote()
    view.dispatch(view.state.tr.setSelection(TextSelection.create(view.state.doc, match.from, match.to)))
    const mark = view.dom.querySelector(".found.now")
    mark?.scrollIntoView({ block: "center" })
  }
}

/// Mark all, and go to the first one after the cursor.
export function find(view, text) {
  const found = search(view.state.doc, text), { from } = view.state.selection
  const next = found.findIndex(match => match.from >= from)
  view.dispatch(view.state.tr.setMeta(key, { text, at: found.length ? Math.max(next, 0) : -1 }))
  if (text) show(view)
}

export function step(view, by) {
  const { text, found, at } = key.getState(view.state)
  if (!found.length) return
  view.dispatch(view.state.tr.setMeta(key, { text, at: (at + by + found.length) % found.length }))
  show(view)
}

const put = (tr, { from, to }, text) => text
  ? tr.replaceWith(from, to, schema.text(text, tr.doc.resolve(from).marksAcross(tr.doc.resolve(to)) ?? []))
  : tr.delete(from, to)

export function replace(view, text) {
  const { text: wanted, found, at } = key.getState(view.state)
  if (!found[at]) return
  const end = found[at].from + text.length
  closeNote()
  view.dispatch(put(view.state.tr, found[at], text))
  const now = key.getState(view.state).found, next = now.findIndex(match => match.from >= end)
  view.dispatch(view.state.tr.setMeta(key, { text: wanted, at: now.length ? Math.max(next, 0) : -1 }))
  show(view)
}

export function replaceAll(view, text) {
  const { found } = key.getState(view.state), tr = view.state.tr
  closeNote()
  for (const match of [...found].reverse()) put(tr, match, text)
  if (tr.docChanged) view.dispatch(tr)
}
