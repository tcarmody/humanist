// Footnotes. A note is a number in the text; its words are written in a
// small editor of its own below the number, whose changes are made in the
// draft, so that there is one Undo for both.
import { baseKeymap, chainCommands } from "prosemirror-commands"
import { closeHistory, redo, undo } from "prosemirror-history"
import { inputRules, undoInputRule } from "prosemirror-inputrules"
import { keymap } from "prosemirror-keymap"
import { EditorState, TextSelection } from "prosemirror-state"
import { StepMap } from "prosemirror-transform"
import { Decoration, DecorationSet, EditorView } from "prosemirror-view"
import { CitationView, noteText, removeAfter, removeBefore, showing } from "./cite.js"
import { clipboard, pasteByHumanist } from "./clipboard.js"
import { formatKeys, typography } from "./edit.js"
import { schema } from "./schema.js"

const { nodes } = schema
const box = Object.assign(document.createElement("div"), { id: "note" })
box.setAttribute("role", "dialog")
box.setAttribute("aria-label", "Footnote")
let openNote = null

export const noteView = () => openNote?.inner ?? null

export class NoteView {
  constructor(node, outer, getPos) {
    Object.assign(this, { node, outer, getPos })
    this.dom = Object.assign(document.createElement("span"), { className: "note" })
    this.dom.setAttribute("role", "button")
    this.dom.pmNote = this
    showing.add(this)
    this.refresh()
    this.dom.addEventListener("mousedown", event => {
      event.preventDefault()
      if (openNote == this) this.close(true); else this.open()
    })
  }

  refresh() {
    const pos = this.getPos()
    if (pos == null) return
    this.dom.title = noteText(this.node, pos)
    this.dom.setAttribute("aria-label", "Footnote: " + this.dom.title)
  }

  /// `found` is a place in the note to show, without taking the keyboard.
  open(found) {
    if (openNote != this) openNote?.close()
    if (!this.inner) {
      openNote = this
      this.inner = new EditorView(box, {
        state: EditorState.create({
          doc: this.node,
          plugins: [
            inputRules({ rules: typography }),
            keymap({
              ...formatKeys,
              "Mod-z": () => undo(this.outer.state, this.outer.dispatch),
              "Mod-Shift-z": () => redo(this.outer.state, this.outer.dispatch),
              Backspace: chainCommands(undoInputRule, removeBefore), Delete: removeAfter,
              Escape: () => { this.close(true); return true },
              "Mod-Enter": () => { this.close(true); return true },
              "Shift-Enter": (state, dispatch) => {
                dispatch(state.tr.replaceSelectionWith(nodes.hard_break.create()))
                return true
              },
            }),
            keymap(baseKeymap),
          ],
        }),
        dispatchTransaction: tr => this.change(tr),
        nodeViews: {
          citation: (node, view, getPos) => new CitationView(node, view, getPos, () => this.getPos() + 1),
        },
        decorations: ({ doc }) => this.found && this.found.to <= doc.content.size
          ? DecorationSet.create(doc, [Decoration.inline(this.found.from, this.found.to, { class: "found now" })])
          : null,
        ...clipboard(nodes.note_line),
        handleDOMEvents: {
          paste: pasteByHumanist,
          focus: () => { this.outer.someProp("onNoteState", f => f()); return false },
          blur: () => {
            // Not when the whole window loses the keyboard.
            setTimeout(() => {
              if (document.hasFocus() && openNote == this && !this.inner?.hasFocus()) this.close()
            })
            return false
          },
        },
        attributes: { spellcheck: "true", "aria-label": "Footnote text" },
      })
      document.body.append(box)
      box.style.display = "block"
      this.dom.classList.add("open")
      this.place()
    }
    this.found = found
    const { state } = this.inner
    this.inner.dispatch(found
      ? state.tr.setSelection(TextSelection.create(state.doc, found.from, found.to))
      : state.tr.setSelection(TextSelection.atEnd(state.doc)))
    if (!found) this.inner.focus()
    this.dom.scrollIntoView({ block: "nearest" })
    box.scrollIntoView({ block: "nearest" })
  }

  place() {
    const mark = this.dom.getBoundingClientRect(), page = this.outer.dom.getBoundingClientRect()
    box.style.top = `${mark.bottom + scrollY + 6}px`
    const left = Math.min(mark.left - 24, page.right - box.offsetWidth)
    box.style.left = `${Math.max(left, page.left) + scrollX}px`
  }

  close(returns = false) {
    if (openNote != this) return
    openNote = null
    const { inner } = this
    this.inner = null
    this.dom.classList.remove("open")
    box.style.display = "none"
    inner.destroy()
    if (returns) {
      const after = this.getPos() + this.node.nodeSize, { state } = this.outer
      this.outer.dispatch(state.tr.setSelection(TextSelection.create(state.doc, after)))
      this.outer.focus()
    }
    this.outer.someProp("onNoteState", f => f())
  }

  change(tr) {
    const { state, transactions } = this.inner.state.applyTransaction(tr)
    if (tr.docChanged) this.found = null
    this.inner.updateState(state)
    if (!tr.getMeta("fromOutside")) {
      const outerTr = this.outer.state.tr, offset = StepMap.offset(this.getPos() + 1)
      for (const one of transactions) for (const step of one.steps) outerTr.step(step.map(offset))
      if (outerTr.docChanged) this.outer.dispatch(outerTr)
    }
    this.outer.someProp("onNoteState", f => f())
  }

  update(node) {
    if (!node.sameMarkup(this.node)) return false
    this.node = node
    this.refresh()
    if (this.inner) {
      const { state } = this.inner, start = node.content.findDiffStart(state.doc.content)
      if (start != null) {
        let { a, b } = node.content.findDiffEnd(state.doc.content)
        const overlap = start - Math.min(a, b)
        if (overlap > 0) { a += overlap; b += overlap }
        this.inner.dispatch(state.tr.replace(start, b, node.slice(start, a)).setMeta("fromOutside", true))
      }
    }
    return true
  }

  destroy() { showing.delete(this); this.close() }
  stopEvent() { return true }
  ignoreMutation() { return true }
}

export function addNote(state, dispatch, view) {
  const { selection } = state, { $to } = selection
  if (!$to.parent.type.spec.content.startsWith("inline")) return false
  if (dispatch) {
    // After the words that are selected, which stay.
    dispatch(closeHistory(state.tr.insert($to.pos, nodes.footnote.create(null, nodes.note_line.create()))))
    dispatch(closeHistory(view.state.tr))
    openNoteAt(view, $to.pos)
  }
  return true
}

export function openNoteAt(view, pos, at) {
  view.nodeDOM(pos)?.pmNote?.open(at)
}

export function placeNote() { openNote?.place() }
export function closeNote(returns) { openNote?.close(returns) }
