// Runs the built page in Chromium. Playwright isn't a dependency: install it
// where you run this (`npm install --no-save playwright`).
import { createRequire } from "node:module"
import assert from "node:assert/strict"

const { chromium } = createRequire(import.meta.url)("playwright")
const page = new URL("../../../Sources/Humanist/Resources/Writing/editor.html", import.meta.url).href
const browser = await chromium.launch()
const only = process.argv[2]
let failed = 0

const p = (...s) => ({ k: "p", s: s.map(t => typeof t == "string" ? { t } : t) })
const two = [
  { id: "a", depth: 0, title: "One", hint: "", blocks: [p("First words."), p("Second words.")] },
  { id: "b", depth: 1, title: "Two", hint: "About two", blocks: [p("Third words.")] },
]

async function test(name, sections, run) {
  if (only && !name.includes(only)) return
  const context = await browser.newContext({ permissions: ["clipboard-read", "clipboard-write"] })
  const tab = await context.newPage(), errors = []
  tab.on("pageerror", error => errors.push(error.message))
  await tab.addInitScript(() => {
    window.sent = []
    window.webkit = { messageHandlers: { draft: { postMessage: m => window.sent.push(m) } } }
  })
  await tab.goto(page)
  await tab.evaluate(sections => window.draft.load(sections), sections)
  const t = {
    tab, key: keys => keys.split(" ").reduce((last, key) => last.then(() => tab.keyboard.press(key)), Promise.resolve()),
    type: text => tab.keyboard.type(text),
    blocks: () => tab.evaluate(() => window.draft.blocks()),
    draft: (name, ...args) => tab.evaluate(([name, args]) => window.draft[name](...args), [name, args]),
    /// Select by words: from the start of one to the end of another.
    select: (from, to) => tab.evaluate(([from, to]) => {
      const { view } = window.draft, places = []
      for (const [i, word] of [from, to].entries()) view.state.doc.descendants((node, pos) => {
        const at = node.isText ? node.text.indexOf(word) : -1
        if (at >= 0) places[i] ??= pos + at + (i ? word.length : 0)
      })
      const Selection = view.state.selection.constructor
      view.focus()
      view.dispatch(view.state.tr.setSelection(Selection.between(view.state.doc.resolve(places[0]), view.state.doc.resolve(places[1]))))
    }, [from, to]),
    texts: async () => (await tab.evaluate(() => window.draft.blocks())).map(blocks => blocks.map(b => b.s.map(s => s.n ? `[${s.n.map(l => l.map(s => s.t).join("")).join("|")}]` : s.t).join(""))),
    titles: () => tab.$$eval("h1.title", all => all.map(one => one.textContent)),
    sent: type => tab.evaluate(async type => { await new Promise(r => setTimeout(r, 130)); return window.sent.filter(m => m.type == type) }, type),
  }
  try {
    await run(t)
    assert.deepEqual(errors, [])
  } catch (error) {
    failed++
    console.log(`FAILED ${name}\n  ${error.message.replace(/\n/g, "\n  ")}`)
  }
  await context.close()
}

await test("typing is reported, and empty text is none", two, async t => {
  await t.draft("start", "b")
  await t.type(" \"Fourth\" -- it's...")
  assert.equal((await t.texts())[1][0], "Third words. “Fourth” — it’s…")
  const sent = await t.sent("text")
  assert.equal(sent.at(-1).id, "b")
  assert.deepEqual(JSON.parse(sent.at(-1).blocks), (await t.blocks())[1])
  assert.ok(sent.every(m => m.id == "b"))
  await t.select("Third", "it’s…")
  await t.key("Backspace")
  assert.deepEqual((await t.blocks())[1], [])
  assert.equal(await t.tab.$eval("section:last-child p", e => e.dataset.hint), "About two")
  await t.type("x")
  assert.deepEqual((await t.texts())[1], ["x"])
})

await test("deleting across sections keeps them and their titles", two, async t => {
  await t.select("words.", "Third")
  await t.key("Backspace")
  assert.deepEqual(await t.texts(), [["First "], [" words."]])
  assert.deepEqual(await t.titles(), ["One", "Two"])
  await t.key("ControlOrMeta+z")
  assert.deepEqual(await t.texts(), [["First words.", "Second words."], ["Third words."]])
  await t.key("ControlOrMeta+a")
  await t.type("New")
  assert.deepEqual(await t.titles(), ["One", "Two"])
  assert.deepEqual(await t.texts(), [["New"], []])
})

