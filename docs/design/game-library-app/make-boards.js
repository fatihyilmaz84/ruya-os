// The list of this folder's boards. Writes every <board>.dc.html and canvas.json; a board is one state of Main.dc.html.
//   node make-boards.js
const fs = require('fs');
const path = require('path');

// [file, screen, state, variants]: '' English at 100 %, tr, 150, 200, 720 (a 1280 x 720 screen)
const pages = [
  ['name', '0 The name', [['Names', 'names', 'default', ' tr']]],
  ['signin', '1 Sign in', [
    ['Welcome', 'welcome', 'default', ' tr 720 200 tr-200'],
    ['Qr', 'qr', 'waiting', ' tr 720 200 tr-200'], ['Qr-checking', 'qr', 'checking', ''],
    ['Qr-offline', 'qr', 'offline', ' tr'], ['Qr-refused', 'qr', 'refused', ' tr-200'], ['Qr-down', 'qr', 'down', ''],
    ['Type', 'type', 'default', ' tr 200'], ['Type-empty', 'type', 'empty', ''], ['Type-bad', 'type', 'bad', ' tr'],
  ]],
  ['phone', '2 The phone page', [
    ['Phone', 'phone', 'start', ' tr'], ['Phone-pasted', 'phone', 'pasted', ''], ['Phone-bad', 'phone', 'bad', ' tr'],
    ['Phone-done', 'phone', 'done', ' tr'], ['Phone-closed', 'phone', 'closed', ''],
  ]],
  ['games', '3 Your games', [
    ['Games', 'grid', 'default', ' tr 720 200'], ['Games-installed', 'grid', 'installed', ' tr'], ['Games-states', 'grid', 'states', ' tr'],
    ['Games-loading', 'grid', 'loading', ''], ['Games-empty', 'grid', 'empty', ' tr'], ['Games-error', 'grid', 'error', ' tr'],
    ['Games-offline', 'grid', 'offline', ' tr'], ['Games-signedout', 'grid', 'signedout', ' tr'], ['Games-noresult', 'grid', 'noresult', ''],
  ]],
  ['game', '4 A game', [
    ['Game', 'game', 'get', ' tr 720 200'], ['Game-maynotrun', 'game', 'mayNotRun', ' tr'], ['Game-onconsole', 'game', 'onconsole', ' tr'],
    ['Game-downloading', 'game', 'downloading', ' tr 200 tr-200'], ['Game-paused', 'game', 'paused', ' tr'], ['Game-waiting', 'game', 'waiting', ''],
    ['Game-failed', 'game', 'failed', ' tr'], ['Game-diskfull', 'game', 'diskfull', ''],
    ['Game-installed', 'game', 'installed', ' tr'], ['Game-shared', 'game', 'shared-installed', ' tr'],
    ['Game-update', 'game', 'update', ' tr tr-200'], ['Game-updating', 'game', 'updating', ''], ['Game-running', 'game', 'running', ''],
    ['Game-busy', 'game', 'busy', ''], ['Game-signin', 'game', 'signin', ''],
  ]],
  ['install', '5 Warning, install, remove', [
    ['Warn', 'warn', 'anticheat', ' tr 200 tr-200'], ['Warn-launcher', 'warn', 'launcher', ' tr'],
    ['Sheet', 'sheet', 'default', ' tr 720 200 tr-200'], ['Sheet-checking', 'sheet', 'checking', ''], ['Sheet-nospace', 'sheet', 'nospace', ' tr'], ['Sheet-failed', 'sheet', 'failed', ''],
    ['Confirm-cancel', 'confirm', 'cancel', ' tr'], ['Confirm-uninstall', 'confirm', 'uninstall', ' tr'], ['Confirm-remove', 'confirm', 'remove', ' tr tr-200'],
  ]],
  ['settings', '6 Settings', [
    ['Settings', 'settings', 'default', ' tr 200 tr-200'], ['Settings-signedout', 'settings', 'signedout', ''], ['Confirm-signout', 'confirm', 'signout', ' tr'],
  ]],
  ['console', '7 On the console', [
    ['Home', 'home', 'default', ' tr'], ['Home-options', 'options', 'default', ' tr'], ['Library', 'library', 'default', ' tr'],
    ['Library-source', 'library', 'source', ''], ['Console-game', 'shellgame', 'default', ' tr'],
  ]],
];

const STRIP = 130;
for (const f of fs.readdirSync(__dirname)) if (f.endsWith('.dc.html') && f !== 'Main.dc.html') fs.unlinkSync(path.join(__dirname, f));
const boards = { 'Main.dc.html': { x: 0, y: -1500, w: 1920, h: 1080 + STRIP, title: 'Main: every board is this component (screen, state, lang, size, theme, app)', page: pages[0][0] } };
const order = ['Main.dc.html'];
for (const [page, , rows] of pages) {
  let line = 0, x = 0;
  for (const [name, screen, state, variants] of rows) {
    for (const v of variants.split(' ')) {
      const parts = v.split('-'), small = parts.includes('720'), phone = screen === 'phone';
      const size = parts.find((q) => ['150', '200'].includes(q)) ?? '100', lang = parts.includes('tr') ? 'tr' : 'en';
      const s = Number(size) / 100, k = (small ? 2 / 3 : 1) * s;
      const iw = phone ? 390 : 1920 / s, ih = phone ? 844 : (1080 + STRIP) / s;
      const w = phone ? 390 : Math.round(1920 * (small ? 2 / 3 : 1)), h = phone ? 844 : Math.round((1080 + STRIP) * (small ? 2 / 3 : 1));
      const file = name + (v ? '-' + v : '') + '.dc.html';
      const main = `<dc-import name="Main" screen="${screen}" state="${state}" lang="${lang}" size="${size}" hint-size="${iw}px,${ih}px"></dc-import>`;
      const body = phone || k === 1 ? main : `<div style="width:${w}px;height:${h}px;overflow:hidden"><div style="width:${iw}px;height:${ih}px;transform:scale(${+k.toFixed(7)});transform-origin:0 0">${main}</div></div>`;
      fs.writeFileSync(path.join(__dirname, file), `<!doctype html>
<html lang="${lang}">
<head>
<meta charset="utf-8">
<title>${file.replace('.dc.html', '')}</title>
<script src="./support.js"></script>
<link rel="stylesheet" href="ds/ruya/components/bundle.css">
</head>
<body>
<x-dc>
<helmet>
<style>body{margin:0}</style>
</helmet>
${body}
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{"$preview":{"width":${w},"height":${h}}}'>
class Component extends DCLogic {
  renderVals() { return {}; }
}
</script>
</body>
</html>
`);
      // a row holds up to five boards
      if (x > 0 && x + w > 5 * 2000) { x = 0; line++; }
      boards[file] = { x, y: line * (phone ? 964 : 1330), w, h, title: file.replace('.dc.html', ''), page };
      order.push(file);
      x += w + 80;
    }
  }
}
fs.writeFileSync(path.join(__dirname, 'canvas.json'), JSON.stringify({ v: 3, createdOnFiles: { v: 1, at: '2027-01-01T12:00:00Z' }, title: 'RuyaOS Game Library App', launch: { view: 'canvas', page: pages[0][0] }, pages: pages.map(([id, name]) => ({ id, name })), boards, order, notes: {}, designSystems: [] }, null, 1) + '\n');
console.log(Object.keys(boards).length + ' boards');
