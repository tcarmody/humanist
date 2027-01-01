// What keys and buttons do to the text.
import {
  baseKeymap, chainCommands, setBlockType, splitBlockAs,
} from "prosemirror-commands"
import { redo, undo } from "prosemirror-history"
import {
  ellipsis, emDash, InputRule, inputRules, smartQuotes, textblockTypeInputRule, undoInputRule,
} from "prosemirror-inputrules"
import { keymap } from "prosemirror-keymap"
import { Plugin, TextSelection } from "prosemirror-state"
import { schema } from "./schema.js"

const { nodes, marks } = schema

// MARK: - Sections stay

const ids = doc => doc.content.content.map(section => section.attrs.id)

/// The outline decides which sections there are, so no edit may remove,
/// join or copy one.
export const keepsSections = new Plugin({
  filterTransaction(tr, state) {
    if (!tr.docChanged || tr.getMeta("load")) return true
    const before = ids(state.doc), after = ids(tr.doc)
    return before.length == after.length && before.every((id, i) => id == after[i])
  },
})

/// Whether the selection goes from one title or text into another.
export function crossesSections({ selection: { $from, $to, empty } }) {
  if (empty || !$from.depth || !$to.depth) return !empty
  return $from.node(1) != $to.node(1)
    || ($from.sharedDepth($to.pos) < 2 && ($from.index(1) == 0 || $to.index(1) == 0))
}

/// Deletes the text in such a selection, section by section. Titles stay.
export function deleteAcross(state) {
  const { from, to } = state.selection, tr = state.tr, parts = []
  state.doc.forEach((section, offset) => {
    const start = offset + 1 + section.firstChild.nodeSize, end = offset + section.nodeSize - 1
    if (start < to && end > from) parts.push([Math.max(from, start), Math.min(to, end)])
  })
  for (const [from, to] of parts.reverse()) {
    const a = TextSelection.near(tr.doc.resolve(from), 1).from
    const b = TextSelection.near(tr.doc.resolve(to), -1).to
    if (b > a) tr.delete(a, b)
  }
  const at = parts.length ? parts[parts.length - 1][0] : from
  return tr.setSelection(TextSelection.near(tr.doc.resolve(tr.mapping.map(Math.max(at, 0), -1)), 1))
}

const removeAcross = (state, dispatch) => {
  if (!crossesSections(state)) return false
  dispatch?.(deleteAcross(state).scrollIntoView())
  return true
}

export const acrossSections = new Plugin({
  props: {
    handleTextInput(view, _from, _to, text) {
      if (!crossesSections(view.state)) return false
      const tr = deleteAcross(view.state)
      view.dispatch(tr.insertText(text).scrollIntoView())
      return true
    },
    handlePaste(view, _event, slice) {
      if (view.state.selection.$from.parent.type == nodes.title && !crossesSections(view.state)) {
        const text = slice.content.textBetween(0, slice.content.size, " ", " ").trim()
        view.dispatch(view.state.tr.insertText(text).scrollIntoView())
        return true
      }
      if (crossesSections(view.state)) view.dispatch(deleteAcross(view.state))
      return false
    },
    handleDOMEvents: {
      cut(view) {
        if (!crossesSections(view.state)) return false
        // After the browser has put the text on the clipboard.
        document.execCommand("copy")
        view.dispatch(deleteAcross(view.state))
        return true
      },
    },
  },
})

// MARK: - Paragraphs

const inTitle = state => state.selection.$from.parent.type == nodes.title

const enter = chainCommands(
  (state, dispatch) => {
    if (!inTitle(state) || crossesSections(state)) return false
    const { $from } = state.selection
    dispatch?.(state.tr.setSelection(TextSelection.near(state.doc.resolve($from.after()), 1)).scrollIntoView())
    return true
  },
  (state, dispatch, view) => {
    const { $from, empty } = state.selection, block = $from.parent
    if (block.type != nodes.quotation && block.type != nodes.list_item) return false
    if (empty && !block.content.size) return setBlockType(nodes.paragraph)(state, dispatch, view)
    return splitBlockAs(() => ({ type: block.type, attrs: block.attrs }))(state, dispatch, view)
  },
)

const backspace = chainCommands(undoInputRule, removeAcross, (state, dispatch, view) => {
  const { $cursor } = state.selection
  if (!$cursor || $cursor.parentOffset > 0) return false
  const block = $cursor.parent
  if (block.type == nodes.title) return true
  if (block.type == nodes.list_item && block.attrs.level) return indent(-1)(state, dispatch)
  if (block.type == nodes.list_item || block.type == nodes.quotation) {
    return setBlockType(nodes.paragraph)(state, dispatch, view)
  }
  // At the top of a section there is nothing to join with.
  return $cursor.depth == 2 && $cursor.index(1) == 1
    ? (block.type == nodes.paragraph || setBlockType(nodes.paragraph)(state, dispatch, view)) : false
})

const forwardDelete = chainCommands(removeAcross, state => {
  const { $cursor } = state.selection
  if (!$cursor || $cursor.parentOffset < $cursor.parent.content.size || $cursor.depth != 2) return false
  const section = $cursor.node(1)
  return $cursor.index(1) == 0 || $cursor.index(1) == section.childCount - 1
})

const indent = by => (state, dispatch) => {
  const { from, to } = state.selection, tr = state.tr
  let found = false
  state.doc.nodesBetween(from, to, (node, pos) => {
    if (node.type != nodes.list_item) return
    found = true
    const level = Math.min(Math.max(node.attrs.level + by, 0), 5)
    if (level != node.attrs.level) tr.setNodeMarkup(pos, null, { ...node.attrs, level })
  })
  if (found) dispatch?.(tr)
  return found
}

