// Writes the page Humanist ships: one file, so nothing is loaded from
// anywhere. `--check` only says whether it is up to date.
import { build } from "esbuild"
import { readFileSync, readdirSync, writeFileSync } from "node:fs"

const out = new URL("../../Sources/Humanist/Resources/Writing/", import.meta.url)
const here = name => new URL(name, import.meta.url)
const { outputFiles: [script] } = await build({
  entryPoints: [here("src/main.js").pathname], bundle: true, minify: true, write: false,
  format: "iife", target: "safari26", charset: "utf8", legalComments: "none",
})
const css = readFileSync(here("src/editor.css"), "utf8")
const html = `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
<title>Draft</title>
<style>
${css}</style>
</head>
<body>
<div id="page"></div>
<script>${script.text.replace(/<\/script/g, "<\\/script").trim()}</script>
</body>
</html>
`
const licenses = readdirSync(here("node_modules")).filter(name => /^(prosemirror-|orderedmap|rope-sequence|w3c-keyname)/.test(name))
  .map(name => {
    const { version } = JSON.parse(readFileSync(here(`node_modules/${name}/package.json`)))
    return `${name} ${version}\n\n${readFileSync(here(`node_modules/${name}/LICENSE`), "utf8").trim()}\n`
  }).join("\n----\n\n")
for (const [name, text] of [["editor.html", html], ["licenses.txt", licenses]]) {
  if (process.argv.includes("--check")) {
    if (readFileSync(new URL(name, out), "utf8") != text) {
      console.error(`${name} is out of date. Run npm run build.`)
      process.exit(1)
    }
  } else writeFileSync(new URL(name, out), text)
}
