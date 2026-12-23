// Draws the boards of this folder as PNG files, without the Claude Design runtime and without a network:
//   node render.js <png folder> [board ...]
// Each board's Main import is expanded with Main.dc.html's own template and script (sc-for, sc-if and {{holes}} only),
// headless Chrome takes the screenshot, and the fonts are the kit's (shell/kit/fonts).
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { pathToFileURL } = require('url');

const dir = __dirname;
const out = path.resolve(process.argv[2]);
const only = process.argv.slice(3);
const chrome = 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const url = (p) => pathToFileURL(path.resolve(dir, p)).href;
const font = (family, weight, file) => `@font-face{font-family:"${family}";font-weight:${weight};src:url("${url('../../../shell/kit/fonts/' + file)}")}`;
const fonts = [font('Inter', 300, 'Inter-Light.ttf'), font('Inter', 400, 'Inter-Regular.ttf'), font('Inter', 600, 'Inter-SemiBold.ttf'),
  font('Inter', 700, 'Inter-Bold.ttf'), font('Material Symbols Rounded', 400, 'MaterialSymbolsRounded.ttf'),
  font('Material Symbols Rounded Filled', 400, 'MaterialSymbolsRoundedFilled.ttf')].join('');

const src = fs.readFileSync(path.join(dir, 'Main.dc.html'), 'utf8');
const helmet = src.match(/<helmet>([\s\S]*?)<\/helmet>/)[1];
const template = src.match(/<\/helmet>([\s\S]*?)<\/x-dc>/)[1];
const code = src.match(/<script type="text\/x-dc"[^>]*>([\s\S]*?)<\/script>/)[1];
global.DCLogic = class { constructor(props) { this.props = props; } };
const Component = new Function(code + '\nreturn Component;')();

const get = (o, p) => p.trim().split('.').reduce((a, k) => (a == null ? a : a[k]), o);
const escape = (v) => String(v ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;');
const fill = (s, ctx) => s.replace(/\{\{([^}]*)\}\}/g, (_, p) => escape(get(ctx, p)));
function render(t, ctx) {
  const open = /<sc-(for|if)([^>]*)>/g;
  let res = '', last = 0, m;
  while ((m = open.exec(t))) {
    res += fill(t.slice(last, m.index), ctx);
    const tag = /<(\/?)sc-(?:for|if)[^>]*>/g;
    tag.lastIndex = open.lastIndex;
    let depth = 1, e;
    while (depth > 0 && (e = tag.exec(t))) depth += e[1] ? -1 : 1;
    const body = t.slice(open.lastIndex, e.index);
    const value = get(ctx, m[2].match(/\{\{([^}]*)\}\}/)[1]);
    if (m[1] === 'for') for (const item of value || []) res += render(body, { ...ctx, [m[2].match(/as="([^"]*)"/)[1]]: item });
    else if (value) res += render(body, ctx);
    last = open.lastIndex = tag.lastIndex;
  }
  return res + fill(t.slice(last), ctx);
}
const props = (attrs) => Object.fromEntries([...attrs.matchAll(/([\w-]+)="([^"]*)"/g)].map((a) => [a[1], a[2]]));

fs.mkdirSync(out, { recursive: true });
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'ruya-boards-'));
for (const file of fs.readdirSync(dir).filter((n) => n.endsWith('.dc.html') && n !== 'Main.dc.html')) {
  const name = file.replace('.dc.html', '');
  if (only.length && !only.includes(name)) continue;
  const board = fs.readFileSync(path.join(dir, file), 'utf8');
  const size = JSON.parse(board.match(/data-props='([^']*)'/)[1]).$preview;
  const body = board.match(/<\/helmet>([\s\S]*?)<\/x-dc>/)[1]
    .replace(/<dc-import name="Main"([^>]*)><\/dc-import>/g, (_, a) => render(template, new Component(props(a)).renderVals()));
  const page = path.join(work, name + '.html');
  fs.writeFileSync(page, `<!doctype html><html><head><meta charset="utf-8"><link rel="stylesheet" href="${url('../ds/ruya/components/bundle.css')}">`
    + `<style>${fonts}html,body{margin:0;background:#000}</style>${helmet}</head><body>${body}</body></html>`);
  const r = spawnSync(chrome, ['--headless=new', '--disable-gpu', '--hide-scrollbars', '--force-device-scale-factor=1', '--allow-file-access-from-files',
    `--window-size=${size.width},${size.height}`, '--virtual-time-budget=3000', `--screenshot=${path.join(out, name + '.png')}`, pathToFileURL(page).href]);
  console.log(name, `${size.width}x${size.height}`, r.status);
}
fs.rmSync(work, { recursive: true, force: true });
