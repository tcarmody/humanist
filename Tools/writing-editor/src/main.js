// The editor in the Writing window. Humanist calls the functions of
// `draft`, and gets messages through `tell`.
import { history, redo, undo } from "prosemirror-history"
import { Fragment, Slice } from "prosemirror-model"
import { EditorState, Plugin, TextSelection } from "prosemirror-state"
import { Decoration, DecorationSet, EditorView } from "prosemirror-view"
import { blockNode, blocksOf, sectionNode, linesOf, titleOf, wordsBetween } from "./blocks.js"
import {
  acrossSections, keepsSections, keys, kindAt, linkAt, setKind, setLink, toggle, typing,
} from "./edit.js"
import { find, finding, findState, replace, replaceAll, step } from "./find.js"
import { readHTML } from "./html.js"
import { addNote, closeNote, noteView, NoteView, placeNote, withoutSlice } from "./notes.js"
import { schema } from "./schema.js"

const { nodes } = schema
/// Which `load` the text is from, so that Humanist knows what was seen.
let version = 0
const tell = message => window.webkit?.messageHandlers?.draft?.postMessage(message)

let view = null

// MARK: - What is shown

/// A section without text shows what it is to be about.
const hints = new Plugin({
  props: {
    decorations(state) {
      const out = []
      state.doc.forEach((section, offset) => {
        if (!section.firstChild.content.size) {
          out.push(Decoration.node(offset + 1, offset + 3, { class: "empty", "data-hint": "Untitled" }))
        }
        if (section.childCount != 2) return
        const body = section.child(1), from = offset + 1 + section.child(0).nodeSize
        if (body.type == nodes.paragraph && !body.content.size) {
          const hint = section.attrs.hint || "Write here"
          out.push(Decoration.node(from, from + 2, {
            class: hint.length > 50 ? "empty long" : "empty", "data-hint": hint,
          }))
        }
      })
      return DecorationSet.create(state.doc, out)
    },
  },
})

// MARK: - Telling Humanist

const dirty = new Map()
let sendsAt = 0, timer = null

/// The first change goes out at once, those right after it together.
function send() {
  clearTimeout(timer)
  timer = null
  sendsAt = Date.now() + 100
  for (const [id, { text, title }] of dirty) {
    const section = sectionWith(id)?.node
    if (!section) continue
    if (title) tell({ type: "title", id, version, title: titleOf(section).toWellFormed() })
    if (text) tell({ type: "text", id, version, blocks: JSON.stringify(blocksOf(section)) })
  }
  dirty.clear()
}

function sectionWith(id) {
  let out = null
  view.state.doc.forEach((node, pos) => { if (node.attrs.id == id) out = { node, pos } })
  return out
}

function noteChanges(before, after) {
  if (before == after) return
  for (let i = 0; i < after.childCount; i++) {
    const old = before.maybeChild(i), now = after.child(i)
    if (old == now || !old) continue
    const id = now.attrs.id, was = dirty.get(id) ?? {}
    if (!old.firstChild.eq(now.firstChild)) was.title = true
    if (old.childCount != now.childCount
      || now.content.content.some((child, i) => i && child != old.child(i))) was.text = true
    if (was.title || was.text) dirty.set(id, was)
  }
  if (!dirty.size) return
  const wait = sendsAt - Date.now()
  if (wait <= 0) send(); else timer ??= setTimeout(send, wait)
}

let lastState = ""
function tellState() {
  if (!view) return
  const note = noteView(), state = (note ?? view).state, { selection } = state
  const $at = view.state.selection.$from
  const marks = state.storedMarks ?? (selection.empty ? selection.$from.marks() : null)
  const look = {}
  for (const name in schema.marks) {
    const type = schema.marks[name]
    look[name] = marks ? !!type.isInSet(marks) : state.doc.rangeHasMark(selection.from, selection.to, type)
  }
  const words = selection.empty ? 0
    : wordsBetween(state.doc, selection.from, selection.to, "\n")
      .split(/\s+/).filter(word => /[\p{L}\p{N}]/u.test(word)).length
  const message = {
    type: "state", kind: note ? "note" : kindAt(view.state), look: Object.keys(look).filter(n => look[n]),
    section: $at.depth ? $at.node(1).attrs.id : "", selectedWords: words,
    canUndo: undo(view.state), canRedo: redo(view.state), find: findState(view.state),
  }
  const json = JSON.stringify(message)
  if (json != lastState) { lastState = json; tell(message) }
}

// MARK: - Clipboard

