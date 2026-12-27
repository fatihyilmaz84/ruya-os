// Draws the boards of this folder as PNG files, without the Claude Design runtime and without a network:
//   node render.js <png folder> [board ...]
// Each board's Main import is expanded with Main.dc.html's own template and script (sc-for, sc-if and {{holes}} only),
// headless Chrome takes the screenshot, and the fonts are the kit's (shell/kit/fonts).
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');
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
const jobs = [];
for (const file of fs.readdirSync(dir).filter((n) => n.endsWith('.dc.html') && n !== 'Main.dc.html')) {
  const name = file.replace('.dc.html', '');
  if (only.length && !only.includes(name)) continue;
  const board = fs.readFileSync(path.join(dir, file), 'utf8');
  const size = JSON.parse(board.match(/data-props='([^']*)'/)[1]).$preview;
  const body = board.match(/<\/helmet>([\s\S]*?)<\/x-dc>/)[1]
    .replace(/<dc-import name="Main"([^>]*)><\/dc-import>/g, (_, a) => render(template, new Component(props(a)).renderVals()));
  const page = path.join(work, name + '.html');
  fs.writeFileSync(page, `<!doctype html><html><head><meta charset="utf-8"><base href="${url('.')}/"><link rel="stylesheet" href="${url('../ds/ruya/components/bundle.css')}">`
    + `<style>${fonts}html,body{margin:0;background:#000}</style>${helmet}</head><body>${body}</body></html>`);
  jobs.push({ name, page, size });
}
// One Chrome for all boards, spoken to over its debugging pipe (file descriptors 3 and 4, one JSON message per NUL), with
// three tabs that share the boards. A board that does not load within 20 s fails the run.
const browser = spawn(chrome, ['--headless=new', '--disable-gpu', '--hide-scrollbars', '--allow-file-access-from-files', '--no-first-run', '--remote-debugging-pipe',
  `--user-data-dir=${path.join(work, 'profile')}`], { stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'] });
const waiting = new Map(), loaded = new Map();
let id = 0, rest = '';
browser.stdio[4].setEncoding('utf8').on('data', (chunk) => {
  const parts = (rest + chunk).split('\0');
  rest = parts.pop();
  for (const m of parts.map((q) => JSON.parse(q))) {
    if (m.id) { const w = waiting.get(m.id); waiting.delete(m.id); if (m.error) w.no(new Error(m.error.message)); else w.yes(m.result); }
    else if (m.method === 'Page.loadEventFired') loaded.get(m.sessionId)?.();
  }
});
const send = (method, params, sessionId) => new Promise((yes, no) => { waiting.set(++id, { yes, no }); browser.stdio[3].write(JSON.stringify({ id, method, params, sessionId }) + '\0'); });
const tab = async () => {
  const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
  const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
  await send('Page.enable', {}, sessionId);
  while (jobs.length) {
    const { name, page, size } = jobs.shift();
    await send('Emulation.setDeviceMetricsOverride', { width: size.width, height: size.height, deviceScaleFactor: 1, mobile: false }, sessionId);
    const ready = new Promise((yes, no) => { const late = setTimeout(() => no(new Error(name + ' did not load')), 20000); loaded.set(sessionId, () => { clearTimeout(late); yes(); }); });
    await send('Page.navigate', { url: pathToFileURL(page).href }, sessionId);
    await ready;
    await send('Runtime.evaluate', { expression: 'document.fonts.ready.then(() => 1)', awaitPromise: true }, sessionId);
    const { data } = await send('Page.captureScreenshot', { format: 'png' }, sessionId);
    fs.writeFileSync(path.join(out, name + '.png'), Buffer.from(data, 'base64'));
  }
};
const count = jobs.length;
Promise.all([tab(), tab(), tab()]).then(() => console.log(`${count} boards in ${out}`), (e) => { console.log('FAILED: ' + e.message); process.exitCode = 1; })
  .finally(() => { browser.on('close', () => fs.rmSync(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 })); browser.kill(); });