await test("selecting from a title into its text", two, async t => {
  await t.select("One", "First")
  await t.key("Delete")
  assert.deepEqual(await t.titles(), ["One", "Two"])
  assert.deepEqual((await t.texts())[0], [" words.", "Second words."])
})

await test("edges of a section", two, async t => {
  await t.select("Third", "Third")
  await t.key("ArrowLeft Backspace")
  assert.deepEqual(await t.texts(), [["First words.", "Second words."], ["Third words."]])
  await t.key("ArrowUp End Enter")
  await t.type("Before. ")
  assert.deepEqual((await t.texts())[1], ["Before. Third words."])
  await t.draft("start", "a")
  await t.key("Delete")
  assert.deepEqual(await t.texts(), [["First words.", "Second words."], ["Before. Third words."]])
})

await test("titles", two, async t => {
  await t.select("Two", "Two")
  await t.type("New “name”")
  const sent = await t.sent("title")
  assert.deepEqual(sent.at(-1), { type: "title", id: "b", version: 0, title: "New “name”" })
  assert.equal((await t.sent("text")).length, 0)
  await t.key("ControlOrMeta+b")
  await t.draft("paste", "<p>a</p><p>b</p>", "", false)
  assert.equal((await t.titles())[1], "New “name”a b")
})

await test("lists and quotations", [{ id: "a", depth: 0, title: "T", blocks: [] }], async t => {
  await t.draft("start", "a")
  await t.type("- one")
  await t.key("Enter Tab")
  await t.type("two")
  await t.key("Enter Shift+Tab")
  await t.key("Enter")
  await t.type("> said")
  await t.key("Enter")
  await t.type("more")
  await t.key("Enter Enter")
  await t.type("1. first")
  await t.key("Enter")
  await t.type("second")
  await t.key("Enter Enter")
  await t.type("# Head")
  await t.key("Enter")
  await t.type("end")
  const blocks = (await t.blocks())[0]
  assert.deepEqual(blocks.map(({ s, ...b }) => ({ ...b, t: s[0].t })), [
    { k: "l", o: false, n: 0, t: "one" }, { k: "l", o: false, n: 1, t: "two" },
    { k: "q", t: "said" }, { k: "q", t: "more" },
    { k: "l", o: true, n: 0, t: "first" }, { k: "l", o: true, n: 0, t: "second" },
    { k: "h", n: 1, t: "Head" }, { k: "p", t: "end" },
  ])
  await t.draft("load", [{ id: "a", depth: 0, title: "T", blocks }])
  assert.deepEqual((await t.blocks())[0], blocks)
})

await test("footnotes", two, async t => {
  await t.select("First", "First")
  await t.draft("note")
  await t.type("See Ong, ")
  await t.key("ControlOrMeta+i")
  await t.type("Orality")
  await t.key("ControlOrMeta+i Enter")
  await t.type("p. \"5\".")
  assert.equal((await t.texts())[0][0], "First[See Ong, Orality|p. “5”.] words.")
  await t.key("ControlOrMeta+z")
  assert.match((await t.texts())[0][0], /^First\[\] /)
  await t.key("ControlOrMeta+Shift+z")
  await t.key("Escape")
  await t.type(" also")
  assert.equal((await t.texts())[0][0], "First[See Ong, Orality|p. “5”.] also words.")
  // Going past a note, typing doesn't replace it.
  await t.key("ArrowLeft ArrowLeft ArrowLeft ArrowLeft ArrowLeft ArrowLeft")
  await t.type("!")
  assert.equal((await t.texts())[0][0], "First![See Ong, Orality|p. “5”.] also words.")
  await t.tab.click(".note")
  await t.type(" More.")
  assert.match((await t.texts())[0][0], /“5”. More.\]/)
  const note = (await t.blocks())[0][0].s[1].n
  assert.deepEqual(note[0], [{ t: "See Ong, " }, { t: "Orality", f: 2 }])
  // A click in the text closes it.
  await t.tab.click("section:last-child p")
  assert.equal(await t.tab.$eval("#note", e => getComputedStyle(e).display), "none")
  assert.equal((await t.sent("state")).at(-1).kind, "p")
})

