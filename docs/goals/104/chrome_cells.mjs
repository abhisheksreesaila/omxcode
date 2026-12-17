// Goal 104 (the Mac): Chrome's picture of every cell of a corpus file (docs/goals/104/textcorpus.py's columns), one PNG
// a cell, as textcorpus.py's chrome() draws them on Linux: the line at (x, 10) CSS px in its face, on its background.
//   node chrome_cells.mjs <corpus.tsv> <fonts dir> <out dir>      (Playwright from NODE_PATH; the installed Chrome: channel chrome)
import fs from 'node:fs'
import path from 'node:path'
import { createRequire } from 'node:module'
const require = createRequire(path.join(process.env.PW_FROM || process.cwd(), 'x.js'))
const { chromium } = require('playwright')
const [tsv, fonts, out] = process.argv.slice(2)
const FACES = [['Geist', 'geist/Geist[wght].ttf'], ['IBM Plex Sans', 'ibmplexsans/IBMPlexSans[wdth,wght].ttf'], ['Source Serif 4', 'sourceserif4/SourceSerif4[opsz,wght].ttf'],
  ['Geist Mono', 'geistmono/GeistMono[wght].ttf'], ['Bricolage Grotesque', 'bricolagegrotesque/BricolageGrotesque[opsz,wdth,wght].ttf']]
const css = FACES.map(([f, file]) => `@font-face{font-family:'${f}';font-weight:100 900;src:url(data:font/ttf;base64,${fs.readFileSync(path.join(fonts, file)).toString('base64')})}`).join('')
const cells = fs.readFileSync(tsv, 'utf8').split('\n').filter(Boolean).map((l) => { const f = l.split('\t'); return { id: f[0], family: f[1], weight: f[2], size: f[3], k: +f[4], fg: f[5], bg: f[6], w: +f[7], h: +f[8], text: f[9], x: f[10] ?? '10' } })
fs.mkdirSync(out, { recursive: true })
const browser = await chromium.launch({ channel: 'chrome', headless: true })
for (const k of [...new Set(cells.map((c) => c.k))]) {
  const ctx = await browser.newContext({ deviceScaleFactor: k, viewport: { width: 400, height: 100 } })
  const pg = await ctx.newPage()
  for (const c of cells.filter((c) => c.k === k)) {
    await pg.setViewportSize({ width: Math.round(c.w / k), height: Math.round(c.h / k) })
    await pg.setContent(`<html><head><style>${css} body{margin:0;background:#${c.bg}} span{position:absolute;left:${c.x}px;top:10px;font:${c.weight} ${c.size}px '${c.family}';color:#${c.fg};white-space:pre}</style></head><body><span>${c.text}</span></body></html>`)
    const n = await pg.evaluate(() => document.fonts.ready.then(() => [...document.fonts].filter((f) => f.status === 'loaded').length))
    if (n < 1) throw new Error(`${c.id}: no web face loaded`)
    await pg.screenshot({ path: path.join(out, `${c.id}.png`), clip: { x: 0, y: 0, width: c.w / k, height: c.h / k } })
  }
  await ctx.close()
}
fs.writeFileSync(path.join(out, 'chrome.txt'), `Chrome ${browser.version()} (installed, headless), ${cells.length} cells\n`)
await browser.close()
console.log(`chrome: ${cells.length} cells -> ${out}`)