const lineBreak = (state, dispatch) => {
  if (inTitle(state)) return true
  dispatch?.(state.tr.replaceSelectionWith(nodes.hard_break.create()).scrollIntoView())
  return true
}

/// Turns the chosen paragraphs into a kind, or back into plain text.
export function setKind(kind) {
  return (state, dispatch, view) => {
    const [type, attrs] = {
      p: [nodes.paragraph], h: [nodes.heading, { level: 1 }], q: [nodes.quotation],
      ul: [nodes.list_item, { numbered: false, level: 0 }],
      ol: [nodes.list_item, { numbered: true, level: 0 }],
    }[kind]
    return setBlockType(kind != "p" && kindAt(state) == kind ? nodes.paragraph : type, attrs)(
      state, dispatch, view)
  }
}

export function kindAt(state) {
  const block = state.selection.$from.parent
  switch (block.type) {
    case nodes.title: return "title"
    case nodes.heading: return "h"
    case nodes.quotation: return "q"
    case nodes.list_item: return block.attrs.numbered ? "ol" : "ul"
    default: return "p"
  }
}

/// The selected pieces of text, without those in notes.
export function textIn({ doc, selection }, { from, to } = selection) {
  const out = []
  doc.nodesBetween(from, to, (node, pos) => {
    if (node.type == nodes.footnote) return false
    if (node.isText) out.push({ node, from: Math.max(from, pos), to: Math.min(to, pos + node.nodeSize) })
  })
  return out
}

/// On for all of the selected text, or off if all of it had it.
export function toggle(name) {
  const type = marks[name], mark = type.create()
  return (state, dispatch) => {
    const { $from, empty } = state.selection
    if (empty) {
      if (!$from.parent.type.allowsMarkType(type)) return false
      const now = state.storedMarks ?? $from.marks()
      dispatch?.(type.isInSet(now) ? state.tr.removeStoredMark(type) : state.tr.addStoredMark(mark))
      return true
    }
    const text = textIn(state).filter(({ from }) => state.doc.resolve(from).parent.type.allowsMarkType(type))
    if (!text.length) return false
    const tr = state.tr, isOn = text.every(({ node }) => type.isInSet(node.marks))
    for (const { from, to } of text) if (isOn) tr.removeMark(from, to, type); else tr.addMark(from, to, mark)
    dispatch?.(tr.scrollIntoView())
    return true
  }
}

/// The link at the selection, with the text it is on.
export function linkAt(state) {
  const { $from, from, to, empty } = state.selection
  const mark = (empty ? $from.marks() : state.doc.resolve(from + 1).marks()).find(m => m.type == marks.link)
    ?? $from.nodeAfter?.marks.find(m => m.type == marks.link)
  if (!mark) return empty ? null : { from, to, href: "" }
  let start = $from.start() + $from.parentOffset, end = start
  const parent = $from.parent, base = $from.start()
  parent.forEach((node, offset) => {
    if (!mark.isInSet(node.marks)) return
    const a = base + offset, b = a + node.nodeSize
    if (b < start || a > end) return
    start = Math.min(start, a); end = Math.max(end, b)
  })
  return { from: Math.min(start, from), to: Math.max(end, to), href: mark.attrs.href }
}

export function setLink(href) {
  return (state, dispatch) => {
    const at = linkAt(state)
    if (!at) return false
    const tr = state.tr.removeMark(at.from, at.to, marks.link)
    if (href) for (const { from, to } of textIn(state, at)) tr.addMark(from, to, marks.link.create({ href }))
    dispatch?.(tr)
    return true
  }
}

// MARK: - Keys

export const formatKeys = {
  "Mod-b": toggle("strong"), "Mod-i": toggle("em"), "Mod-u": toggle("underline"),
  "Mod-Shift-x": toggle("struck"), "Mod-Shift-k": toggle("small_caps"),
  "Mod-z": undo, "Mod-Shift-z": redo,
}

export const keys = [
  keymap({
    ...formatKeys,
    Enter: enter, "Shift-Enter": lineBreak, "Ctrl-Enter": lineBreak,
    Backspace: backspace, "Mod-Backspace": removeAcross, "Alt-Backspace": removeAcross,
    Delete: forwardDelete, Tab: (s, d) => indent(1)(s, d) || true, "Shift-Tab": (s, d) => indent(-1)(s, d) || true,
    "Mod-Alt-0": setKind("p"), "Mod-Alt-1": setKind("h"), "Mod-Alt-2": setKind("q"),
    "Mod-Alt-3": setKind("ul"), "Mod-Alt-4": setKind("ol"),
  }),
  keymap(baseKeymap),
]

export const typography = [
  // The ’90s leave out their century.
  new InputRule(/‘\d\ds$/, (state, match, start, end) =>
    state.tr.insertText("’" + match[0].slice(1), start, end)),
  ...smartQuotes, ellipsis, emDash,
]

const inText = (regexp, type, attrs) => {
  const rule = textblockTypeInputRule(regexp, type, attrs)
  return new InputRule(regexp, (state, match, start, end) =>
    state.doc.resolve(start).parent.type == nodes.paragraph ? rule.handler(state, match, start, end) : null)
}

export const typing = inputRules({
  rules: [
    ...typography,
    inText(/^[-*]\s$/, nodes.list_item, { numbered: false, level: 0 }),
    inText(/^1[.)]\s$/, nodes.list_item, { numbered: true, level: 0 }),
    inText(/^>\s$/, nodes.quotation),
    inText(/^#\s$/, nodes.heading, { level: 1 }),
  ],
})