const clipboardSerializer = {
  serializeFragment(fragment, _options, target) {
    const out = target ?? document.createDocumentFragment(), lines = []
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
      else {
        const sup = at.appendChild(document.createElement("sup"))
        lines.push(child)
        sup.textContent = lines.length
        sup.dataset.note = JSON.stringify(linesOf(child))
      }
    })
    const block = node => {
      if (node.type == nodes.section) return node.forEach(block)
      if (node.isInline) return inline(Fragment.from(node), out)
      const tag = {
        title: "h1", heading: "h2", quotation: "blockquote", list_item: "li",
      }[node.type.name] ?? "p"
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
    // Words from inside a paragraph may have no element that can be marked.
    if (fragment.firstChild?.isInline) {
      const span = document.createElement("span")
      span.append(...out.childNodes)
      out.append(span)
    }
    if (out.firstElementChild) out.firstElementChild.dataset.humanist = ""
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

const clipboardTextSerializer = ({ content }) => wordsBetween(content, 0, content.size, "\n\n")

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

// MARK: - The editor

function newState(sections) {
  return EditorState.create({
    doc: nodes.doc.create(null, sections.map(sectionNode)),
    plugins: [keepsSections, acrossSections, typing, ...keys, history(), hints, finding],
  })
}

function makeView(state) {
  view = new EditorView(document.getElementById("page"), {
    state,
    nodeViews: { footnote: (node, view, getPos) => new NoteView(node, view, getPos, pasteByHumanist) },
    dispatchTransaction(tr) {
      const before = view.state.doc
      view.updateState(view.state.apply(tr))
      if (tr.docChanged) {
        if (!tr.getMeta("load")) noteChanges(before, view.state.doc)
        placeNote()
      }
      tellState()
    },
    onNoteState: tellState, handleDOMEvents: { paste: pasteByHumanist },
    clipboardSerializer, clipboardTextSerializer,
    transformPastedHTML: withoutSlice,
    clipboardParser: {
      parseSlice: dom => new Slice(Fragment.from(readHTML(dom).map(blockNode)), 0, 0),
    },
    handleClick(view, pos, event) {
      const link = event.target.closest?.("a[href]")
      if (!link || !event.metaKey) return false
      tell({ type: "open", url: link.getAttribute("href") })
      return true
    },
    handleKeyDown(view, event) {
      if (event.metaKey && event.altKey && event.code == "KeyF") return addNote(view.state, view.dispatch, view)
      return false
    },
    handleScrollToSelection: () => false,
    scrollMargin: 60, scrollThreshold: 40,
    attributes: { spellcheck: "true", "aria-label": "Draft" },
  })
}

const sameSections = (doc, sections) => doc.childCount == sections.length
  && sections.every((section, i) => doc.child(i).attrs.id == section.id && doc.child(i).attrs.depth == section.depth)

/// Changes only what is different, so that the cursor and Undo stay.
function update(sections) {
  const tr = view.state.tr
  for (let i = sections.length - 1; i >= 0; i--) {
    let pos = 0
    for (let j = 0; j < i; j++) pos += view.state.doc.child(j).nodeSize
    const old = view.state.doc.child(i), now = sectionNode(sections[i])
    const start = old.content.findDiffStart(now.content)
    if (start != null) {
      let { a, b } = old.content.findDiffEnd(now.content)
      const overlap = start - Math.min(a, b)
      if (overlap > 0) { a += overlap; b += overlap }
      tr.replace(pos + 1 + start, pos + 1 + a, now.slice(start, b))
    }
    if (old.attrs.hint != now.attrs.hint) tr.setNodeMarkup(pos, null, now.attrs)
  }
  if (tr.docChanged) view.dispatch(tr.setMeta("load", true).setMeta("addToHistory", false))
}

const active = () => noteView() ?? view
const run = command => {
  const target = active()
  command(target.state, target.dispatch, target)
  target.focus()
}

window.draft = {
  /// `sections` is a list of {id, depth, title, hint, blocks}.
  load(sections, number = 0) {
    // What isn't sent yet belongs to the texts before.
    if (view) send()
    version = number
    if (view && sameSections(view.state.doc, sections)) return update(sections)
    closeNote()
    const at = view?.hasFocus() && view.state.selection.$from
    const caret = at && at.depth && { id: at.node(1).attrs.id, offset: at.pos - at.before(1) }
    if (view) view.updateState(newState(sections)); else makeView(newState(sections))
    const home = caret && sectionWith(caret.id)
    if (home) {
      const pos = Math.min(home.pos + caret.offset, home.pos + home.node.nodeSize - 1)
      view.dispatch(view.state.tr.setSelection(TextSelection.near(view.state.doc.resolve(pos))))
    }
    lastState = ""
    tellState()
  },
  /// Put the cursor at the end of a section's text, or in an empty title.
  start(id) {
    const home = sectionWith(id)
    if (!home) return
    const pos = home.node.firstChild.content.size ? home.pos + home.node.nodeSize - 1 : home.pos + 2
    view.dispatch(view.state.tr.setSelection(TextSelection.near(view.state.doc.resolve(pos), -1)).scrollIntoView())
    view.focus()
  },
  show(id) {
    view.dom.querySelector(`section[data-id="${CSS.escape(id)}"]`)?.scrollIntoView({ block: "start" })
  },
  kind: name => { closeNote(true); run(setKind(name)) },
  look: name => run(toggle(name)),
  note() { closeNote(true); addNote(view.state, view.dispatch, view) },
  undo: () => undo(view.state, view.dispatch),
  redo: () => redo(view.state, view.dispatch),
  link: () => linkAt(active().state)?.href ?? null,
  setLink: href => run(setLink(href)),
  /// What is on the Mac's clipboard, which has more than the browser gives.
  paste(html, text, isPlain) {
    const target = active()
    if (isPlain || !html) target.pasteText(text); else target.pasteHTML(html)
  },
  find: text => find(view, text),
  next: () => step(view, 1),
  previous: () => step(view, -1),
  replace: text => replace(view, text),
  replaceAll: text => replaceAll(view, text),
  style(values) {
    for (const name in values) document.documentElement.style.setProperty("--" + name, values[name])
    placeNote()
  },
  /// For tests.
  get view() { return view },
  get noteView() { return noteView() },
  blocks: () => view.state.doc.content.content.map(blocksOf),
  send,
}

addEventListener("resize", placeNote)
addEventListener("blur", send)
tell({ type: "ready" })