await test("copying keeps everything", [{
  id: "a", depth: 0, title: "T", blocks: [
    p("Start ", { t: "both", f: 3 }, " and ", { t: "caps", f: 4 }, { n: [[{ t: "Note " }, { t: "it", f: 2 }], [{ t: "two" }]] }, { t: " link", a: "https://x.org/" }),
    { k: "q", s: [{ t: "Quoted\nline" }] }, { k: "l", o: true, n: 0, s: [{ t: "one" }] }, { k: "l", o: true, n: 1, s: [{ t: "two" }] },
    { k: "h", n: 1, s: [{ t: "Head" }] }, p("Finish"),
  ],
}, { id: "b", depth: 0, title: "U", blocks: [] }], async t => {
  await t.select("Start", "Finish")
  await t.key("ControlOrMeta+c")
  await t.draft("start", "b")
  await t.key("ControlOrMeta+v")
  let [a, b] = await t.blocks()
  assert.deepEqual(b, a)
  const text = await t.tab.evaluate(() => navigator.clipboard.readText())
  assert.match(text, /^Start both and caps link\n\nQuoted\nline/)
  assert.equal((await t.sent("paste")).length, 0)
  await t.select("both", "caps")
  await t.key("ControlOrMeta+c")
  await t.draft("start", "b")
  await t.key("ControlOrMeta+v")
  assert.deepEqual((await t.blocks())[1].at(-1).s.slice(1), [{ t: "both", f: 3 }, { t: " and " }, { t: "caps", f: 4 }])
  await t.tab.evaluate(() => navigator.clipboard.writeText("plain"))
  await t.key("ControlOrMeta+v")
  assert.deepEqual((await t.sent("paste")).map(m => m.hasHTML), [false])
  await t.select("Start", "Finish")
  await t.key("ControlOrMeta+x")
  assert.deepEqual((await t.blocks())[0], [])
})

const item = (n, t) => ({ k: "l", o: false, n, s: [{ t }] })
await test("copying keeps spaces and kinds", [{
  id: "a", depth: 0, title: "T", blocks: [p("one two three"), item(0, "first"), item(0, "second"), p("end")],
}, { id: "b", depth: 0, title: "U", blocks: [p("ab")] }], async t => {
  const html = () => t.tab.evaluate(async () => {
    const [all] = await navigator.clipboard.read()
    return (await all.getType("text/html")).text()
  })
  // A word with its spaces, there and back, and for other apps.
  await t.select(" two ", " two ")
  await t.key("ControlOrMeta+c")
  await t.draft("start", "b")
  await t.key("Home ArrowRight ControlOrMeta+v")
  assert.deepEqual((await t.texts())[1], ["a two b"])
  assert.match(await html(), /<span data-humanist=[^>]*> two <\/span>/)
  assert.equal(await t.tab.evaluate(() => navigator.clipboard.readText()), " two ")
  await t.select(" two ", " two ")
  await t.key("ControlOrMeta+x ControlOrMeta+v")
  assert.deepEqual((await t.texts())[0][0], "one two three")
  // A whole line with its end, cut and put back.
  await t.select("one two", "one two")
  await t.key("Home Shift+ArrowDown Shift+Home")
  await t.key("ControlOrMeta+x")
  await t.key("ControlOrMeta+v")
  assert.deepEqual((await t.blocks())[0], [p("one two three"), item(0, "first"), item(0, "second"), p("end")])
  // Into a note, and from it.
  await t.select(" two ", " two ")
  await t.key("ControlOrMeta+c")
  await t.select("end", "end")
  await t.key("End")
  await t.draft("note")
  await t.type("x")
  await t.key("ControlOrMeta+v")
  await t.type("y")
  await t.key("ControlOrMeta+a ControlOrMeta+c Escape")
  assert.equal((await t.texts())[0].at(-1), "end[x two y]")
  await t.draft("start", "b")
  await t.key("End ControlOrMeta+v")
  assert.match((await t.texts())[1][0], /x two y$/)
})

await test("spaces from other apps", [{ id: "a", depth: 0, title: "T", blocks: [p("ab")] }], async t => {
  await t.select("ab", "ab")
  await t.key("Home ArrowRight")
  await t.tab.waitForFunction(() => window.draft.view.state.selection.empty && window.draft.view.state.selection.$from.parentOffset == 1)
  await t.draft("paste", "<html><body><!--StartFragment--><span> word&nbsp;</span><!--EndFragment--></body></html>", " word ", false)
  assert.deepEqual((await t.texts())[0], ["a word b"])
  await t.draft("paste", "", " plain ", true)
  assert.deepEqual((await t.texts())[0], ["a word  plain b"])
})

