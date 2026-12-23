// Draws the pictures of the boards: the stand-in for what a game wrote into its slots. Invented scenes, no game's artwork.
//   node make-art.js
const fs = require('fs');
const path = require('path');

const hill = (y, a, k, fill, seed) => {
  let d = `M0 360 L0 ${y}`;
  for (let x = 0; x <= 640; x += 20) d += ` L${x} ${(y + Math.sin((x + seed) / k) * a + Math.sin((x + seed * 3) / (k * 0.37)) * a * 0.35).toFixed(1)}`;
  return `<path d="${d} L640 360Z" fill="${fill}"/>`;
};
const stars = (n, seed) => Array.from({ length: n }, (_, i) => `<circle cx="${(i * 97 + seed * 31) % 640}" cy="${(i * 53 + seed * 17) % 170}" r="${1 + (i % 3) * 0.6}" fill="#fff" opacity="${0.35 + (i % 4) * 0.15}"/>`).join('');
const scenes = {
  lighthouse: ['#1b2350', '#e58a5b', stars(26, 3) + '<circle cx="500" cy="250" r="60" fill="#ffd59a" opacity=".9"/><path d="M196 120 L640 40 L640 130Z" fill="#fff3c4" opacity=".28"/>'
    + hill(262, 10, 70, '#28305f', 40) + '<path d="M168 290 L180 130 L212 130 L224 290Z" fill="#f3ead8"/><path d="M174 210 L218 210 L221 245 L171 245Z" fill="#c8493f"/><rect x="176" y="106" width="40" height="26" fill="#ffe9a8"/><path d="M170 106 L196 84 L222 106Z" fill="#8a2f35"/>' + hill(292, 14, 50, '#141a3a', 10)],
  harbour: ['#0f3a4a', '#6fc3b4', '<rect x="60" y="120" width="90" height="140" fill="#1d4f5a"/><rect x="170" y="90" width="70" height="170" fill="#255f69"/><rect x="430" y="110" width="120" height="150" fill="#1d4f5a"/>'
    + [80, 110, 190, 210, 450, 490, 520].map((x, i) => `<rect x="${x}" y="${140 + (i % 3) * 28}" width="12" height="16" fill="#ffd98a"/>`).join('') + '<rect y="256" width="640" height="104" fill="#0b2a38"/><path d="M270 262 L410 262 L388 296 L292 296Z" fill="#c8693f"/><path d="M338 150 L338 256 L400 256Z" fill="#f0e6d0"/><path d="M330 168 L330 256 L288 256Z" fill="#d9cdb2"/>'],
  bridge: ['#3b2a5a', '#d98aa0', '<circle cx="330" cy="150" r="48" fill="#ffe3d0"/>' + hill(230, 26, 90, '#4b3566', 60)
    + '<path d="M0 238 L640 218 L640 232 L0 252Z" fill="#1d1430"/><path d="M90 238 Q200 330 310 232 M330 232 Q440 320 560 224" stroke="#1d1430" stroke-width="8" fill="none"/><rect x="80" y="150" width="14" height="210" fill="#1d1430"/><rect x="314" y="140" width="14" height="220" fill="#1d1430"/><rect x="552" y="130" width="14" height="230" fill="#1d1430"/>'],
  cave: ['#0a1420', '#1f4a5c', '<path d="M0 0 L640 0 L640 60 L560 130 L520 50 L440 110 L380 40 L300 90 L220 30 L160 120 L90 50 L0 140Z" fill="#060c14"/><rect x="270" y="130" width="100" height="150" rx="50" fill="#0c0a18"/><rect x="282" y="142" width="76" height="138" rx="38" fill="#b0452e"/><circle cx="344" cy="216" r="5" fill="#ffd98a"/><circle cx="220" cy="200" r="16" fill="#ffb050"/><circle cx="420" cy="200" r="16" fill="#ffb050"/>' + hill(290, 8, 40, '#060c14', 20)],
  mill: ['#5a7a3a', '#f0d98a', hill(236, 16, 80, '#7f9a44', 90) + '<path d="M300 280 L316 150 L364 150 L380 280Z" fill="#efe4cc"/><path d="M308 150 L340 120 L372 150Z" fill="#8a4a35"/><path d="M340 150 L250 90 M340 150 L430 210 M340 150 L400 60 M340 150 L280 240" stroke="#5a3a28" stroke-width="12"/>' + hill(282, 12, 60, '#4c6a2e', 15)],
  room: ['#2a1a30', '#5a2f4a', '<rect x="70" y="70" width="500" height="230" fill="#3a2440"/><rect x="120" y="100" width="90" height="120" fill="#d9a35a" opacity=".85"/><rect x="430" y="100" width="90" height="120" fill="#d9a35a" opacity=".85"/><rect x="250" y="196" width="140" height="90" rx="8" fill="#8a5a2f"/><rect x="250" y="220" width="140" height="10" fill="#e8c26a"/><rect x="310" y="212" width="20" height="28" fill="#e8c26a"/><rect y="286" width="640" height="74" fill="#1c1020"/>'],
  race: ['#2c5a9a', '#9ad0f0', hill(210, 18, 100, '#4a8a5a', 30) + '<path d="M250 210 L390 210 L620 360 L20 360Z" fill="#3a3f4a"/><path d="M316 210 L324 210 L336 360 L304 360Z" fill="#f0f0f0" opacity=".8"/><rect x="180" y="110" width="280" height="34" fill="#d9483a"/><rect x="180" y="110" width="12" height="130" fill="#e8e8e8"/><rect x="448" y="110" width="12" height="130" fill="#e8e8e8"/><rect x="250" y="290" width="70" height="36" rx="12" fill="#ffd24a"/>'],
  snow: ['#4a6a9a', '#dfeaf6', '<path d="M60 280 L230 80 L380 280Z" fill="#8fa9c9"/><path d="M230 80 L188 130 L222 144 L246 126 L272 138Z" fill="#fff"/><path d="M300 290 L450 120 L620 290Z" fill="#7b97bd"/><path d="M450 120 L412 163 L444 174 L470 160 L492 170Z" fill="#fff"/>' + hill(270, 10, 70, '#f3f7fc', 25)],
};
for (const [name, [top, bottom, body]] of Object.entries(scenes)) {
  fs.writeFileSync(path.join(__dirname, 'art', name + '.svg'), `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 360" preserveAspectRatio="xMidYMid slice"><defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="${top}"/><stop offset="1" stop-color="${bottom}"/></linearGradient></defs><rect width="640" height="360" fill="url(#g)"/>${body}</svg>\n`);
}
