// Reads what other apps put on the clipboard: Word, Google Docs, web pages
// and this editor itself. Only what a draft can have is kept.
import { isObject } from "./blocks.js"
import { looks } from "./schema.js"

const blockTags = new Set(("address article aside blockquote center dd div dl dt figcaption figure "
  + "footer h1 h2 h3 h4 h5 h6 header hr li main nav ol p pre section table tbody td tfoot th thead "
  + "tr ul").split(" "))
const skipped = new Set("head style script title meta link template noscript svg math button select".split(" "))
const wordNote = /mso-element:\s*(footnote|endnote)\b(?!-)/i
const marker = /^\W*(\d{1,4}|[ivxlc]{1,6}|[a-z]|[*†‡§]+)?\W*$/i

/// `dom` is an element that isn't shown anywhere; it is changed.
export function readHTML(dom) {
  for (const list of dom.querySelectorAll("[data-notes]")) list.remove()
  const notes = takeNotes(dom)
  const out = []
  let block = null
  const open = kind => { close(); block = { ...kind, s: [] } }
  const close = () => {
    if (block) {
      const raw = block.s, { isLoose } = block
      delete block.isLoose
      block.s = tidy(raw)
      // Words out of a line, and not a paragraph of their own, may begin or
      // end with a space that was chosen with them.
      const first = block.s[0], last = block.s.at(-1)
      if (isLoose && !out.length && first?.t && !first.c && /^[ \u00a0]/.test(raw[0].t ?? "")) first.t = " " + first.t
      if (isLoose && last?.t && !last.c && /[ \u00a0]$/.test(raw.at(-1).t ?? "")) last.t += " "
      if (block.s.length) out.push(block)
    }
    block = null
  }

  const walk = (node, kind, look, link, pre) => {
    if (node.nodeType == 3) {
      let text = node.nodeValue
      if (!pre) text = text.replace(/[ \t\r\n\f]+/g, " ")
      if (!block) {
        if (!text.trim() && !(text && !/[\r\n]/.test(node.nodeValue) && !out.length)) return
        open(kind)
        block.isLoose = true
      } else if (block.isLoose && /^[ \t]*[\r\n]\s*$/.test(node.nodeValue)) return
      block.s.push(span(text, look, link))
      return
    }
    if (node.nodeType != 1) return
    const tag = node.localName.toLowerCase(), style = node.getAttribute("style") ?? ""
    if (skipped.has(tag) || /mso-list:\s*ignore/i.test(style) || /display:\s*none/i.test(style)) return
    if (notes.has(node) || node.dataset?.note) {
      if (!block) open(kind)
      block.s.push({ n: notes.get(node) ?? parsed(node.dataset.note) })
      return
    }
    if (node.dataset?.cite) {
      if (!block) open(kind)
      block.s.push(...parsed(`[[${node.dataset.cite}]]`)[0])
      return
    }
    if (tag == "br") {
      if (block) block.s.push(span("\n", look, link))
      return
    }
    pre = pre || tag == "pre" || /white-space:\s*pre/i.test(style)
    look = lookOf(node, tag, style, look)
    if (tag == "a") {
      const href = node.getAttribute("href") ?? ""
      if (/^(https?|mailto):/i.test(href)) link = href
    }
    const isBlock = blockTags.has(tag)
    if (isBlock) {
      kind = kindOf(node, tag, style, kind)
      // The first paragraph of a list item is the item itself.
      if (!(tag == "p" && block && !block.s.length)) open(kind)
      if (/^h[1-6]$/.test(tag)) look &= ~looks.strong
    }
    for (const child of [...node.childNodes]) walk(child, kind, look, link, pre)
    if (isBlock) close()
  }
  walk(dom, { k: "p" }, 0, undefined, false)
  close()
  return out
}

function parsed(json) {
  try {
    const lines = JSON.parse(json)
    return Array.isArray(lines) ? lines.map(spans => spans.map(
      s => s.c ? { c: String(s.c), p: String(s.p ?? ""), t: String(s.t ?? "") } : span(String(s.t), s.f, s.a))) : [[]]
  } catch { return [[]] }
}

function span(t, f, a) {
  const out = { t }
  if (f) out.f = f
  if (a) out.a = a
  return out
}

function kindOf(node, tag, style, kind) {
  if (/^h[1-6]$/.test(tag)) return { k: "h", n: +node.dataset.level || +tag[1] }
  const list = /mso-list:\s*l\d+\s+level(\d+)/i.exec(style)
  if (list) {
    const number = node.querySelector("[style*='mso-list:Ignore' i], [style*='mso-list: Ignore' i]")
    return { k: "l", o: /[\da-z]+[.)]/i.test(number?.textContent ?? ""), n: list[1] - 1 }
  }
  if (tag == "li") {
    let level = -1, list = null
    for (let up = node.parentElement; up; up = up.parentElement) {
      if (up.localName == "ul" || up.localName == "ol") { list ??= up; level++ }
    }
    return { k: "l", o: list?.localName == "ol", n: Math.max(level, 0) }
  }
  if (tag == "blockquote") return { k: "q" }
  if (tag == "p" && node.classList.contains("quotation")) return { k: "q" }
  if (/^Mso(Intense)?Quote/.test(node.className)) return { k: "q" }
  if (node.classList.contains("item")) {
    return { k: "l", o: node.classList.contains("numbered"), n: +node.dataset.level || 0 }
  }
  return kind
}

