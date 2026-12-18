# How the PNG renders in `png/` were made (RUY-932)

The PNGs are **local approximations** of the boards, not the Claude Design runtime (a claude.ai canvas needs the
owner's sign-in). They exist so the boards can be looked at in the repository. Where a PNG and the runtime differ, the
canvas is right. Nothing in the `.dc.html` files or in `04-design-system.md` was changed to make a render work.

## What is needed

- Node 20 (no packages), Google Chrome (headless), Python 3 with Pillow, and a network connection (Inter and Material
  Symbols Rounded are loaded from Google Fonts while rendering).
- A scratch folder outside the repository, called `<work>` below.

## Steps

1. Save the three scripts below as `<work>/render-boards.js`, `<work>/capture.js` and `<work>/optimize.py`.
2. Expand every board into a static page (the working folder is `docs/design/home`):

   ```
   node <work>/render-boards.js docs/design/home <work>/boards
   ```

3. Screenshot each page at its board size (1920x1080, 1280x720 for `-720`, 3008x700 for `Overview`; the script reads
   the sizes from `<work>/boards/sizes.json`):

   ```
   node <work>/capture.js <work>/boards <work>/png
   ```

4. Reduce each PNG to a 256-colour palette (the originals are about 1 MB):

   ```
   python -I <work>/optimize.py <work>/png docs/design/home/png 256
   ```

   `Empty-home.png` came out at 449 KB, so it was reduced again with `160` as the last argument (380 KB). Every PNG
   is under 400 KB.

5. Read every PNG: the focus ring, the hint bar, the Turkish text on the `-tr` boards, and nothing clipped by the
   safe area unless the board means it (a card cut at the right edge is the sideways-scroll peek).

## How faithful they are

- `render-boards.js` replaces each `<dc-import name="Main" scene=".." lang="..">` with `Main.dc.html`'s template
  rendered by its own `renderVals()`, supporting only what the boards use: `<sc-for>`, `<sc-if>` and `{{dotted.path}}`
  holes. The wrappers of the thin boards (the 720p scale, the `Overview` miniatures) are kept as they are.
- Not reproduced: the real Claude Design runtime, its canvas chrome and its fonts hinting. The Material Symbols and
  Inter faces are the ones the boards ask for.
- The 256-colour palette with dithering can show faint banding in the large soft glows behind the hero.

## `render-boards.js`

```js
const fs = require('fs');
const path = require('path');
const dir = path.resolve(process.argv[2]) + path.sep;
const out = path.resolve(process.argv[3]) + path.sep;
fs.mkdirSync(out, { recursive: true });
const bundle = 'file:///' + path.resolve(dir, '../ds/ruya/components/bundle.css').replace(/\\/g, '/');

const src = fs.readFileSync(dir + 'Main.dc.html', 'utf8');
const helm = src.match(/<helmet>([\s\S]*?)<\/helmet>/)[1].replace(/<link[^>]*>/g, '');
const tpl = src.match(/<\/helmet>([\s\S]*?)<\/x-dc>/)[1];
const code = src.match(/<script type="text\/x-dc"[^>]*>([\s\S]*?)<\/script>/)[1];
global.DCLogic = class { constructor(p) { this.props = p; } };
const C = new Function(code + '\nreturn Component;')();

function get(o, p) { return p.trim().split('.').reduce((a, k) => (a == null ? a : a[k]), o); }
function render(t, ctx) {
  const re = /<(\/?)sc-(for|if)([^>]*)>/g;
  function sub(s, c) { return s.replace(/\{\{([^}]*)\}\}/g, (_, p) => { const v = get(c, p); return v == null ? '' : v; }); }
  function parseBlock(pos) {
    let depth = 1; const r2 = /<(\/?)sc-(for|if)([^>]*)>/g; r2.lastIndex = pos; let m;
    while ((m = r2.exec(t))) { depth += m[1] === '/' ? -1 : 1; if (depth === 0) break; }
    const body = t.slice(pos, m.index);
    return { end: r2.lastIndex, render: (c) => render(body, c) };
  }
  let res = ''; let last = 0; let m;
  while ((m = re.exec(t))) {
    res += sub(t.slice(last, m.index), ctx);
    const kind = m[2], attrs = m[3];
    const inner = parseBlock(re.lastIndex);
    if (kind === 'if') {
      if (get(ctx, attrs.match(/value="\{\{([^}]*)\}\}"/)[1])) res += inner.render(ctx);
    } else {
      const list = get(ctx, attrs.match(/list="\{\{([^}]*)\}\}"/)[1]) || [];
      const as = attrs.match(/as="([^"]*)"/)[1];
      list.forEach((it, i) => { res += inner.render(Object.assign({}, ctx, { [as]: it, $index: i })); });
    }
    last = inner.end; re.lastIndex = last;
  }
  return res + sub(t.slice(last), ctx);
}
function attr(s, n) { const m = s.match(new RegExp(n + '="([^"]*)"')); return m ? m[1] : undefined; }
function main(attrs) {
  const props = { scene: attr(attrs, 'scene'), lang: attr(attrs, 'lang'), theme: attr(attrs, 'theme') };
  return render(tpl, new C(props).renderVals());
}

const sizes = {};
for (const f of fs.readdirSync(dir).filter((n) => n.endsWith('.dc.html') && n !== 'Main.dc.html')) {
  const name = f.replace('.dc.html', '');
  const s = fs.readFileSync(dir + f, 'utf8');
  let body = s.match(/<\/helmet>([\s\S]*?)<\/x-dc>/)[1];
  body = body.replace(/<dc-import name="Main"([^>]*)><\/dc-import>/g, (_, a) => main(a));
  const lang = (s.match(/<html lang="([a-z]+)"/) || [])[1] || 'en';
  const pv = JSON.parse(s.match(/data-props='([^']*)'/)[1]).$preview;
  sizes[name] = [pv.width, pv.height];
  fs.writeFileSync(out + name + '.html',
    '<!doctype html><html lang="' + lang + '"><head><meta charset="utf-8"><link rel="stylesheet" href="' + bundle + '">' +
    '<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@300;400;600;700&display=swap">' +
    '<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Material+Symbols+Rounded:opsz,wght,FILL,GRAD@40,400,0..1,0&display=block">' +
    helm + '<style>html,body{margin:0;background:#000}</style></head><body>' + body + '</body></html>');
}
fs.writeFileSync(out + 'sizes.json', JSON.stringify(sizes));
console.log(Object.keys(sizes).length + ' boards');
```

## `capture.js`

```js
// usage: node capture.js <boards-folder> <png-folder> [name ...]
const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');
const boards = path.resolve(process.argv[2]);
const png = path.resolve(process.argv[3]);
fs.mkdirSync(png, { recursive: true });
const sizes = JSON.parse(fs.readFileSync(path.join(boards, 'sizes.json'), 'utf8'));
const only = process.argv.slice(4);
const chrome = 'C:/Program Files/Google/Chrome/Application/chrome.exe';
for (const name of Object.keys(sizes)) {
  if (only.length && !only.includes(name)) continue;
  const [w, h] = sizes[name];
  const url = 'file:///' + path.join(boards, name + '.html').replace(/\\/g, '/');
  const r = spawnSync(chrome, ['--headless=new', '--disable-gpu', '--hide-scrollbars', '--force-device-scale-factor=1',
    '--window-size=' + w + ',' + h, '--virtual-time-budget=15000', '--screenshot=' + path.join(png, name + '.png'), url],
    { encoding: 'utf8' });
  console.log(name, w + 'x' + h, r.status);
}
```

## `optimize.py`

```python
import sys, os
from PIL import Image

src, dst = sys.argv[1], sys.argv[2]
colors = int(sys.argv[3]) if len(sys.argv) > 3 else 256
os.makedirs(dst, exist_ok=True)
for n in sorted(os.listdir(src)):
    if not n.endswith(".png"):
        continue
    im = Image.open(os.path.join(src, n)).convert("RGB")
    q = im.quantize(colors=colors, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.FLOYDSTEINBERG)
    out = os.path.join(dst, n)
    q.save(out, optimize=True)
    print(n, im.size, os.path.getsize(out) // 1024, "KB")
```