await test("clicking outside the text", two, async t => {
  await t.tab.mouse.click(600, 690)
  await t.type("!")
  assert.deepEqual((await t.texts()).at(-1), ["Third words.!"])
  const at = await t.tab.evaluate(() => {
    const box = document.querySelector("section p").getBoundingClientRect()
    return { left: box.left, right: box.right, y: (box.top + box.bottom) / 2 }
  })
  await t.tab.mouse.click(at.right + 60, at.y)
  await t.type("?")
  assert.deepEqual((await t.texts())[0][0], "First words.?")
  await t.tab.mouse.click(at.left - 60, at.y)
  await t.type(">")
  assert.deepEqual((await t.texts())[0][0], ">First words.?")
})

await test("another section starts at its top", [{
  id: "a", depth: 0, title: "T", blocks: Array.from({ length: 60 }, () => p("Long enough.")),
}], async t => {
  await t.tab.evaluate(() => scrollTo(0, 800))
  await t.draft("load", [{ id: "b", depth: 0, title: "U", blocks: Array.from({ length: 60 }, () => p("Other.")) }])
  assert.equal(await t.tab.evaluate(() => scrollY), 0)
})

await test("looks leave notes alone", [{
  id: "a", depth: 0, title: "T", blocks: [p("Some ", { n: [[{ t: "a " }, { t: "b", f: 2 }]] }, " text")],
}], async t => {
  const before = await t.blocks()
  await t.select("Some", "text")
  await t.key("ControlOrMeta+i")
  assert.deepEqual((await t.sent("state")).at(-1).look, ["em"])
  assert.deepEqual((await t.blocks())[0][0].s[1], before[0][0].s[1])
  await t.key("ControlOrMeta+i")
  assert.deepEqual(await t.blocks(), before)
  // A look is on when all of the text has it, as it is for the key.
  await t.select("Some", "Some")
  await t.key("ControlOrMeta+b")
  assert.deepEqual((await t.sent("state")).at(-1).look, ["strong"])
  await t.select("Some", "text")
  assert.deepEqual((await t.sent("state")).at(-1).look, [])
  await t.key("ControlOrMeta+b ControlOrMeta+b")
  assert.deepEqual(await t.blocks(), before)
  assert.deepEqual((await t.sent("state")).at(-1).look, [])
  await t.draft("start", "a")
  await t.key("End")
  await t.type(" the '90s and 'so'")
  assert.match((await t.texts())[0][0], /the ’90s and ‘so’$/)
})

const word = `<html xmlns:o="urn:schemas-microsoft-com:office:office"><head><style>p.MsoNormal{margin:0}
p.MsoListParagraphCxSpFirst, p.MsoListParagraphCxSpLast, p.MsoQuote{margin-left:.5in;mso-add-space:auto}
span.MsoFootnoteReference{mso-style-priority:99;vertical-align:super}</style></head><body lang=EN-US>
<!--StartFragment--><h1>The  Title<o:p></o:p></h1>
<p class=MsoNormal>Some <b style='mso-bidi-font-weight:normal'>bold</b> <i>and
italic</i> words.<a style='mso-footnote-id:ftn1' href="#_ftn1" name="_ftnref1" title=""><span class=MsoFootnoteReference><span style='mso-special-character:footnote'><![if !supportFootnotes]><span class=MsoFootnoteReference><span style='font-size:12.0pt'>[1]</span></span><![endif]></span></span></a> After.<o:p></o:p></p>
<p class=MsoNormal><o:p>&nbsp;</o:p></p>
<p class=MsoListParagraphCxSpFirst style='text-indent:-.25in;mso-list:l0 level1 lfo1'><![if !supportLists]><span style='font-family:Symbol'><span style='mso-list:Ignore'>·<span style='font:7.0pt "Times New Roman"'>&nbsp;&nbsp; </span></span></span><![endif]>Dot<o:p></o:p></p>
<p class=MsoListParagraphCxSpLast style='text-indent:-.25in;mso-list:l1 level2 lfo2'><![if !supportLists]><span style='mso-list:Ignore'>a.<span>&nbsp;&nbsp; </span></span><![endif]>Letter<o:p></o:p></p>
<p class=MsoQuote>Said.<o:p></o:p></p><!--EndFragment-->
<div style='mso-element:footnote-list'><![if !supportFootnotes]><br clear=all><hr align=left size=1 width="33%"><![endif]>
<div style='mso-element:footnote' id=ftn1><p class=MsoFootnoteText><a style='mso-footnote-id:ftn1' href="#_ftnref1" name="_ftn1" title=""><span class=MsoFootnoteReference><span style='mso-special-character:footnote'>[1]</span></span></a> Ong, <i>Orality</i>, 5.<o:p></o:p></p></div></div></body></html>`

