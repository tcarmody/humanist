// The editor in the Writing window. Humanist calls the functions of
// `draft`, and gets messages through `tell`.
import { history, redo, undo } from "prosemirror-history"
import { keymap } from "prosemirror-keymap"
import { EditorState, Plugin, TextSelection } from "prosemirror-state"
import { Decoration, DecorationSet, EditorView } from "prosemirror-view"
import { blocksOf, sectionNode, titleOf, wordsBetween } from "./blocks.js"
import { CitationView, cite, count, removeAfter, removeBefore, setCitation, setSources } from "./cite.js"
import { clipboard, pasteByHumanist } from "./clipboard.js"
import {
  acrossSections, keepsSections, keys, kindAt, linkAt, setKind, setLink, textIn, toggle, typing,
} from "./edit.js"
import { find, finding, findState, replace, replaceAll, step } from "./find.js"
import { addNote, closeNote, noteView, NoteView, placeNote } from "./notes.js"
import { schema } from "./schema.js"
import { tell } from "./tell.js"

const { nodes } = schema
/// Which `load` the text is from, so that Humanist knows what was seen.
let version = 0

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
  const look = {}, text = marks ? [] : textIn(state)
  for (const name in schema.marks) {
    const type = schema.marks[name]
    look[name] = marks ? !!type.isInSet(marks) : !!text.length && text.every(({ node }) => type.isInSet(node.marks))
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

// MARK: - The editor

function newState(sections) {
  return EditorState.create({
    doc: nodes.doc.create(null, sections.map(sectionNode)),
    plugins: [
      keepsSections, acrossSections, typing, keymap({ Backspace: removeBefore, Delete: removeAfter }), ...keys, history(), hints, finding,
    ],
  })
}

function makeView(state) {
  view = new EditorView(document.getElementById("page"), {
    state,
    nodeViews: {
      footnote: (node, view, getPos) => new NoteView(node, view, getPos),
      citation: (node, view, getPos) => new CitationView(node, view, getPos),
    },
    dispatchTransaction(tr) {
      const before = view.state.doc
      view.updateState(view.state.apply(tr))
      if (tr.docChanged) {
        if (!tr.getMeta("load")) noteChanges(before, view.state.doc)
        count(view.state.doc)
        placeNote()
      }
      tellState()
    },
    onNoteState: tellState, handleDOMEvents: { paste: pasteByHumanist },
    ...clipboard(nodes.paragraph),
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
    const first = view?.state.doc.firstChild.attrs.id
    const at = view?.hasFocus() && view.state.selection.$from
    const caret = at && at.depth && { id: at.node(1).attrs.id, offset: at.pos - at.before(1) }
    if (view) view.updateState(newState(sections)); else makeView(newState(sections))
    count(view.state.doc)
    const home = caret && sectionWith(caret.id)
    if (home) {
      const pos = Math.min(home.pos + caret.offset, home.pos + home.node.nodeSize - 1)
      view.dispatch(view.state.tr.setSelection(TextSelection.near(view.state.doc.resolve(pos))).scrollIntoView())
    } else if (first != sections[0].id) scrollTo(0, 0)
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
  /// How the sources are written, by id, and which are cited before this.
  sources(forms, earlier) { setSources(forms, earlier, view?.state.doc) },
  cite(source, pages = "", quote = "") {
    const target = active()
    cite(target, source, pages, quote)
    target.focus()
  },
  setCitation: (source, pages = "") => setCitation(source, pages),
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

// A click below the text or beside it goes to the nearest place in it.
addEventListener("mousedown", event => {
  const { target } = event
  if (!view || event.button || !(target.id == "page" || target == document.body || target == document.documentElement)) return
  event.preventDefault()
  const last = view.dom.lastElementChild.lastElementChild.getBoundingClientRect()
  const text = view.dom.getBoundingClientRect()
  const at = event.clientY >= last.bottom ? null : view.posAtCoords({
    left: Math.min(Math.max(event.clientX, text.left + 1), text.right - 1),
    top: Math.max(event.clientY, text.top + 1),
  })
  const end = TextSelection.near(view.state.doc.resolve(at?.pos ?? view.state.doc.content.size), at ? 1 : -1)
  closeNote()
  view.dispatch(view.state.tr.setSelection(end))
  view.focus()
})
addEventListener("resize", placeNote)
addEventListener("blur", send)
tell({ type: "ready" })
