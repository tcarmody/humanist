// Copying and pasting.
import { Fragment, Slice } from "prosemirror-model"
import { blockNode, linesOf, wordsBetween } from "./blocks.js"
import { fill, spansIn } from "./cite.js"
import { readHTML } from "./html.js"
import { schema } from "./schema.js"
import { tell } from "./tell.js"

const { nodes } = schema

const clipboardSerializer = {
  serializeFragment(fragment, _options, target) {
    const out = target ?? document.createDocumentFragment(), lines = [], cited = spansIn(new Set())
    const inline = (node, parent) => node.forEach(child => {
      let at = parent
      for (const mark of child.marks) {
        const [tag, attrs] = mark.type.spec.toDOM(mark)
        const element = document.createElement(tag)
        if (typeof attrs == "object") for (const name in attrs) element.setAttribute(name, attrs[name])
        if (mark.type.name == "small_caps") element.style.fontVariant = "small-caps"
        at = at.appendChild(element)
      }
      if (child.isText) at.append(child.text)
      else if (child.type == nodes.hard_break) at.append(document.createElement("br"))
      else if (child.type == nodes.citation) {
        const span = at.appendChild(document.createElement("span"))
        const { source, pages, text } = child.attrs
        span.dataset.cite = JSON.stringify({ c: source, p: pages, t: text })
        fill(span, cited(child))
      }
      else {
        const sup = at.appendChild(document.createElement("sup"))
        lines.push(child)
        sup.textContent = lines.length
        sup.dataset.note = JSON.stringify(linesOf(child))
      }
    })
    const block = node => {
      // Words from one paragraph go into a line elsewhere, and don't start
      // one.
      const tag = {
        heading: "h2", quotation: "blockquote", list_item: "li",
      }[node.type.name] ?? (fragment.childCount == 1 ? "span" : "p")
      const element = document.createElement(tag)
      if (node.type == nodes.heading) element.dataset.level = node.attrs.level
      if (tag == "li") {
        // Other apps need a list around it.
        const name = node.attrs.numbered ? "ol" : "ul"
        let list = out.lastElementChild?.localName == name ? out.lastElementChild
          : out.appendChild(document.createElement(name))
        for (let i = 0; i < node.attrs.level; i++) {
          const last = list.lastElementChild ?? list.appendChild(document.createElement("li"))
          list = last.lastElementChild?.localName == name ? last.lastElementChild
            : last.appendChild(document.createElement(name))
        }
        list.append(element)
      } else out.append(element)
      inline(node, element)
    }
    fragment.forEach(block)
    if (out.firstElementChild) out.firstElementChild.dataset.humanist = JSON.stringify(fragment.toJSON())
    if (lines.length) {
      // For apps that don't know about `data-note`.
      const notes = out.appendChild(document.createElement("div"))
      notes.dataset.notes = ""
      lines.forEach((note, index) => {
        const p = notes.appendChild(document.createElement("p"))
        p.append(`${index + 1}. `)
        note.forEach((line, _offset, i) => {
          if (i) p.append(document.createElement("br"))
          inline(line, p)
        })
      })
    }
    return out
  },
}

/// Paragraphs only, without the sections they are in.
function flat({ content }) {
  const out = []
  const add = node => {
    if (node.type == nodes.title) out.push(nodes.heading.create({ level: 1 }, node.content))
    else if (node.isTextblock) out.push(node)
    else node.forEach(add)
  }
  if (content.firstChild?.isInline) out.push(nodes.paragraph.create(null, content))
  else content.forEach(add)
  return new Slice(Fragment.from(out), out.length ? 1 : 0, out.length ? 1 : 0)
}

/// Exactly what was copied here, with its spaces. Null if it is damaged.
function own(dom) {
  const json = dom.querySelector("[data-humanist]")?.dataset.humanist
  try {
    const content = Fragment.fromJSON(schema, JSON.parse(json))
    content.forEach(node => node.check())
    return content.content.every(node => node.isTextblock) ? content.content : null
  } catch { return null }
}

const withoutNotes = content => {
  const out = []
  content.forEach(node => { if (node.type != nodes.footnote) out.push(node) })
  return Fragment.from(out)
}

/// What an editor does with the clipboard. Its paragraphs are of `kind`:
/// notes hold lines, and no notes.
export function clipboard(kind) {
  const isNote = kind == nodes.note_line
  const fit = node => isNote ? kind.create(null, withoutNotes(node.content))
    : node.type == nodes.note_line ? nodes.paragraph.create(null, node.content) : node
  return {
    clipboardSerializer,
    clipboardTextSerializer: ({ content }) => wordsBetween(content, 0, content.size, "\n\n"),
    transformCopied: flat,
    transformPastedHTML(html) {
      html = html.replace(/\sdata-pm-slice=("[^"]*"|'[^']*')/g, "")
      // ProseMirror writes the rules of a style sheet into each element, and
      // the browser then drops what it doesn't know: Word's marks for lists
      // and notes. Word says all that matters in the elements.
      return /urn:schemas-microsoft-com|mso-/.test(html) ? html.replace(/<style[^]*?<\/style>/gi, "") : html
    },
    clipboardParser: {
      parseSlice: dom => new Slice(
        Fragment.from((own(dom) ?? readHTML(dom).map(blockNode)).map(fit)), 0, 0),
    },
    /// Whole paragraphs go above the one the cursor is at the start of,
    /// which stays what it is.
    handlePaste(view, _event, { content }) {
      const { state } = view, { $from, empty } = state.selection, last = content.lastChild
      if (!empty || $from.parentOffset || content.childCount < 2 || last.content.size) return false
      if (isNote ? $from.depth != 1 : $from.node(-1).type != nodes.section || $from.parent.type == nodes.title) return false
      view.dispatch(state.tr.insert($from.before(), content.cut(0, content.size - last.nodeSize))
        .scrollIntoView().setMeta("paste", true).setMeta("uiEvent", "paste"))
      return true
    },
    clipboardTextParser(text, $context) {
      const marks = $context.marks()
      const lines = text.split(/(?:\r\n?|\n)+/)
      // A line break at the end, as from a whole line, isn't a paragraph.
      if (lines.length > 1 && !lines.at(-1)) lines.pop()
      return new Slice(Fragment.from(lines.map(line => kind.create(null, line ? schema.text(line, marks) : null))), 1, 1)
    },
  }
}

/// The browser cleans what other apps put on the clipboard, and Word's
/// footnotes go with it. So Humanist reads it and calls `draft.paste`. Text
/// from this editor is all there already.
export function pasteByHumanist(_view, event) {
  const html = event.clipboardData?.getData("text/html") ?? ""
  if (!window.webkit?.messageHandlers?.draft || html.includes("data-humanist")) return false
  event.preventDefault()
  tell({ type: "paste", hasHTML: [...event.clipboardData?.types ?? []].includes("text/html") })
  return true
}
