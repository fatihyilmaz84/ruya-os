// The list of this folder's boards. Writes every <board>.dc.html and canvas.json; a board is one state of Main.dc.html.
//   node make-boards.js
const fs = require('fs');
const path = require('path');

// [file, state, variants]: '' English, tr, 720, tr-720, 150, tr-150, 200, tr-200, and a theme's name
const pages = [
  ['storage', '1 Settings > Storage', [
    ['Storage', 's-used', ' tr 720 150'], ['Storage-free', 's-free', ''], ['Storage-menu', 's-menu', ' tr'], ['Storage-cant', 's-cant', ''],
    ['Storage-away', 's-away', ''], ['Storage-check', 's-check', ''], ['Storage-checked', 's-checked', '']]],
  ['cards', '2 The cards: add, remove, move', [
    ['Add', 'c-add', ' tr'], ['Add-busy', 'c-busy', ''], ['Add-failed', 'c-failed', ''], ['Add-choose', 'c-choose', ' tr 200'],
    ['Remove', 'c-remove', ' tr tr-200'], ['Move', 'm-many', ' tr tr-200'], ['Move-one', 'm-one', ''], ['Move-long', 'm-long', ''], ['Move-room', 'm-room', ''], ['Move-open', 'm-open', '']]],
  ['manager', '3 ROM Manager', [
    ['Rm-storage', 'r-storage', ' tr 720 200'], ['Rm-storage-empty', 'r-empty', ''], ['Rm-storage-failed', 'r-failed', ''],
    ['Rm-place', 'r-place', ''], ['Rm-place-away', 'r-placeaway', ' tr'], ['Rm-choose', 'r-choose', ' 200'], ['Rm-target', 'r-target', ' tr tr-200'],
    ['Rm-game', 'r-game', ''], ['Rm-game-away', 'r-gameaway', ' tr'], ['Rm-stop', 'r-stop', ''], ['Result', 'r-result', ' tr 200'], ['Result-check', 'r-resultcheck', '']]],
  ['unplug', '4 Eject and unplug', [
    ['Eject-game', 'u-ejectgame', ' tr'], ['Eject-move', 'u-ejectmove', ''], ['Pulled-game', 'u-pulled', ' tr'], ['Page-away', 'u-page', ''], ['Grid-away', 'u-grid', ' tr'], ['Grid-back', 'u-back', '']]],
  ['jobs', '5 Jobs', [['Jobs', 'j-move', ' tr'], ['Jobs-menu', 'j-menu', '']]],
];

const STRIP = 190;
for (const f of fs.readdirSync(__dirname)) if (f.endsWith('.dc.html') && f !== 'Main.dc.html') fs.unlinkSync(path.join(__dirname, f));
const boards = { 'Main.dc.html': { x: 0, y: -1700, w: 1920, h: 1080 + STRIP, title: 'Main: every board is this component (state, lang, size, theme)', page: 'storage' } };
for (const [page, , rows] of pages) {
  rows.forEach(([name, state, variants], line) => {
    let x = 0;
    for (const v of variants.split(' ')) {
      const parts = v.split('-'), small = parts.includes('720');
      const size = parts.find((q) => q === '150' || q === '200') ?? '100', lang = parts.includes('tr') ? 'tr' : 'en';
      const theme = ['daylight', 'ember'].find((t) => parts.includes(t)) ?? 'dreamglass';
      // Main draws in design units: 1920 / 1.5 wide at 150 %, 960 at 200 %; the board scales it back to the screen
      const w = small ? 1280 : 1920, h = Math.round((1080 + STRIP) * (small ? 2 / 3 : 1)), s = Number(size) / 100, k = (small ? 2 / 3 : 1) * s;
      const iw = 1920 / s, ih = (1080 + STRIP) / s, file = name + (v ? '-' + v : '') + '.dc.html';
      const main = `<dc-import name="Main" state="${state}" lang="${lang}" size="${size}" theme="${theme}" hint-size="${iw}px,${ih}px"></dc-import>`;
      const body = k === 1 ? main : `<div style="width:${w}px;height:${h}px;overflow:hidden"><div style="width:${iw}px;height:${ih}px;transform:scale(${+k.toFixed(7)});transform-origin:0 0">${main}</div></div>`;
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
      boards[file] = { x, y: line * 1400, w, h, title: file.replace('.dc.html', ''), page };
      x += w + 80;
    }
  });
}
fs.writeFileSync(path.join(__dirname, 'canvas.json'), JSON.stringify({ v: 3, createdOnFiles: { v: 1, at: '2026-12-25T12:00:00Z' }, title: 'RuyaOS Games on a Drive', launch: { view: 'canvas', page: 'storage' }, pages: pages.map(([id, name]) => ({ id, name })), boards }, null, 1) + '\n');
console.log(Object.keys(boards).length + ' boards');
