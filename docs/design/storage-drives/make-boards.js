// The list of this folder's boards. Writes every <board>.dc.html and canvas.json; a board is one state of Main.dc.html.
//   node make-boards.js
const fs = require('fs');
const path = require('path');

// [file, state, variants]: '' English, tr, 720, tr-720, 150, tr-150, 200, tr-200, and a theme's name
const pages = [
  ['storage', '1 Settings > Storage', [
    ['Storage', 's-used', ' tr 720 200 tr-200'], ['Storage-top', 's-top', ' tr'], ['Disk', 's-disk', ' tr 200'], ['Disk-cant', 's-cant', ' tr 200'],
    ['States', 's-states', ' tr 200'], ['Disk-cut', 's-cut', ' tr 200']]],
  ['setup', '2 Set up a drive', [
    ['Erase', 'e-windows', ' tr 720 200 tr-200'], ['Erase-plain', 'e-plain', ' tr 200'], ['Erase-stick', 'e-stick', ' tr tr-200'], ['Pin', 'e-pin', ' tr 200'], ['Pin-who', 'e-who', ' tr 200'],
    ['Busy', 'e-busy', ' tr 200'], ['Ready', 'e-ready', ' tr 200 tr-200'], ['Refused', 'e-refused', ' tr tr-200'], ['Refused-erased', 'e-erased', ' tr 200']]],
  ['install', '3 Install to', [
    ['Install', 'i-store', ' tr 200 tr-200'], ['Install-one', 'i-one', ''], ['Install-package', 'i-package', ' tr 200'], ['Install-import', 'i-import', ' tr 200 tr-200'], ['Import-one', 'i-imp1', '200 tr-200'], ['Import-full', 'i-impfull', '200 tr-200'], ['Import-known', 'i-impknown', '200 tr-200'], ['Import-room', 'i-improom', '200 tr-200'], ['Import-skipped', 'i-impskip', '200 tr-200'], ['Import-why', 'i-impwhy', '200 tr-200'],
    ['Choose', 'i-choose', ' tr 200'], ['Choose-four', 'i-four', ' tr 200'], ['Room', 'i-room', ' tr 200 tr-200'], ['Room-disk', 'i-disk', ' tr 200 tr-200'], ['Choose-room', 'i-chooseroom', ' tr 200 tr-200'], ['Default-away', 'i-away', ' tr 200'], ['Nowhere', 'i-nowhere', ' tr 200'], ['Choose-none', 'i-none', ' tr 200 tr-200'], ['Default', 'i-default', ' tr 200']]],
  ['menu', '4 A drive’s menu', [['Menu', 'd-menu', ' tr 200'], ['Missing', 'd-missing', ' tr 200 tr-200'], ['Missing-empty', 'd-none', ' tr 200'], ['Different', 'd-different', ' tr 200 tr-200'], ['Damaged', 'd-damaged', ' tr 200 tr-200']]],
  ['away', '5 A game on a missing or full drive', [['Grid-away', 'g-grid', ' tr 200'], ['Page-away', 'g-page', ' tr 200 tr-200'], ['Update-full', 'g-update', ' tr 200 tr-200']]],
  ['stop', '6 Stop using, move', [
    ['Stop', 'x-stop', ' tr 200 tr-200'], ['Stop-drives', 'x-drives', ' tr 200 tr-200'], ['Stop-empty', 'x-empty', ' tr 200'], ['Left', 'x-left', ' tr 200'], ['Stop-room', 'x-room', ' tr 200 tr-200'], ['Leave', 'x-leave', ' tr 200 tr-200'], ['Stop-moving', 'x-run', ' tr 200'], ['Move-game', 'x-move', ' tr 200 tr-200']]],
  ['failing', '7 What an admin is told; a drive that fails', [['New-toast', 'f-new', ' tr 200'], ['Away-toast', 'f-away', ' tr 200'], ['Failing-toast', 'f-note', ' tr 200'], ['Failing', 'f-pane', ' tr 200'], ['Failing-move', 'f-move', ' tr 200 tr-200']]],
  ['before', '8 A drive from before', [['Before', 'o-pane', ' tr 200'], ['Before-choose', 'o-choose', ' tr 200 tr-200'], ['Keep-confirm', 'o-keep', ' tr 200 tr-200']]],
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
fs.writeFileSync(path.join(__dirname, 'canvas.json'), JSON.stringify({ v: 3, createdOnFiles: { v: 1, at: '2026-12-27T12:00:00Z' }, title: 'RuyaOS Storage Drives', launch: { view: 'canvas', page: 'storage' }, pages: pages.map(([id, name]) => ({ id, name })), boards }, null, 1) + '\n');
console.log(Object.keys(boards).length + ' boards');
