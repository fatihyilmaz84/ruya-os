// The list of this folder's boards. Writes every <board>.dc.html and canvas.json; a board is one state of Main.dc.html.
//   node make-boards.js
const fs = require('fs');
const path = require('path');

// [file, state, variants]: '' English, tr, 720, tr-720, 150, tr-150, 200, tr-200, and a theme's name
const pages = [
  ['games', '1 Games', [
    ['Games', 'g-many', ' tr 720 tr-720 150 200 tr-200 daylight ember'], ['Games-one', 'g-one', ''], ['Games-long', 'g-long', ' tr'],
    ['Games-empty', 'g-empty', ' tr 200'], ['Games-loading', 'g-loading', ''], ['Games-failed', 'g-failed', ' tr 200']]],
  ['game', '2 A game', [
    ['Game', 's-slots', ' tr 720 tr-720 150 200 tr-200 daylight ember'], ['Game-card', 's-card', '200 tr-200'], ['Game-states', 's-states', ' tr 150 200'],
    ['Game-nopicture', 's-nopic', ' tr'], ['Game-damaged', 's-damaged', ' tr'], ['Game-running', 's-running', ''], ['Game-leftout', 's-leftout', ''],
    ['Game-deleted', 's-deleted', ' tr 720 150 200 daylight'], ['Game-deleted-long', 's-dellong', ' tr tr-200'], ['Game-long', 's-long', ' tr 200'], ['Game-kept', 's-kept', ' tr'], ['Game-working', 's-working', ''], ['Game-restored', 's-restored', ' tr'], ['Game-nospace', 's-nospace', ' tr'],
    ['Block', 'b-block', ' tr 720 150 200 tr-200 daylight'], ['Block-versions', 'b-versions', ''], ['Block-emulator', 'b-emulator', ' tr'], ['Block-large', 'b-large', ' tr'], ['Block-none', 'b-none', '']]],
  ['versions', '3 Older versions', [
    ['Versions', 'v-list', ' tr 720 tr-720 150 200 tr-200 daylight'], ['Versions-down', 'v-down', ' 200'], ['Versions-one', 'v-one', ' tr'], ['Versions-empty', 'v-empty', ' tr'], ['Versions-only', 'v-only', ' tr']]],
  ['sheets', '4 Sheets and confirms', [
    ['Sheet-save', 'h-slot', ' tr 720 150 200 tr-200 daylight'], ['Sheet-state', 'h-state', ''], ['Sheet-damaged', 'h-damaged', ' tr'],
    ['Sheet-version', 'h-version', ' tr 720 150 200 tr-200 daylight'], ['Sheet-kept', 'h-kept', ' tr'], ['Sheet-block', 'h-block', ''], ['Sheet-crash', 'h-toolarge', ' tr'], ['Sheet-lost', 'h-lost', ' tr tr-200'],
    ['Confirm-restore', 'c-restore', ' tr 200 tr-200 daylight'], ['Confirm-game', 'c-game', ' tr'], ['Confirm-block', 'c-block', ' tr 200 tr-200'], ['Confirm-one', 'c-one', ' tr'],
    ['Shell-close', 'k-close', ' tr 720 150 tr-200 daylight'], ['Shell-delete', 'k-delete', ' tr'], ['Shell-delete-lost', 'k-lost', ' tr']]],
  ['picker', '5 SlotPicker', [
    ['Picker-save', 'p-save', ' tr 720 150 200 tr-200 daylight'], ['Picker-save-over', 'p-saveover', ' 200 daylight'], ['Picker-save-first', 'p-savefirst', ' 200 daylight'], ['Picker-delete', 'p-delete', ' tr 200 tr-200 daylight'],
    ['Picker-load', 'p-load', ' tr tr-720 150 200 tr-200 daylight'], ['Picker-load-unfit', 'p-unfit', ' tr 200 daylight'], ['Picker-load-nopicture', 'p-nopic', ' tr 200 daylight'], ['Picker-load-none', 'p-loadnone', ' 200 daylight'], ['Picker-browse', 'p-browse', ' 200 daylight']]],
  ['compare', '6 As the spec says', [['Spec-page', 'x-page', ''], ['Spec-words', 'x-words', ' tr'], ['Spec-undo', 'x-undo', '']]],
];

const STRIP = 190;
for (const f of fs.readdirSync(__dirname)) if (f.endsWith('.dc.html') && f !== 'Main.dc.html') fs.unlinkSync(path.join(__dirname, f));
const boards = { 'Main.dc.html': { x: 0, y: -1700, w: 1920, h: 1080 + STRIP, title: 'Main: every board is this component (state, lang, size, theme)', page: 'games' } };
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
fs.writeFileSync(path.join(__dirname, 'canvas.json'), JSON.stringify({ v: 3, createdOnFiles: { v: 1, at: '2026-12-23T21:00:00Z' }, title: 'RuyaOS Saves', launch: { view: 'canvas', page: 'games' }, pages: pages.map(([id, name]) => ({ id, name })), boards }, null, 1) + '\n');
console.log(Object.keys(boards).length + ' boards');
