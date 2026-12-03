// The design's parity test (Part VII): every gallery chart is drawn by the
// print renderer and by the web runtime, and the two are compared. The
// difference must be zero.
//
// Julia writes each chart twice (test/pages.jl): the SVG of a build without
// the interaction subtree, and a page with the runtime, at one width. Headless
// Chrome draws both, and what a reader sees is compared: every visible shape
// and string, by its box on the page, its paint and its text. A string is
// held to where it is anchored and to its width within half a per cent: Chrome
// rounds the advances of the same glyphs in the same font differently from
// one document to the next, by up to a tenth of a pixel in a long string. A
// layer the web draws on a Canvas is compared by its guides and text alone,
// since its marks are pixels there. Run `julia --project=. runtime/test/pages.jl` from the
// package folder first, then `npm run test:parity` here.

import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import puppeteer from 'puppeteer-core';

const PAGES = new URL('./pages/parity/', import.meta.url).pathname;
const CHROME = process.env.CHROME || ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/usr/bin/google-chrome', '/usr/bin/chromium'].find(existsSync);
const TOLERANCE = 0.05;       // CSS pixels: the SVG's own rounding, two decimals of a point
// On a continuous-integration runner Chrome has no sandbox of its own to use and no
// GPU: WebGL is drawn in software there.
const FLAGS = process.env.CI ? ['--no-sandbox', '--enable-unsafe-swiftshader'] : [];
let browser;
let manifest = [];

before(async () => {
  assert.ok(existsSync(PAGES + 'manifest.json'), 'run julia --project=. runtime/test/pages.jl first');
  manifest = JSON.parse(readFileSync(PAGES + 'manifest.json', 'utf8'));
  browser = await puppeteer.launch({ executablePath: CHROME, headless: true, args: FLAGS });
});
after(() => browser?.close());

// What is drawn inside an <svg>: each visible leaf with its box relative to
// the drawing, its paint as computed, and its text.
const drawn = (page, selector) => page.evaluate((selector) => {
  const svg = document.querySelector(selector);
  const origin = svg.getBoundingClientRect();
  const out = [];
  const opacityOf = (el) => {
    let o = 1;
    for (let e = el; e && e !== svg.parentNode; e = e.parentNode) o *= parseFloat(getComputedStyle(e).opacity);
    return o;
  };
  for (const el of svg.querySelectorAll('path,rect,circle,text,polygon,polyline,line,image')) {
    if (el.closest('defs,clipPath,foreignObject')) continue;
    const st = getComputedStyle(el);
    const r = el.getBoundingClientRect();
    if (st.display === 'none' || st.visibility === 'hidden' || el.getClientRects().length === 0) continue;
    const opacity = opacityOf(el);
    const paintOf = (v) => v.replace(/url\([^)]*\)/, 'url(gradient)');        // a gradient's id is the drawing's own
    const fill = st.fill === 'none' || parseFloat(st.fillOpacity) === 0 ? 'none' : paintOf(st.fill);
    const stroke = st.stroke === 'none' || parseFloat(st.strokeWidth) === 0 || parseFloat(st.strokeOpacity) === 0 ? 'none' : st.stroke;
    if (opacity === 0 || (fill === 'none' && stroke === 'none' && el.tagName !== 'image')) continue;
    const layer = (el.getAttribute('data-id') ?? el.closest('[data-id]')?.getAttribute('data-id') ?? '').match(/^l(\d+)-/)?.[1] ?? '';
    out.push({
      tag: el.tagName, layer, role: el.getAttribute('data-role') ?? '',
      x: r.x - origin.x, y: r.y - origin.y, w: r.width, h: r.height,
      paint: [fill, stroke, stroke === 'none' ? '' : st.strokeWidth, stroke === 'none' ? '' : st.strokeDasharray,
        (+opacity.toFixed(3)), fill === 'none' ? '' : st.fillOpacity, stroke === 'none' ? '' : st.strokeOpacity].join('|'),
      text: el.tagName === 'text' ? el.textContent : '',
      anchor: el.tagName === 'text' ? st.textAnchor : '',
    });
  }
  return { items: out, width: origin.width, height: origin.height };
}, selector);