const google = `<meta charset='utf-8'><b style="font-weight:normal;" id="docs-internal-guid-1"><h2 dir="ltr" style="line-height:1.38"><span style="font-size:16pt;font-weight:400;font-style:normal;text-decoration:none;vertical-align:baseline;white-space:pre-wrap;">Head</span></h2><p dir="ltr"><span style="font-weight:400;font-style:normal;white-space:pre-wrap;">Plain </span><span style="font-weight:700;font-style:italic;white-space:pre-wrap;">both</span><span style="font-weight:400;font-style:normal;white-space:pre-wrap;"> </span><a href="https://x.org/" style="text-decoration:none;"><span style="text-decoration:underline;font-weight:400">link</span></a></p><br><ul><li dir="ltr" aria-level="1"><p dir="ltr" role="presentation"><span style="font-weight:400">one</span></p></li><ul><li dir="ltr" aria-level="2"><p dir="ltr"><span>two</span></p></li></ul></ul></b>`

await test("pasting from Word and Google Docs", [{ id: "a", depth: 0, title: "T", blocks: [] }, { id: "b", depth: 0, title: "U", blocks: [p("Left right")] }], async t => {
  await t.draft("start", "a")
  await t.draft("paste", word, "x", false)
  const [blocks] = await t.blocks()
  assert.deepEqual(blocks, [
    { k: "h", n: 1, s: [{ t: "The Title" }] },
    p("Some ", { t: "bold", f: 1 }, " ", { t: "and italic", f: 2 }, " words.", { n: [[{ t: "Ong, " }, { t: "Orality", f: 2 }, { t: ", 5." }]] }, " After."),
    { k: "l", o: false, n: 0, s: [{ t: "Dot" }] }, { k: "l", o: true, n: 1, s: [{ t: "Letter" }] },
    { k: "q", s: [{ t: "Said." }] },
  ])
  await t.key("ControlOrMeta+z")
  await t.draft("paste", google, "x", false)
  assert.deepEqual((await t.blocks())[0], [
    { k: "h", n: 2, s: [{ t: "Head" }] },
    p("Plain ", { t: "both", f: 3 }, " ", { t: "link", a: "https://x.org/" }),
    { k: "l", o: false, n: 0, s: [{ t: "one" }] }, { k: "l", o: false, n: 1, s: [{ t: "two" }] },
  ])
  // A note at either end stays closed.
  await t.select("right", "right")
  await t.key("ArrowLeft")
  await t.tab.waitForFunction(() => window.draft.view.state.selection.empty)
  await t.draft("paste", `<p><sup data-note='[[{"t":"a"}]]'>1</sup>x<sup data-note='[[{"t":"b"}]]'>2</sup></p>`, "", false)
  await t.type("y")
  assert.deepEqual((await t.texts())[1], ["Left [a]x[b]yright"])
  await t.key("ControlOrMeta+z ControlOrMeta+z")
  assert.deepEqual((await t.texts())[1], ["Left right"])
  // One paragraph goes into the line it is pasted in.
  await t.select("right", "right")
  await t.draft("paste", "<p>new <script>1</script><img src=x onerror=alert(1)></p>", "", false)
  assert.deepEqual((await t.texts())[1], ["Left new"])
  await t.draft("paste", "", "one\n\ntwo", true)
  assert.deepEqual((await t.texts())[1], ["Left newone", "two"])
})

