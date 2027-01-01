// Citations. A citation names a source of the project; its words come from
// Humanist and depend on whether the source was cited before.
import { closeHistory } from "prosemirror-history"
import { TextSelection } from "prosemirror-state"
import { schema } from "./schema.js"
import { tell } from "./tell.js"

const { nodes } = schema

/// By source: how it is written the first time and later, as spans.
let forms = {}
/// Cited in the part of the draft before what is shown.
let earlier = new Set()
/// Where each source is cited first, in the whole document.
let firsts = new Map()
let order = ""
/// What shows citations, and has to be told when their words change.
export const showing = new Set()

const joined = (spans, text) => {
  const out = spans.map(span => ({ ...span })), last = out.at(-1)
  if (last && !last.f) last.t += text; else out.push({ t: text })
  return out
}

function spansOf({ source, pages, text }, isFirst) {
  const form = forms[source]
  if (!form) return [{ t: text || "[source]" }]
  const spans = isFirst ? form.note : form.short
  // As SourceForms.spans in Sources/Writing/Citation.swift.
  if (spans.at(-1)?.t.endsWith(":")) {
    return pages ? joined(spans, " " + pages)
      : spans.map((span, i) => i == spans.length - 1 ? { ...span, t: span.t.slice(0, -1) } : span)
  }
  return pages ? joined(spans, ", " + pages) : spans
}

const plain = spans => spans.map(span => span.t).join("")
export const shortText = attrs => plain(spansOf(attrs, false))

/// `pos` is where it is in the document, and not in its note.
export const spansAt = (node, pos) => spansOf(node.attrs, firsts.get(node.attrs.source) == pos)

/// For words that leave the editor: the whole reference once.
export function spansIn(seen) {
  return node => {
    const isFirst = !seen.has(node.attrs.source)
    seen.add(node.attrs.source)
    return spansOf(node.attrs, isFirst)
  }
}

/// A note's words. `pos` is the note's place.
export function noteText(note, pos) {
  const lines = []
  note.forEach((line, offset) => {
    let out = ""
    line.forEach((child, at) => {
      out += child.isText ? child.text : child.type == nodes.citation
        ? plain(spansAt(child, pos + 2 + offset + at)) : "\n"
    })
    lines.push(out)
  })
  return lines.join("\n")
}

export function fill(element, spans) {
  element.replaceChildren(...spans.map(({ t, f }) => {
    if (!((f ?? 0) & 2)) return document.createTextNode(t)
    return Object.assign(document.createElement("em"), { textContent: t })
  }))
}

// MARK: - Order

/// After every change, because moving or deleting a citation changes what
/// the ones after it say.
export function count(doc) {
  firsts = new Map()
  let now = ""
  doc.descendants((node, pos) => {
    if (node.type != nodes.citation) return
    const { source } = node.attrs
    now += source + " "
    if (!earlier.has(source) && !firsts.has(source)) firsts.set(source, pos)
  })
  if (now != order) { order = now; refresh() }
}

const refresh = () => { for (const one of showing) one.refresh() }

export function setSources(newForms, newEarlier, doc) {
  forms = newForms
  earlier = new Set(newEarlier)
  order = null
  if (doc) count(doc)
}

// MARK: - In the text

/// `base` is where the document of this view is in the whole one.
export class CitationView {
  constructor(node, view, getPos, base = () => 0) {
    Object.assign(this, { node, view, getPos, base })
    this.dom = Object.assign(document.createElement("span"), { className: "citation" })
    this.dom.addEventListener("click", event => {
      event.preventDefault()
      const { source, pages } = this.node.attrs
      editing = { view, pos: getPos() }
      tell({ type: "citation", source, pages, opens: event.metaKey })
    })
    showing.add(this)
    this.refresh()
  }

  refresh() {
    const pos = this.getPos()
    if (pos != null) fill(this.dom, spansAt(this.node, this.base() + pos))
  }

  update(node) {
    if (node.type != nodes.citation) return false
    this.node = node
    this.refresh()
    return true
  }

  destroy() { showing.delete(this) }
  ignoreMutation() { return true }
}

/// The citation that was clicked.
let editing = null

/// Change the citation that was clicked.
export function setCitation(source, pages) {
  const at = editing, node = at && !at.view.isDestroyed && at.view.state.doc.nodeAt(at.pos)
  editing = null
  if (node?.type != nodes.citation) return
  const tr = at.view.state.tr.setNodeMarkup(at.pos, null, make(source, pages).attrs)
  at.view.dispatch(tr.setSelection(TextSelection.create(tr.doc, at.pos + 1)))
  at.view.focus()
}

const make = (source, pages) =>
  nodes.citation.create({ source, pages, text: shortText({ source, pages, text: "" }) })

/// Cites a source at the cursor. In the text that makes a note; in a note
/// the citation goes among its words. `quote` is put before it.
export function cite(view, source, pages, quote) {
  const { state } = view, isNote = state.doc.type == nodes.footnote, tr = closeHistory(state.tr)
  const citation = make(source, pages), { $to } = state.selection
  let pos = $to.pos
  if ($to.parent.type == nodes.title) pos = $to.after() + 1
  if (!tr.doc.resolve(pos).parent.inlineContent) return
  const before = () => {
    const at = tr.doc.resolve(pos), text = at.parent.textBetween(0, at.parentOffset, null, "x")
    return text && !/[\s([“‘—]$/.test(text) ? " " : ""
  }
  const put = node => { tr.insert(pos, node); pos += node.nodeSize }
  const words = (quote ?? "").split(/\s+/).filter(Boolean).join(" ")
  const isLong = !isNote && words.split(" ").length >= 100
  if (isLong) {
    // Chicago sets off a hundred words or more, without quotation marks.
    const at = tr.doc.resolve(pos)
    if (at.parent.content.size) {
      pos = at.after()
      tr.insert(pos, nodes.quotation.create())
      pos += 1
    } else tr.setBlockType(pos, pos, nodes.quotation)
    put(schema.text(words))
  } else if (words) {
    // Marks inside become single ones.
    const inside = words.replace(/^[“"]([^“”"]*)[”"]$/, "$1").replace(/[“]/g, "‘").replace(/[”]/g, "’")
      .replace(/(^|[\s([])"/g, "$1‘").replace(/"/g, "’")
    put(schema.text(`${before()}“${inside}”`))
  }
  if (isNote) {
    if (before()) put(schema.text(" "))
    const isAlone = tr.doc.resolve(pos).parent.content.size == 0
    put(citation)
    if (isAlone) put(schema.text("."))
  } else {
    put(nodes.footnote.create(null, nodes.note_line.create(null, [citation, schema.text(".")])))
  }
  view.dispatch(tr.setSelection(TextSelection.create(tr.doc, pos)).scrollIntoView())
}

/// Backspace and Delete next to a citation take all of it.
const remove = side => (state, dispatch) => {
  const { empty, $from } = state.selection
  const node = side < 0 ? $from.nodeBefore : $from.nodeAfter
  if (!empty || node?.type != nodes.citation) return false
  dispatch?.(state.tr.delete(...(side < 0 ? [$from.pos - 1, $from.pos] : [$from.pos, $from.pos + 1])).scrollIntoView())
  return true
}
export const removeBefore = remove(-1), removeAfter = remove(1)