// Pair every item of `a` with one of `b` that has the same kind, paint and
// text and a box within the tolerance; what is left on either side differs.
function unmatched(a, b) {
  const key = (it) => [it.tag, it.paint, it.text].join('¦');
  const pool = new Map();
  for (const it of b) (pool.get(key(it)) ?? pool.set(key(it), []).get(key(it))).push(it);
  const at = (it) => it.anchor === 'middle' ? it.x + it.w / 2 : it.anchor === 'end' ? it.x + it.w : it.x;
  const close = (p, q) => p.text
    ? p.anchor === q.anchor && Math.abs(at(p) - at(q)) <= TOLERANCE + 0.0025 * p.w && Math.abs(p.y - q.y) <= TOLERANCE &&
      Math.abs(p.w - q.w) <= TOLERANCE + 0.005 * p.w && Math.abs(p.h - q.h) <= TOLERANCE
    : Math.abs(p.x - q.x) <= TOLERANCE && Math.abs(p.y - q.y) <= TOLERANCE &&
      Math.abs(p.w - q.w) <= TOLERANCE && Math.abs(p.h - q.h) <= TOLERANCE;
  const left = [];
  for (const it of a) {
    const cands = pool.get(key(it)) ?? [];
    const k = cands.findIndex((q) => close(it, q));
    if (k < 0) left.push(it);
    else cands.splice(k, 1);
  }
  return [left, [...pool.values()].flat()];
}

const show = (it) => `${it.tag}${it.role ? '[' + it.role + ']' : ''}${it.layer ? ' l' + it.layer : ''} ` +
  `(${it.x.toFixed(2)}, ${it.y.toFixed(2)}, ${it.w.toFixed(2)} × ${it.h.toFixed(2)}) ${it.text ? JSON.stringify(it.text) + ' ' : ''}${it.paint}`;

async function open(file, width, height) {
  const page = await browser.newPage();
  const errors = [];
  page.on('pageerror', (e) => errors.push(e.message));
  await page.emulateMediaFeatures([{ name: 'prefers-reduced-motion', value: 'reduce' }]);
  await page.setViewport({ width, height });
  await page.goto('file://' + PAGES + file, { waitUntil: 'load' });
  await page.evaluate(() => document.fonts?.ready);
  page.errors = errors;
  return page;
}

test('print and the web draw every gallery chart alike', async () => {
  const report = [];
  let compared = 0;
  for (const entry of manifest) {
    if (entry.skip) continue;
    const web = await open(entry.file + '.html', 672, 900);         // 640 px for the chart: its own width
    const print = await open(entry.file + '.svg', 672, 900);
    const w = await drawn(web, '.cj-l.cj-on svg');
    const p = await drawn(print, 'svg');
    assert.deepEqual(web.errors, [], entry.name);
    // layers the web draws on a Canvas: their marks are pixels there
    const dense = await web.evaluate(() => [...document.querySelectorAll('.cj-l.cj-on [data-layer]')].map((e) => e.getAttribute('data-layer')));
    const keep = (it) => !(it.layer && dense.includes(it.layer)) && it.tag !== 'image';
    const [onlyPrint, onlyWeb] = unmatched(p.items.filter(keep), w.items.filter(keep));
    const size = Math.abs(w.width - p.width) > TOLERANCE || Math.abs(w.height - p.height) > TOLERANCE;
    if (size || onlyPrint.length || onlyWeb.length) {
      report.push(`${entry.file} "${entry.name}": ${size ? `sizes ${p.width}×${p.height} and ${w.width}×${w.height}; ` : ''}` +
        `${onlyPrint.length} only in print, ${onlyWeb.length} only on the web\n` +
        onlyPrint.slice(0, 4).map((it) => '    print  ' + show(it)).join('\n') + '\n' +
        onlyWeb.slice(0, 4).map((it) => '    web    ' + show(it)).join('\n'));
    }
    compared += 1;
    await web.close();
    await print.close();
  }
  assert.ok(compared >= 30, `${compared} charts compared`);
  assert.equal(report.length, 0, `\n${report.join('\n')}`);
});

test('the charts left out are those whose print form differs by design', () => {
  const skipped = manifest.filter((e) => e.skip);
  assert.ok(skipped.length <= 6, skipped.map((e) => e.name).join(', '));
  for (const e of skipped) assert.match(e.skip, /composite|navigator|time/, e.name);
});
