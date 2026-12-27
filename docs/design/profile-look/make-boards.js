// The list of this folder's boards. Writes every <board>.dc.html and canvas.json; a board is one state of Main.dc.html.
//   node make-boards.js
const fs = require('fs');
const path = require('path');

// [file, state, title, variants]: '' English, tr, 720, 150, 200, tr-200, daylight and other themes
const pages = [
  ['edit', '1 Edit profile', [
    ['Edit', 'edit', 'Edit my own profile', ' tr 720 daylight'], ['Edit-other', 'edit-other', 'An admin edits somebody else', ' tr'], ['Mine', 'mine', 'The way in: Settings, My profile', ' tr'],
    ['Managed', 'managed', 'The way in for an admin: Manage profiles, Ada', ''], ['Player-name', 'kb-player', 'Typing the player name', ' tr'], ['Name-taken', 'edit-taken', 'The name is in use', ''], ['Edit-big', 'edit', 'Big text', '150 200 tr-200']]],
  ['look', '2 Avatar and colour', [
    ['Look', 'look', 'Looking at the robot, the rocket is still chosen', ' tr 720 daylight'], ['Look-colour', 'look-colour', 'Looking at pink, blue is still chosen', ' tr'], ['Look-other', 'look-other', 'An admin chooses for Ada', ''],
    ['Look-big', 'look', 'Big text', '150 200 tr-200'], ['Look-photo', 'look-usb', 'LATER, not now: the place kept for an own photo', '']]],
  ['new', '3 A new profile', [
    ['Add', 'add', 'Add profile: avatar and colour are already filled in', ' tr 720 daylight'], ['Add-empty', 'add-empty', 'Add profile, just opened', ''], ['Add-look', 'add-look', 'Choosing another avatar', ''],
    ['Add-big', 'add', 'Big text', '150 200 tr-200'], ['Setup', 'setup', 'First setup, step 5', ' tr 720 200'], ['Setup-empty', 'setup-empty', 'First setup, no name yet', '']]],
  ['shows', '4 Where it shows', [
    ['Picker', 'picker', 'The profile picker', ' tr 720 daylight 200'], ['Whos', 'whos', 'Who’s playing, with the guest', ' tr'], ['Home', 'home', 'Top bar with three players, and a toast', ' tr'], ['Toasts', 'toasts', 'Toasts about a person', ''], ['Sizes', 'sizes', 'Every size, and the guest', ' daylight']]],
  ['words', '5 Words', [['Words', 'words', 'Words: Edit profile', ''], ['Words-rest', 'words2', 'Words: the rest', '']]],
];
const suffix = { tr: 'Turkish', 720: '720p', 150: '150 %', 200: '200 %', daylight: 'Daylight' };

for (const f of fs.readdirSync(__dirname)) if (f.endsWith('.dc.html') && f !== 'Main.dc.html') fs.unlinkSync(path.join(__dirname, f));
const boards = { 'Main.dc.html': { x: 0, y: -1600, w: 1920, h: 1080, title: 'Main: every board is this component', page: 'words' } }, notes = {};
for (const [page, , rows] of pages) {
  rows.forEach(([name, state, title, variants], line) => {
    let x = 0;
    for (const v of variants.split(' ')) {
      const parts = v.split('-'), small = parts.includes('720'), ui = parts.find((q) => q === '150' || q === '200') ?? '100', lang = parts.includes('tr') ? 'tr' : 'en', theme = parts.includes('daylight') ? 'daylight' : 'dreamglass';
      const w = small ? 1280 : 1920, h = small ? 720 : 1080, file = name + (v ? '-' + v : '') + '.dc.html';
      const main = `<dc-import name="Main" state="${state}" lang="${lang}" ui="${ui}" theme="${theme}" hint-size="1920px,1080px"></dc-import>`;
      const body = small ? `<div style="width:1280px;height:720px;overflow:hidden"><div style="width:1920px;height:1080px;transform:scale(.6666667);transform-origin:0 0">${main}</div></div>` : main;
      const label = title + (v ? ' (' + parts.map((q) => suffix[q]).join(', ') + ')' : '');
      fs.writeFileSync(path.join(__dirname, file), `<!doctype html>
<html lang="${lang}">
<head>
<meta charset="utf-8">
<title>${label}</title>
<script src="./support.js"></script>
<link rel="stylesheet" href="ds/ruya/components/bundle.css">
</head>
<body>
<x-dc>
<helmet>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@300;400;600;700&amp;display=swap">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Material+Symbols+Rounded:opsz,wght,FILL,GRAD@40,400,0..1,0&amp;display=block">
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
      boards[file] = { x, y: line * 1240, w, h, title: label, page };
      x += w + 80;
    }
  });
}
const note = (id, page, text) => { notes[id] = { x: 0, y: -260, text, kind: 'title1', maxW: 7900, page }; };
note('n-edit', 'edit', 'Edit profile: one page for yourself and for an admin'); note('n-look', 'look', 'Avatar and colour. The avatars are placeholders: the real ones come in the next session');
note('n-new', 'new', 'A new profile starts with a random avatar and colour'); note('n-shows', 'shows', 'Where your look shows'); note('n-words', 'words', 'The words, English and Turkish');
fs.writeFileSync(path.join(__dirname, 'canvas.json'), JSON.stringify({ v: 3, createdOnFiles: { v: 1, at: '2026-12-27T12:00:00Z' }, title: 'RuyaOS Your Profile', launch: { view: 'canvas', page: 'edit' }, pages: pages.map(([id, name]) => ({ id, name })), boards, order: Object.keys(boards), notes, designSystems: [{ title: 'RuyaOS Dreamglass', namespace: 'ruya', artifact: 'https://claude.ai/artifact/MsbD4TaWxCBkvfPtmCwLwc', version: null, copiedAt: '2026-12-27T12:00:00Z' }] }, null, 1) + '\n');
console.log(Object.keys(boards).length + ' boards');