await test("changes from the other Mac", two, async t => {
  await t.draft("start", "b")
  await t.type(" Mine.")
  const sections = structuredClone(two)
  sections[0].blocks[0] = p("First words, changed.")
  sections[0].title = "Uno"
  sections[1].blocks = (await t.blocks())[1]
  await t.sent("text")
  await t.tab.evaluate(() => { window.sent = [] })
  await t.draft("load", sections)
  assert.equal((await t.sent("text")).length, 0)
  await t.type(" Still.")
  assert.deepEqual(await t.texts(), [["First words, changed.", "Second words."], ["Third words. Mine. Still."]])
  await t.key("ControlOrMeta+z ControlOrMeta+z")
  assert.deepEqual((await t.texts())[0], ["First words, changed.", "Second words."])
  assert.deepEqual(await t.titles(), ["Uno", "Two"])
  // A section more: the cursor stays in its own.
  sections.splice(1, 0, { id: "c", depth: 0, title: "New", blocks: [] })
  sections[2].blocks = (await t.blocks())[1]
  await t.draft("load", sections)
  await t.type("#")
  assert.match((await t.texts())[2][0], /#/)
})

await test("find and replace", [{ id: "a", depth: 0, title: "Print", blocks: [p("The print and ", { t: "pr", f: 2 }, "int’s end", { n: [[{ t: "On print." }]] }, ".")] }], async t => {
  await t.draft("find", "print")
  const now = async () => (await t.sent("state")).at(-1).find
  assert.deepEqual(await now(), { count: 4, at: 1 })
  await t.draft("next")
  await t.draft("replace", "ink")
  assert.deepEqual(await now(), { count: 3, at: 2 })
  await t.draft("next")
  assert.equal(await t.tab.$eval("#note", e => getComputedStyle(e).display), "block")
  await t.draft("replaceAll", "ink")
  assert.deepEqual(await t.texts(), [["The ink and ink’s end[On ink.]."]])
  assert.deepEqual(await t.titles(), ["ink"])
  await t.draft("find", "ink's")
  assert.deepEqual(await now(), { count: 1, at: 1 })
  await t.draft("find", "")
  assert.equal(await t.tab.$$eval(".found", all => all.length), 0)
})

await test("links and looks", two, async t => {
  await t.select("Second", "Second")
  await t.draft("setLink", "https://x.org/")
  assert.deepEqual((await t.blocks())[0][1].s[0], { t: "Second", a: "https://x.org/" })
  assert.equal(await t.draft("link"), "https://x.org/")
  await t.draft("look", "strong")
  const state = (await t.sent("state")).at(-1)
  assert.deepEqual(state.look, ["link", "strong"])
  assert.equal(state.selectedWords, 1)
  assert.equal(state.section, "a")
  await t.draft("setLink", "")
  assert.deepEqual((await t.blocks())[0][1].s[0], { t: "Second", f: 1 })
  await t.draft("kind", "q")
  assert.equal((await t.blocks())[0][1].k, "q")
  await t.draft("kind", "q")
  assert.equal((await t.blocks())[0][1].k, "p")
})

const cite = (c, pages = "") => ({ c, p: pages, t: "" })
const forms = {
  ong: { note: [{ t: "Walter Ong, " }, { t: "Orality", f: 2 }, { t: " (Methuen, 1982)" }], short: [{ t: "Ong, " }, { t: "Orality", f: 2 }] },
  goody: { note: [{ t: "Jack Goody, “Uses,” " }, { t: "Mind", f: 2 }, { t: " 1 (1968):" }], short: [{ t: "Goody, “Uses”" }] },
}
const notes = t => t.tab.$$eval(".note", all => all.map(one => one.title))

await test("citations: first and later, as sections move", [
  { id: "a", depth: 0, title: "One", blocks: [p("Word", { n: [[{ t: "See " }, cite("ong", "3"), { t: "." }]] }, ".")] },
  { id: "b", depth: 0, title: "Two", blocks: [p("Word", { n: [[cite("goody", "45"), { t: "; " }, cite("ong", "9"), { t: "." }]] }, ".")] },
], async t => {
  await t.draft("sources", forms, [])
  assert.deepEqual(await notes(t), ["See Walter Ong, Orality (Methuen, 1982), 3.", "Jack Goody, “Uses,” Mind 1 (1968): 45; Ong, Orality, 9."])
  await t.tab.click("section:last-child .note")
  assert.equal(await t.tab.$eval("#note", e => e.innerText.trim()), "Jack Goody, “Uses,” Mind 1 (1968): 45; Ong, Orality, 9.")
  assert.equal(await t.tab.$eval("#note em", e => e.textContent), "Mind")
  // The first one goes, so the next has the whole reference.
  const first = (await t.blocks())[0]
  await t.tab.evaluate(() => { const { view } = window.draft; view.dispatch(view.state.tr.delete(10, 20)) })
  assert.notDeepEqual((await t.blocks())[0], first)
  assert.deepEqual(await notes(t), ["Jack Goody, “Uses,” Mind 1 (1968): 45; Walter Ong, Orality (Methuen, 1982), 9."])
  assert.match(await t.tab.$eval("#note", e => e.innerText), /Walter Ong/)
  // Cited before what is shown.
  await t.draft("sources", forms, ["ong", "goody"])
  assert.deepEqual(await notes(t), ["Goody, “Uses”, 45; Ong, Orality, 9."])
  // Unknown to Humanist.
  await t.draft("sources", {}, [])
  assert.deepEqual(await notes(t), ["[source]; [source]."])
})

await test("citing while writing", two, async t => {
  await t.draft("sources", forms, [])
  await t.draft("start", "a")
  await t.draft("cite", "ong", "3", 'He said "yes"')
  await t.type(" Then")
  const note = { n: [[{ c: "ong", p: "3", t: "Ong, Orality, 3" }, { t: "." }]] }
  assert.deepEqual((await t.blocks())[0][1].s, [{ t: "Second words. “He said ‘yes’”" }, note, { t: " Then" }])
  // In a note the citation goes among its words.
  await t.draft("note")
  await t.type("See")
  await t.draft("cite", "goody")
  await t.type("; also")
  await t.draft("cite", "ong", "5")
  const after = (await t.blocks())[0][1].s.at(-1).n[0]
  assert.deepEqual(after, [{ t: "See " }, { c: "goody", p: "", t: "Goody, “Uses”" }, { t: "; also " }, { c: "ong", p: "5", t: "Ong, Orality, 5" }])
  assert.equal(await t.tab.$eval("#note", e => e.innerText.trim()), "See Jack Goody, “Uses,” Mind 1 (1968); also Ong, Orality, 5")
  // Backspace takes all of it, and Undo brings it back.
  await t.tab.waitForTimeout(600)
  await t.key("Backspace")
  assert.equal((await t.blocks())[0][1].s.at(-1).n[0].length, 3)
  await t.draft("undo")
  // A click asks Humanist, which changes it.
  await t.tab.click("#note .citation")
  assert.deepEqual((await t.sent("citation")).at(-1), { type: "citation", source: "goody", pages: "", opens: false })
  await t.draft("setCitation", "goody", "47")
  assert.deepEqual((await t.blocks())[0][1].s.at(-1).n[0][1], { c: "goody", p: "47", t: "Goody, “Uses”, 47" })
  // Writing goes on after it.
  await t.type(" x")
  assert.deepEqual((await t.blocks())[0][1].s.at(-1).n[0][2], { t: " x; also " })
})

await test("a long quotation is set off", two, async t => {
  await t.draft("sources", forms, [])
  await t.draft("start", "b")
  await t.draft("cite", "ong", "3", "word ".repeat(120))
  const blocks = (await t.blocks())[1]
  assert.deepEqual(blocks.map(b => b.k), ["p", "q"])
  assert.equal(blocks[1].s[1].n[0][0].c, "ong")
})

await test("copying citations", [{ id: "a", depth: 0, title: "", blocks: [p("One", { n: [[cite("ong", "3"), { t: "." }]] }, " two", { n: [[cite("ong", "4"), { t: "." }]] }, " end")] }], async t => {
  await t.draft("sources", forms, [])
  const before = (await t.blocks())[0]
  await t.select("One", "end")
  const html = await t.tab.evaluate(() => {
    const { view } = window.draft
    return view.serializeForClipboard(view.state.selection.content()).dom.innerHTML
  })
  assert.match(html, /1\. <span[^>]*>Walter Ong, <em>Orality<\/em> \(Methuen, 1982\), 3<\/span>/)
  assert.match(html, /2\. <span[^>]*>Ong, <em>Orality<\/em>, 4<\/span>/)
  await t.key("Backspace")
  await t.draft("paste", html, "", false)
  assert.deepEqual((await t.blocks())[0], before)
  await t.select("One", "end")
  await t.key("Backspace")
  await t.draft("paste", html.replace(/data-humanist="[^"]*"/, ""), "", false)
  assert.deepEqual((await t.blocks())[0], before)
})

await browser.close()
console.log(failed ? `${failed} failed` : "All passed")
process.exit(failed ? 1 : 0)