function lookOf(node, tag, style, look) {
  const set = (name, isOn) => { look = isOn ? look | looks[name] : look & ~looks[name] }
  if (tag == "b" || tag == "strong") set("strong", true)
  if (tag == "i" || tag == "em" || tag == "cite" || tag == "dfn") set("em", true)
  if (tag == "u" || tag == "ins") set("underline", true)
  if (tag == "s" || tag == "strike" || tag == "del") set("struck", true)
  if (tag == "sup") set("superscript", true)
  if (tag == "sub") set("subscript", true)
  if (node.classList.contains("small-caps")) set("small_caps", true)
  for (const part of style.split(";")) {
    const colon = part.indexOf(":")
    if (colon < 0) continue
    const name = part.slice(0, colon).trim().toLowerCase(), value = part.slice(colon + 1).trim().toLowerCase()
    if (name == "font-weight") set("strong", value == "bold" || value == "bolder" || +value >= 600)
    if (name == "font-style") set("em", value == "italic" || value == "oblique")
    if (name == "font-variant" || name == "font-variant-caps") set("small_caps", value.includes("small-caps"))
    // Links are underlined everywhere, which says nothing.
    if (name.startsWith("text-decoration") && !node.closest("a")) {
      if (value.includes("underline")) set("underline", true)
      if (value.includes("line-through")) set("struck", true)
    }
    if (name == "vertical-align") {
      if (value == "super") set("superscript", true)
      if (value == "sub") set("subscript", true)
    }
  }
  return look
}

/// Takes the notes out of the page and returns them by the mark in the text
/// that leads to each.
function takeNotes(dom) {
  const byName = new Map()
  for (const node of dom.querySelectorAll("[id], a[name]")) {
    for (const name of [node.id, node.getAttribute("name")]) if (name && !byName.has(name)) byName.set(name, node)
  }
  const found = new Map(), homes = new Set()
  for (const link of dom.querySelectorAll("a[href*='#']")) {
    const target = byName.get(link.getAttribute("href").replace(/^.*#/, ""))
    if (!target || target.contains(link) || !marker.test(link.textContent)) continue
    // The way back from a note comes after the way there.
    if (!(link.compareDocumentPosition(target) & 4)) continue
    let home = target.closest("aside, li")
    for (let up = target; up && up != dom; up = up.parentElement) {
      if (wordNote.test(up.getAttribute("style") ?? "")) home = up
    }
    home ??= target.closest("p, div, dd")
    if (!home || home == dom || home.contains(link) || homes.has(home)) continue
    homes.add(home)
    const sup = link.closest("sup")
    found.set(sup && sup.textContent.trim() == link.textContent.trim() ? sup : link, home)
  }
  const out = new Map()
  for (const [link, home] of found) {
    for (const back of home.querySelectorAll("a")) {
      if (/#/.test(back.getAttribute("href") ?? "") && (marker.test(back.textContent) || /^\W*$/.test(back.textContent))) back.remove()
    }
    const blocks = readHTML(wrap(home))
    out.set(link, blocks.length ? blocks.map(b => tidy(b.s.filter(s => !s.n))) : [[]])
  }
  for (const home of homes) {
    const list = home.parentElement
    home.remove()
    if (list && /^(ol|ul)$/.test(list.localName) && !list.children.length) list.remove()
  }
  for (const list of dom.querySelectorAll("[style*='mso-element']")) {
    if (/footnote-list|endnote-list/i.test(list.getAttribute("style"))) list.remove()
  }
  return out
}

function wrap(home) {
  const out = home.ownerDocument.createElement("div")
  for (const child of home.childNodes) out.append(child.cloneNode(true))
  return out
}

/// Single spaces, none at the ends, and neighbors of one look as one.
function tidy(spans) {
  const out = []
  for (const span of spans) {
    const last = out[out.length - 1]
    if (isObject(span)) { out.push(span); continue }
    if (last && !isObject(last) && last.f === span.f && last.a === span.a) last.t += span.t
    else out.push({ ...span })
  }
  let space = true
  for (const span of out) {
    if (isObject(span)) { space = false; continue }
    span.t = span.t.replace(/ *\u00a0 +| +\u00a0 */g, " ").replace(/ +/g, " ").replace(/ ?\n ?/g, "\n")
    if (space) span.t = span.t.replace(/^[ \n]+/, "")
    if (span.t) space = /[ \n]$/.test(span.t)
  }
  for (let i = out.length - 1; i >= 0 && !isObject(out[i]); i--) {
    out[i].t = out[i].t.replace(/[\s\u00a0]+$/, "")
    if (out[i].t) break
  }
  return out.filter(span => isObject(span) || span.t)
}
