// Between the editor's document and the blocks Humanist stores.
// A block is {k, n?, o?, s}: kind (p, h, q, l), level, numbered, spans.
// A span is {t, f?, a?} (text, look, link), {n} (the lines of a note) or
// {c, p, t} (a citation: source, pages, and words for where that is unknown).
import { Fragment } from "prosemirror-model"
import { schema, looks } from "./schema.js"

const { nodes, marks } = schema

function marksOf(span) {
  const out = []
  if (span.a) out.push(marks.link.create({ href: span.a }))
  for (const name in looks) if ((span.f ?? 0) & looks[name]) out.push(marks[name].create())
  return out
}

export function inlineNodes(spans, notes = true) {
  const out = []
  for (const span of spans) {
    if (span.n) {
      if (notes) out.push(nodes.footnote.create(null, noteLines(span.n)))
      continue
    }
    if (span.c) {
      out.push(nodes.citation.create({ source: span.c, pages: span.p ?? "", text: span.t ?? "" }))
      continue
    }
    const set = marksOf(span)
    span.t.split("\n").forEach((text, index) => {
      if (index) out.push(nodes.hard_break.create(null, null, set))
      if (text) out.push(schema.text(text, set))
    })
  }
  return out
}

export function noteLines(lines) {
  return (lines.length ? lines : [[]])
    .map(spans => nodes.note_line.create(null, inlineNodes(spans, false)))
}

export function blockNode(block) {
  const content = inlineNodes(block.s)
  switch (block.k) {
    case "h": return nodes.heading.create({ level: block.n ?? 1 }, content)
    case "q": return nodes.quotation.create(null, content)
    case "l": return nodes.list_item.create({ numbered: !!block.o, level: block.n ?? 0 }, content)
    default: return nodes.paragraph.create(null, content)
  }
}

export function sectionNode({ id, depth, title, hint, blocks }) {
  return nodes.section.create({ id, depth, hint: hint ?? "" }, [
    nodes.title.create(null, title ? schema.text(title) : null),
    ...(blocks.length ? blocks.map(blockNode) : [nodes.paragraph.create()]),
  ])
}

/// A note or a citation, and not words.
export const isObject = span => !!(span.n || span.c)

export function spansOf(node) {
  const out = []
  node.forEach(child => {
    if (child.type == nodes.footnote) return out.push({ n: linesOf(child) })
    if (child.type == nodes.citation) {
      const { source, pages, text } = child.attrs
      return out.push({ c: source, p: pages, t: text })
    }
    const span = { t: child.isText ? child.text : "\n" }
    let look = 0
    for (const mark of child.marks) {
      if (mark.type == marks.link) span.a = mark.attrs.href
      else look |= looks[mark.type.name]
    }
    if (look) span.f = look
    const last = out[out.length - 1]
    if (last && !isObject(last) && last.f === span.f && last.a === span.a) last.t += span.t
    else out.push(span)
  })
  return out
}

export const linesOf = note => note.content.content.map(spansOf)

export function blockOf(node) {
  const s = spansOf(node)
  switch (node.type) {
    case nodes.heading: return { k: "h", n: node.attrs.level, s }
    case nodes.quotation: return { k: "q", s }
    case nodes.list_item: return { k: "l", o: node.attrs.numbered, n: node.attrs.level, s }
    default: return { k: "p", s }
  }
}

/// The words between two places, without the notes. Paragraphs are `gap`
/// apart.
export function wordsBetween(content, from, to, gap) {
  let out = "", isFirst = true
  content.nodesBetween(from, to, (node, pos) => {
    if (node.type == nodes.footnote) return false
    if (node.isTextblock) { if (!isFirst) out += gap; isFirst = false }
    if (node.isText) out += node.text.slice(Math.max(from - pos, 0), to - pos)
    if (node.type == nodes.hard_break) out += "\n"
  })
  return out
}

export const titleOf = section => section.firstChild.textContent

/// Empty for a section where nothing has been written.
export function blocksOf(section) {
  const out = section.content.content.slice(1).map(blockOf)
  return out.length == 1 && out[0].k == "p" && !out[0].s.length ? [] : out
}

export const bodyOf = section => Fragment.from(section.content.content.slice(1))
