// The list of this folder's boards. Writes every <board>.dc.html and canvas.json; a board is one state of Main.dc.html.
//   node make-boards.js
const fs = require('fs');
const path = require('path');

// [file, state, variants]: '' English at 100 %, tr, 125, 150, 200, 720 (a 1280 x 720 screen), edge (the largest screen edge, 10 %), 43 (a 4:3 screen)
const pages = [
  ['buttons', '1 Buttons and sticks', [
    ['Buttons', 'b-top', ' tr-125 150 tr-150 200 tr-200 tr-720-200'], ['Buttons-other', 'b-other', 'tr-150 200 tr-200'], ['Buttons-layout', 'b-layout', 'tr-150 200 tr-200'],
    ['Buttons-low', 'b-low', 'tr-150 200 tr-200'], ['Buttons-edge', 'b-top', 'tr-edge-150 tr-edge-200'], ['Buttons-edge-note', 'b-note', 'tr-edge-200']]],
  ['remap', '2 Remap buttons', [['Remap', 'r-top', '150 tr-150 200 tr-200'], ['Remap-low', 'r-low', '150 tr-150 200 tr-200']]],
  ['stick', '3 A stick', [
    ['Stick', 's-inner', ' tr-125 150 tr-150 200 tr-200 tr-720-200'], ['Stick-anti', 's-anti', '200 tr-200'], ['Stick-curve', 's-curve', 'tr-150 200 tr-200'], ['Stick-invert', 's-invert', '200 tr-200'],
    ['Stick-none', 's-none', 'tr-150 200 tr-200'], ['Stick-edge', 's-inner', 'tr-edge-200'], ['Stick-narrow', 's-inner', 'tr-43-200']]],
  ['pad', '4 A controller’s page', [['Pad', 'c-top', '150 tr-150 200 tr-200'], ['Pad-layout', 'c-layout', '200 tr-200'], ['Pad-low', 'c-low', 'tr-150 200 tr-200']]],
];
const STRIP = 130;
for (const f of fs.readdirSync(__dirname)) if (f.endsWith('.dc.html') && f !== 'Main.dc.html') fs.unlinkSync(path.join(__dirname, f));
const boards = { 'Main.dc.html': { x: 0, y: -1700, w: 1920, h: 1080 + STRIP, title: 'Main: every board is this component (state, lang, size, edge, wide)', page: pages[0][0] } };
for (const [page, , rows] of pages) {
  rows.forEach(([name, state, variants], line) => {
    let x = 0;
    for (const v of variants.split(' ')) {
      const parts = v.split('-'), small = parts.includes('720');
      const size = parts.find((q) => ['125', '150', '200'].includes(q)) ?? '100', lang = parts.includes('tr') ? 'tr' : 'en';
      const edge = parts.includes('edge') ? 10 : 5, wide = parts.includes('43') ? 1440 : 1920;
      // Main draws in design units: 1920 / 1.5 wide at 150 %, 960 at 200 %; the board scales it back to the screen
      const w = Math.round(wide * (small ? 2 / 3 : 1)), h = Math.round((1080 + STRIP) * (small ? 2 / 3 : 1)), s = Number(size) / 100, k = (small ? 2 / 3 : 1) * s;
      const iw = wide / s, ih = (1080 + STRIP) / s, file = name + (v ? '-' + v : '') + '.dc.html';
      const main = `<dc-import name="Main" state="${state}" lang="${lang}" size="${size}" edge="${edge}" wide="${wide}" hint-size="${iw}px,${ih}px"></dc-import>`;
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
fs.writeFileSync(path.join(__dirname, 'canvas.json'), JSON.stringify({ v: 3, createdOnFiles: { v: 1, at: '2026-12-30T12:00:00Z' }, title: "RuyaOS Controls at Large Text", launch: { view: 'canvas', page: pages[0][0] }, pages: pages.map(([id, name]) => ({ id, name })), boards }, null, 1) + '\n');
console.log(Object.keys(boards).length + ' boards');
