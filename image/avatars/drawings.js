// The avatars of RuyaOS (RUY-2354, RUY-2359): every shape is written by hand here; nothing is traced, copied
// or downloaded. Licence: CC BY-SA 4.0 (LICENSE.md). `node image/avatars/make.js` writes svg/ and the PNGs.
// Every drawing uses a 200 x 200 square that IS the disc (centre 100,100, radius 100); the disc itself is not
// drawn. Only paths, circles, ellipses and groups, so that a simple SVG renderer can draw them.
// drawSet(id, true) gives the same picture as a map for measuring: main shape white, everything else black.
let map = false;
const paint = (c, main) => map ? (main ? '#fff' : '#000') : c;
const op = o => (map || o === undefined || o === 1 ? '' : ` opacity="${o}"`);
const P = (d, c, main, o) => `<path d="${d}" fill="${paint(c, main)}" fill-rule="evenodd"${op(o)}/>`;
const L = (d, c, w, main, o) => `<path d="${d}" fill="none" stroke="${paint(c, main)}" stroke-width="${w}" stroke-linecap="round" stroke-linejoin="round"${op(o)}/>`;
const C = (x, y, r, c, main, o) => `<circle cx="${x}" cy="${y}" r="${r}" fill="${paint(c, main)}"${op(o)}/>`;
const E = (x, y, rx, ry, c, main, o) => `<ellipse cx="${x}" cy="${y}" rx="${rx}" ry="${ry}" fill="${paint(c, main)}"${op(o)}/>`;
const G = (t, ...s) => `<g transform="${t}">${s.join('')}</g>`;
const flip = s => G('matrix(-1 0 0 1 200 0)', s);
const both = s => s + flip(s);
// a circle / rounded box as a sub-path, for holes
const hc = (x, y, r, ry = r) => `M${x - r} ${y}a${r} ${ry} 0 1 0 ${2 * r} 0a${r} ${ry} 0 1 0 ${-2 * r} 0Z`;
const hr = (x, y, w, h, r) => `M${x + r} ${y}h${w - 2 * r}a${r} ${r} 0 0 1 ${r} ${r}v${h - 2 * r}a${r} ${r} 0 0 1 ${-r} ${r}h${-(w - 2 * r)}a${r} ${r} 0 0 1 ${-r} ${-r}v${-(h - 2 * r)}a${r} ${r} 0 0 1 ${r} ${-r}Z`;

// the ink of eyes and lines
const D = '#2a2342';

// ====================================================================================================
// THE SET (owner, 2026-12-29: style "Friendly shapes").
// Licence of the pictures: CC BY-SA 4.0 (owner's decision).
// Rules, so that a new picture fits by itself:
//  - A part that touches the disc is either light (LIGHT, at least 3:1 on all ten colours) or it is a deep colour with
//    a light edge of EDGE units (edged, bust, ground, sea). Deep colours without an edge only lie on light parts.
//  - One eye (eye, radius 8, light from the top left), one nose line and mouth (mouth), one shade side: right and below.
//  - Lines are 5 (detail on a face), 8 (thin parts) or 12 (arms and stems), always with round ends.
//  - The picture keeps about 14 units from the disc's edge, or ends exactly on it (bust, ground, sea).
//  - The number dot covers a circle of 58 around 166,166: nothing that names the picture is only there.
// ====================================================================================================
const EDGE = 5;
const LIGHT = { white: '#ffffff', cream: '#fff4e0', peach: '#ffc194', butter: '#ffd969', sand: '#f3d3a6', sky: '#bfe2ff', grey: '#dfe7f5',
  mint: '#c3f0d8', leaf: '#93dfb1', lime: '#cdeb9c', lilac: '#d9ccff', pink: '#ffc0cb', aqua: '#a9e8e4', steel: '#c2d2ec' };
const DEEP = { ink: D, orange: '#ee8549', coral: '#f0684f', gold: '#f0a92e', blue: '#4f95e0', teal: '#2f9c95', green: '#2f8f63', forest: '#1f6b57',
  violet: '#8467d6', rose: '#e8607a', brown: '#96603f', grey: '#a3b2d3' };
const K = LIGHT, X = DEEP;
const rimY = x => +(100 + Math.sqrt(1e4 - (x - 100) ** 2)).toFixed(2), rimX = y => +(100 - Math.sqrt(1e4 - (y - 100) ** 2)).toFixed(2);
const edged = (d, c, main, e = EDGE) => `<path d="${d}" fill="${paint(K.cream)}" stroke="${paint(K.cream)}" stroke-width="${2 * e}" stroke-linejoin="round"/>` + P(d, c, main);
const line2 = (d, c, w, main) => L(d, K.cream, w + 2 * EDGE) + L(d, c, w, main);
const eye2 = (x, y, r = 8) => C(x, y, r, X.ink) + C(x - r * .33, y - r * .36, r * .36, K.white);
const eyes = (dx, y) => eye2(100 - dx, y) + eye2(100 + dx, y);
const nose = (x, y, c = X.ink) => P(`M${x - 8} ${y - 5}H${x + 8}C${x + 12} ${y - 5} ${x + 12} ${y - 1} ${x + 9} ${y + 2}L${x + 3} ${y + 7}C${x + 1} ${y + 9} ${x - 1} ${y + 9} ${x - 3} ${y + 7}L${x - 9} ${y + 2}C${x - 12} ${y - 1} ${x - 12} ${y - 5} ${x - 8} ${y - 5}Z`, c);
const mouth = (x, y) => L(`M${x} ${y}C${x} ${y + 9} ${x - 12} ${y + 10} ${x - 15} ${y + 4}M${x} ${y}C${x} ${y + 9} ${x + 12} ${y + 10} ${x + 15} ${y + 4}`, X.ink, 5);
const cheek = (x, y) => E(x, y, 9, 6, '#ff9fae');
// shoulders that end on the disc: half width w at the disc, top at y; a deep colour gets the light edge
const bust1 = (w, y, c, main) => P(`M${100 - w} ${rimY(100 - w)}C${100 - w} ${y + 22} ${100 - w * .62} ${y} 100 ${y}C${100 + w * .62} ${y} ${100 + w} ${y + 22} ${100 + w} ${rimY(100 + w)}A100 100 0 0 1 ${100 - w} ${rimY(100 - w)}Z`, c, main);
const bust = (w, y, c, deep) => (deep ? bust1(w + EDGE, y - EDGE, K.cream) : '') + bust1(w, y, c);
const ground1 = (y, b, c) => P(`M${rimX(y)} ${y}C60 ${y - b} 140 ${y - b} ${200 - rimX(y)} ${y}A100 100 0 0 1 ${rimX(y)} ${y}Z`, c);
const ground = (y, b, c, deep) => (deep ? ground1(y - EDGE, b, K.cream) : '') + ground1(y, b, c);
const sea1 = (y, c) => { const x = rimX(y), w = (200 - 2 * x) / 4, h = v => `c${(w * .33).toFixed(2)} ${v} ${(w * .67).toFixed(2)} ${v} ${w.toFixed(2)} 0`; return P(`M${x} ${y}${h(-10)}${h(10)}${h(-10)}${h(10)}A100 100 0 0 1 ${x} ${y}Z`, c); };
const sea = y => sea1(y - 7, K.white) + sea1(y, X.blue);
const ring = (n, f, x = 100, y = 100) => Array.from({ length: n }, (_, k) => G(`rotate(${k * 360 / n} ${x} ${y})`, f)).join('');
// the part of an ellipse between two upright lines, for stripes that end on the outline
const band = (cx, cy, rx, ry, a, b, c, main) => { const h = v => +(ry * Math.sqrt(1 - (v / rx) ** 2)).toFixed(2); return P(`M${cx + a} ${cy - h(a)}A${rx} ${ry} 0 0 1 ${cx + b} ${cy - h(b)}V${cy + h(b)}A${rx} ${ry} 0 0 1 ${cx + a} ${cy + h(a)}Z`, c, main); };
const pine = (x, y, s) => G(`translate(${x} ${y}) scale(${s})`, P('M0 -24L15 4H7L18 22H-18L-7 4H-15Z', X.forest));

const FUR = '#f1d6b8';
const set = {
  // ---- animals ----
  fox: () => bust(56, 132, X.orange, true) + bust1(29, 142, K.cream) +
    both(P('M44 90L41 32C41 23 49 20 55 24L95 55Z', K.peach, true) + P('M55 68L54 42L77 57Z', X.ink)) +
    P('M38 84C38 60 67 47 100 47C133 47 162 60 162 84C162 114 126 146 100 150C74 146 38 114 38 84Z', K.peach, true) +
    both(P('M39 92C60 84 82 94 91 114C96 126 99 136 100 150C74 146 43 120 39 92Z', K.cream)) + eyes(27, 86) + nose(100, 140),
  cat: () => L('M140 172C172 168 176 138 163 124C156 116 158 106 167 103', K.grey, 14) +
    bust1(50, 116, K.grey, true) + bust1(21, 142, K.white) +
    both(P('M47 78L45 31C45 22 53 19 59 24L93 50Z', K.grey, true) + P('M58 60L57 42L75 54Z', '#ff9fae')) +
    P('M43 82C43 58 70 45 100 45C130 45 157 58 157 82C157 111 132 126 100 126C68 126 43 111 43 82Z', K.grey, true) +
    L('M88 55L91 64M100 54V67M112 55L109 64', X.grey, 7) + both(P('M52 73L68 78L51 82ZM52 90L67 91L56 98Z', X.grey)) +
    eyes(27, 84) + nose(100, 99, X.rose) + mouth(100, 106) + P('M66 128C84 137 116 137 134 128L136 138C118 147 82 147 64 138Z', X.teal) + P('M80 143H120L100 170Z', X.teal),
  dog: () => bust(52, 126, K.sand) + bust1(26, 144, K.white) +
    P('M100 38C134 38 152 58 152 88C152 122 130 142 100 142C70 142 48 122 48 88C48 58 66 38 100 38Z', K.sand, true) +
    P('M126 50C140 52 147 66 147 84C147 100 138 106 127 105C113 104 105 92 105 77C105 60 114 49 126 50Z', X.brown) +
    both(edged('M62 46C40 40 22 62 23 96C24 122 38 132 48 122C58 110 56 78 66 56Z', X.brown)) +
    P('M100 90C122 90 134 102 134 116C134 132 120 140 100 140C80 140 66 132 66 116C66 102 78 90 100 90Z', K.white) +
    eye2(76, 80) + C(126, 80, 11, K.white) + eye2(126, 80) + G('translate(100 103) scale(1.250) translate(-100 -103)', nose(100, 102)) + mouth(100, 112) + P('M92 123H108V131C108 141 92 141 92 131Z', X.rose),
  rabbit: () => bust(46, 134, K.cream) + bust1(22, 146, FUR) +
    both(P('M92 74C74 78 60 62 58 38C57 20 66 10 76 15C92 24 100 50 98 72Z', K.cream, true) + P('M87 62C76 60 69 50 68 36C68 28 72 26 76 30C84 38 88 50 87 62Z', '#ff9fae')) +
    P('M100 62C130 62 150 78 150 102C150 126 128 140 100 140C72 140 50 126 50 102C50 78 70 62 100 62Z', K.cream, true) +
    eyes(27, 98) + both(cheek(64, 116)) + nose(100, 113, X.rose) + mouth(100, 120),
  elephant: () => both(P('M72 50C48 22 12 42 12 88C12 116 28 134 46 130C58 127 64 116 72 108Z', K.steel) + P('M62 62C46 46 26 58 26 88C26 108 36 119 46 116C54 113 58 106 62 100Z', '#ff9fae')) +
    P('M100 32C132 32 146 54 146 84C146 112 130 130 100 130C70 130 54 112 54 84C54 54 68 32 100 32Z', K.steel, true) +
    both(P('M70 118C67 136 70 150 80 156C87 146 87 130 84 118Z', K.white)) +
    L('M100 104V146C100 176 64 180 56 158', K.steel, 30, true) + L('M89 120C95 125 105 125 111 120M89 137C95 142 105 142 111 137M84 50C94 45 106 45 116 50', X.grey, 5) + eyes(26, 82) + both(cheek(66, 100)),
  giraffe: () => both(line2('M88 44L82 24', X.brown, 8)) + both(edged(hc(81, 21, 7), X.brown)) +
    P(`M78 96C78 140 66 168 56 ${rimY(56)}A100 100 0 0 0 144 ${rimY(144)}C134 168 122 140 122 96Z`, K.butter, true) +
    P('M80 128L98 124L96 146L79 148ZM106 132L123 130L125 150L108 154ZM74 158L94 156L96 178L68 180ZM106 164L128 160L134 178L108 184Z', X.brown) +
    both(P('M72 58C58 40 36 42 24 50C32 70 52 78 74 74Z', K.butter) + P('M64 60C54 52 44 50 36 53C42 64 52 68 66 68Z', '#ff9fae')) +
    P('M100 34C122 34 134 46 134 62C134 80 126 90 124 106C122 128 78 128 76 106C74 90 66 80 66 62C66 46 78 34 100 34Z', K.butter, true) +
    P('M90 35C97 34 103 34 110 35L108 52C104 58 96 58 92 52Z', X.brown) + E(100, 108, 29, 20, K.cream) + E(90, 102, 3.500, 4.500, X.brown) + E(110, 102, 3.500, 4.500, X.brown) + L('M88 114C94 120 106 120 112 114', X.ink, 5) + eyes(21, 70),
  whale: () => G('translate(6 9) scale(.94)',
    L('M82 54C82 38 70 32 58 38M82 54C82 38 94 32 106 38', K.white, 10),
    P('M20 116C20 82 50 62 86 62C122 62 126 98 144 98C153 98 157 90 157 80C143 79 133 69 132 55C146 53 157 59 162 69C166 58 174 52 184 54C186 69 180 79 169 81C172 128 146 164 98 164H82C44 164 20 146 20 116Z', K.sky, true),
    P('M21 124C46 134 84 134 112 116C116 140 104 156 88 164H82C48 164 23 149 21 124Z', K.cream), L('M44 141C58 146 76 146 92 140', '#d9c7a6', 5),
    eye2(60, 103, 8.500), cheek(43, 119), P('M110 112C130 114 140 128 138 146C120 146 106 134 110 112Z', X.blue)) + sea(156),
  octopus: () => both(L('M62 104C48 118 28 114 24 96', K.pink, 17) + L('M66 118C62 148 38 154 28 136', K.pink, 17) + L('M80 124C80 160 58 172 44 160', K.pink, 17) + L('M93 126C94 164 88 180 72 182', K.pink, 17)) +
    P('M46 84C46 48 70 24 100 24C130 24 154 48 154 84C154 106 146 126 134 134H66C54 126 46 106 46 84Z', K.pink, true) +
    E(74, 46, 9, 7, K.white) + C(126, 48, 7, X.rose) + C(138, 64, 5, X.rose) + C(112, 38, 4, X.rose) + eyes(24, 86) + both(cheek(60, 102)) + L('M88 102C93 110 107 110 112 102', X.ink, 5),
  turtle: () => ground(166, 6, K.cream) + P('M60 128H88V160C88 166 84 168 80 168H66C62 168 60 166 60 160ZM128 128H156V160C156 166 152 168 148 168H134C130 168 128 166 128 160Z', K.lime) +
    P('M66 136C46 136 20 126 20 100C20 82 32 72 46 72C62 72 70 84 72 98L86 112Z', K.lime, true) + P('M160 128C172 128 180 134 184 142C172 146 162 144 154 138Z', K.lime) +
    edged('M56 132C54 84 78 48 114 48C150 48 172 84 170 132C170 137 168 140 163 140H63C58 140 56 137 56 132Z', X.green) +
    P('M100 74H126L138 96L126 118H100L88 96Z', K.leaf) + P('M96 54C102 51 108 50 114 50C120 50 125 51 130 53L124 64H102ZM80 70L92 78L79 100L62 102C65 90 71 78 80 70ZM148 70L135 78L148 100L165 102C162 90 156 78 148 70ZM64 114L80 111L90 128H62ZM163 114L147 111L137 128H165Z', K.leaf) +
    eye2(42, 94) + L('M28 111C34 117 42 118 48 115', X.ink, 5),
  bee: () => G('rotate(-8 100 110)', P('M154 104L182 116L154 128Z', K.cream), L('M66 84C62 66 52 58 40 58M80 78C80 60 74 50 62 46', K.cream, 7), C(38, 58, 7, K.cream), C(60, 45, 7, K.cream),
    edged(hc(102, 116, 60, 42), K.butter, true), band(102, 116, 60, 42, -8, 9, X.ink), band(102, 116, 60, 42, 24, 40, X.ink),
    G('rotate(14 104 78)', E(104, 48, 21, 34, K.white), E(104, 50, 11, 22, K.sky)), G('rotate(50 118 80)', E(118, 50, 18, 32, K.white), E(118, 52, 9, 20, K.sky)),
    eye2(66, 108), cheek(80, 122), L('M50 122C53 130 60 133 67 130', X.ink, 5)),
  butterfly: () => L('M97 62C94 42 82 32 68 34M103 62C106 42 118 32 132 34', K.cream, 7) + C(66, 35, 7, K.cream) + C(134, 35, 7, K.cream) +
    both(P('M98 108C78 98 34 122 40 150C46 176 88 174 98 126Z', K.butter) + P('M88 122C72 122 52 136 56 150C62 162 82 152 88 122Z', X.orange) +
      P('M98 104C96 74 66 46 38 50C14 54 14 92 32 108C50 122 86 118 98 104Z', K.lilac, true) + P('M84 96C80 78 60 62 42 66C28 70 32 90 42 98C54 106 74 104 84 96Z', X.violet) + C(48, 80, 8, K.white)) +
    edged(hr(94, 62, 12, 94, 6), X.ink, false, 4),
  squirrel: () => ground(168, 4, K.lime) +
    edged('M108 166C146 178 180 156 175 120C172 100 158 94 164 74C170 50 150 32 130 40C108 50 106 78 116 98C126 122 122 144 104 154Z', X.brown) +
    L('M136 152C154 146 159 130 154 117C147 101 133 92 137 70C138 64 141 60 145 58', X.orange, 11) +
    P('M88 92C116 96 130 128 124 172H76C68 160 74 150 82 146C68 134 68 108 78 96Z', K.sand, true) +
    P('M82 62C80 44 88 30 100 24C110 34 112 52 106 68ZM54 60C52 46 56 34 64 28C74 34 80 46 80 58Z', K.sand, true) + P('M92 56C92 48 95 42 99 38C103 45 103 53 101 60Z', X.brown) +
    P('M36 84C38 62 58 48 80 48C102 48 116 62 114 82C112 104 94 112 74 111C54 111 34 102 36 84Z', K.sand, true) + P('M37 84C46 76 66 84 69 98C70 105 68 109 64 110.500C48 108 35 100 37 84Z', K.white) +
    eye2(72, 78) + E(49, 87, 7, 5.500, X.ink) + cheek(88, 94) +
    edged('M22 139H60C60 154 52 163 41 168C30 163 22 154 22 139Z', X.gold, false, 4) + edged('M19 139C19 129 28 124 37 124V117H45V124C54 124 63 129 63 139Z', X.brown, false, 4),
  // ---- nature ----
  mountain: () => C(150, 52, 20, K.butter) + P(`M96 176L140 92C143 87 149 87 152 92L190 143.590A100 100 0 0 1 150 186.600Z`, '#d3dcf7') +
    P('M140 92C143 87 149 87 152 92L165 109L156 116L147 108L137 116L130 112Z', K.white) +
    P('M10 143.590L74 44C78 38 86 38 90 44L158 158L150 186.600A100 100 0 0 1 10 143.590Z', '#dfe6fb', true) + P('M82 39.500C85 39.500 88 41 90 44L158 158L150 186.600L112 199C118 150 96 110 82 39.500Z', '#b8c8ec') +
    P('M74 44C78 38 86 38 90 44L114 84L101 94L88 82L75 96L62 84L50 81Z', K.white) + ground(152, -6, K.leaf) + pine(44, 134, 1.05) + pine(68, 144, .85),
  cactus: () => L('M66 78V94C66 108 76 112 92 112', K.leaf, 24, true) + L('M134 62V78C134 92 124 96 108 96', K.leaf, 24, true) +
    P('M76 152V56C76 40 86 30 100 30C114 30 124 40 124 56V152Z', K.leaf, true) + L('M92 54V76M92 92V104M108 60V84M108 110V128M92 120V132M66 80V88M134 64V72', X.green, 5) +
    ring(5, E(100, 19, 7, 8, K.pink), 100, 30) + C(100, 30, 6, X.gold) +
    edged('M66 150H134L127 180C126 184 124 186 120 186H80C76 186 74 184 73 180Z', X.coral) + edged(hr(58, 134, 84, 18, 6), X.coral),
  tulip: () => P(`M94 98 V${rimY(94)}A100 100 0 0 0 106 ${rimY(106)}V98Z`, K.leaf) + P('M100 184C98 150 76 122 42 116C40 150 62 180 100 188Z', K.leaf) + P('M100 184C102 158 122 136 152 130C152 160 132 182 100 188Z', K.leaf) + L('M58 132C74 142 88 158 96 176M140 142C126 150 112 162 104 176', X.green, 5) +
    P('M54 40C54 34 60 32 65 36L82 50L95 24C97 20 103 20 105 24L118 50L135 36C140 32 146 34 146 40C152 78 136 108 100 108C64 108 48 78 54 40Z', K.pink, true) + P('M100 34C118 56 122 84 100 107C78 84 82 56 100 34Z', X.coral),
  sunflower: () => P(`M94 110 V${rimY(94)}A100 100 0 0 0 106 ${rimY(106)}V110Z`, K.leaf) + P('M98 176C82 146 54 144 34 152C44 176 70 186 98 180Z', K.leaf) + P('M100 172C112 150 132 146 150 152C142 172 122 180 100 178Z', K.leaf) +
    ring(12, P('M100 88C84 70 84 40 100 18C116 40 116 70 100 88Z', K.butter, true), 100, 82) + ring(12, P('M100 60C95 52 95 44 100 36C105 44 105 52 100 60Z', X.gold), 100, 82) + C(100, 82, 34, X.brown) +
    ring(8, C(100, 60, 4, K.sand), 100, 82) + ring(5, C(100, 72, 4, K.sand), 100, 82),
  tree: () => ground(164, 10, K.lime) + edged('M88 112H112C112 140 114 156 122 170H78C86 156 88 140 88 112Z', X.brown) +
    P('M66 126C38 128 20 108 28 86C20 60 42 40 64 46C74 18 118 14 132 42C160 38 182 62 172 86C182 108 160 130 134 126C118 140 82 140 66 126Z', K.leaf, true) +
    P('M44 88C40 68 54 56 70 60C78 36 108 32 120 48C104 46 92 54 86 72C68 68 52 74 44 88Z', K.lime) +
    [[62, 92], [104, 76], [138, 74], [92, 98], [126, 96]].map(([x, y]) => C(x, y, 9, X.coral)).join(''),
  cloud: () => ring(8, L('M80 28V20', K.butter, 9), 80, 70) + C(80, 70, 33, K.butter) + P('M56 138C34 138 22 124 24 108C26 92 40 84 54 86C60 62 104 50 122 80C146 70 172 84 170 110C170 128 158 138 142 138Z', K.white, true) +
    P('M170 110C170 128 158 138 142 138H56C42 138 32 132 27 123C70 130 130 128 152 82C164 87 171 97 170 110Z', K.sky) + L('M62 154L56 170M98 154L92 170M134 154L128 170', K.sky, 11),
  planet: () => G('rotate(-18 100 100)', L('M100 74C52 74 12 86 12 100', K.butter, 12), L('M100 74C148 74 188 86 188 100', K.butter, 12), edged(hc(100, 100, 53), K.aqua, true),
    P('M52.500 76.500C80 84 122 82 147.500 76.500C145 71 141.500 66 137.500 62.500C116 70 84 70 62.500 62.500C58 67 55 71.500 52.500 76.500Z', X.teal), P('M62 137C84 131 118 131 138 137C143 132 147 126 149.500 119C128 124 72 124 50.500 119C53 126 57 132 62 137Z', X.teal),
    L('M12 100C12 114 52 126 100 126C148 126 188 114 188 100', K.butter, 12)) + C(42, 42, 5, K.white) + C(160, 34, 4, K.white) + C(74, 24, 3.500, K.white),
  wave: () => C(52, 50, 17, K.butter) +
    P('M9.250 142C40 152 74 150 88 132C102 114 98 92 78 92C66 92 58 98 52 108C44 62 82 32 124 36C164 40 186 84 189.600 144.400A100 100 0 0 1 9.250 142Z', X.blue) +
    P('M9.250 142C40 152 74 150 88 132C102 114 98 92 78 92C66 92 58 98 52 108C44 62 82 32 124 36C164 40 186 84 189.600 144.400A100 100 0 0 1 180 160C180 118 160 78 126 74C146 92 142 142 100 164C70 178 40 172 22.200 162.850A100 100 0 0 1 9.250 142Z', K.sky, true) +
    P('M52 108C44 62 82 32 124 36C164 40 186 84 189.600 144.400C178 100 156 62 122 56C98 52 82 64 78 76C70 72 58 86 52 108Z', K.white) + C(38, 104, 6, K.white) + C(30, 84, 4.500, K.white) + L('M126 112C126 134 112 150 88 160M150 108C158 126 158 146 152 164', K.sky, 7),
  snowflake: () => ring(6, L('M100 100V20M100 48L80 32M100 48L120 32M100 70L84 58M100 70L116 58', K.white, 11, true)) + P('M100 78L119 89V111L100 122L81 111V89Z', K.sky) + C(100, 100, 8, X.blue),
  // ---- things ----
  robot: () => L('M100 30V50', K.cream, 9) + edged(hc(100, 25, 10), X.coral) + P(hr(84, 128, 32, 24, 3), K.cream) + bust(58, 146, K.mint) + L('M86 170H114', X.teal, 8) +
    both(edged(hc(37, 90, 13), X.coral)) +
    P('M54 44H146C156 44 163 51 164 61L160 124C159 133 153 139 144 139H56C47 139 41 133 40 124L36 61C37 51 44 44 54 44Z', K.mint, true) + P('M146 44C156 44 163 51 164 61L160 124C159 133 153 139 144 139H132C142 136 146 130 147 122L151 60C151 52 149 47 146 44Z', '#8fd6b4') +
    C(72, 80, 19, K.white) + C(124, 80, 19, K.white) + eye2(72, 80, 10) + eye2(124, 80, 10) + P(hr(66, 110, 16, 14, 4) + hr(90, 110, 16, 14, 4) + hr(114, 110, 16, 14, 4), X.ink),
  rocket: () => G('translate(0 9) rotate(14 100 100) scale(.94)', edged('M84 138H116C120 156 110 166 100 180C90 166 80 156 84 138Z', X.gold), both(edged('M68 92C44 104 36 122 40 148L76 134Z', X.coral)),
    P('M100 10C130 36 136 76 132 110L126 142H74L68 110C64 76 70 36 100 10Z', K.cream, true), P('M100 19C112 31 119 43 123 56H77C81 43 88 31 100 19Z', X.coral), P('M73 122H127L124 137H76Z', X.grey),
    C(100, 86, 20, X.ink), C(100, 86, 13, K.sky), L('M92 84A9 9 0 0 1 99 77', K.white, 5)) +
    P('M31.700 173C26 160 38 148 52 152C58 140 76 140 84 152C94 144 108 146 114 156C124 146 144 148 148 162C158 158 168 164 168.300 173A100 100 0 0 1 31.700 173Z', K.white) + C(34, 62, 5, K.white) + C(168, 98, 5, K.white) + C(52, 36, 4, K.white),
  sailing_boat: () => L('M104 24V136', K.cream, 8) + P('M94 26C98 60 98 96 94 122H34C62 96 84 64 94 26Z', K.white, true) + P('M114 44C138 66 154 94 158 122H114Z', K.butter) +
    edged('M30 132H172C168 152 158 166 142 172H60C44 166 34 152 30 132Z', X.brown) + P('M33 141H169L171 132H30Z', K.sand) + sea(158),
  balloon: () => L('M66 118L84 154M134 118L116 154', K.cream, 6) + edged('M80 154H120L117 178C117 181 115 183 112 183H88C85 183 83 181 83 178Z', X.brown) + P(hr(78, 150, 44, 10, 4), K.sand) +
    P('M100 14C140 14 164 42 164 74C164 106 138 124 124 140H76C62 124 36 106 36 74C36 42 60 14 100 14Z', K.cream, true) +
    P('M100 19C84 34 78 54 78 76C78 102 84 122 88 137H78C64 121 41 104 41 74C41 45 63 20 100 19Z', X.coral) + P('M100 19C116 34 122 54 122 76C122 102 116 122 112 137H122C136 121 159 104 159 74C159 45 137 20 100 19Z', X.coral) +
    P('M88 21C66 32 58 54 58 76C58 98 68 118 80 137H78C64 121 41 104 41 74C41 47 60 23 88 21ZM112 21C134 32 142 54 142 76C142 98 132 118 120 137H122C136 121 159 104 159 74C159 47 140 23 112 21Z', K.butter, true) +
    P('M14 132C14 124 24 120 30 125C36 116 50 120 50 130C58 130 60 140 52 142H20C15 142 13 137 14 132Z', K.white),
  bicycle: () => both(`<circle cx="52" cy="124" r="33" fill="none" stroke="${paint(K.cream, true)}" stroke-width="10"/>` + L('M52 95V153M23 124H81M31.500 103.500L72.500 144.500M72.500 103.500L31.500 144.500', K.cream, 3)) +
    line2('M52 124L70 74H124L148 124H100L74 84M100 124L126 66', X.coral, 8) + L('M70 78L64 54M64 54H48C38 54 36 66 46 68', K.butter, 9) + L('M112 60H142', K.butter, 13) + C(100, 124, 11, K.butter) + C(100, 124, 4, X.ink) + C(52, 124, 6, K.butter) + C(148, 124, 6, K.butter),
  train: () => P('M54 26C62 18 73 24 72 33C83 29 93 37 89 46C85 55 71 54 66 50C58 56 45 52 45 43C41 34 46 27 54 26Z', K.white) + L('M40 172H160', K.cream, 8) +
    edged('M50 62H76L71 90H55Z', X.ink) + edged('M116 52H164V140H116Z', X.coral) + edged(hr(108, 44, 62, 12, 5), X.ink) + P(hr(126, 68, 28, 28, 5), K.sky) +
    P('M46 84H118V142H46C36 142 30 128 30 113C30 98 36 84 46 84Z', K.butter, true) + P(hr(64, 84, 9, 58, 0) + hr(95, 84, 9, 58, 0), X.gold) + C(44, 108, 9, K.white) + edged('M80 84C80 73 94 73 94 84Z', X.gold) +
    P('M34 136H166V152H46L42 162H25Z', K.cream) + [[64, 150, 16], [101, 150, 16], [143, 144, 22]].map(([x, y, r]) => C(x, y, r + EDGE, K.cream) + C(x, y, r, X.ink) + C(x, y, r * .38, K.butter)).join(''),
  kite: () => L('M96 132C106 158 96 176 76 170C54 164 52 138 24 130', K.cream, 8) + [[84, 171, 4], [38, 136, 32]].map(([x, y, a]) => G(`rotate(${a} ${x} ${y})`, P(`M${x} ${y - 5}L${x - 19} ${y - 15}V${y + 15}L${x} ${y + 5}L${x + 19} ${y + 15}V${y - 15}Z`, K.butter))).join('') +
    P('M118 14L56 72L96 136L164 80Z', K.white, true) + P('M118 14L56 72L108 76Z', K.pink, true) + P('M118 14L164 80L108 76Z', K.butter, true) + P('M96 136L164 80L108 76Z', K.sky, true) + L('M117 22L98 128M64 73L156 79', X.ink, 5),
  guitar: () => G('translate(-1 1) rotate(40 100 100)', edged(hr(86, 24, 28, 84, 3), X.brown), edged('M82 9H118L115 32H85Z', X.ink), L('M76 15H77M77 26H78M123 15H124M122 26H123', K.cream, 8),
    edged('M100 74C128 66 142 84 135 104C130 117 135 124 144 134C160 158 139 188 100 188C61 188 40 158 56 134C65 124 70 117 65 104C58 84 72 66 100 74Z', K.peach, true) +
    P('M135 104C130 117 135 124 144 134C160 158 139 188 100 188C88 188 79 185 71 181C112 184 132 165 126 141C121 126 118 117 125 98C127 90 127 82 122 75C136 78 140 91 135 104Z', X.orange),
    C(100, 118, 20, K.cream), C(100, 118, 15, X.ink), P(hr(76, 153, 48, 13, 5), X.brown), P(hr(88, 48, 24, 55, 0), X.brown), L('M94 32V155M106 32V155', K.cream, 4)),
  headphones: () => L('M38 118V96C38 56 64 28 100 28C136 28 162 56 162 96V118', K.lilac, 18, true) + L('M55.500 47C66.500 35 82 28 100 28C118 28 133.500 35 144.500 47', X.violet, 6) +
    both(edged(hr(24, 98, 30, 62, 14), X.violet) + P(hr(51, 94, 20, 70, 10), K.lilac, true) + L('M34 114V130', K.lilac, 6)),
  lighthouse: () => P(`M88 42L${rimX(22)} 22A100 100 0 0 0 ${rimX(78)} 78L88 60Z`, K.butter) + ground(168, 14, K.leaf) +
    edged('M78 72H122L133 168H67Z', K.white, true) + P('M75.500 92H124.500L127.500 116H72.500ZM69.700 140H130.300L133.300 164H66.700Z', X.coral) + P(hr(68, 64, 64, 11, 4), K.cream) + P(hr(82, 38, 36, 27, 2), K.butter) + L('M100 40V62', X.gold, 8) + edged('M100 14L122 38H78Z', X.coral) + P('M93 170V156C93 146 107 146 107 156V170Z', X.ink) + sea(178),
  ice_cream: () => P('M58 104H142L106 184C103 190 97 190 94 184Z', K.sand, true) + L('M76 116L110 160M98 112L119 139M124 116L90 160M102 112L81 139', X.brown, 5) +
    P('M52 98C50 72 72 58 100 58C128 58 150 72 148 98C148 108 138 112 132 106C126 116 114 116 108 108C102 118 90 118 86 108C78 116 66 114 64 106C58 112 52 106 52 98Z', K.mint, true) +
    P('M66 60C62 34 78 14 100 14C122 14 138 34 134 60C134 70 124 72 118 66C112 74 102 74 98 67C92 74 82 74 80 66C74 72 66 68 66 60Z', K.pink, true) + E(86, 32, 8, 6, K.white) + L('M106 28L112 34M120 46L118 54M96 48L90 52M74 84L80 90M104 82L98 88M128 80L132 88', X.rose, 5),
  tea_glass: () => L('M84 36C76 28 92 22 84 12M112 36C104 28 120 22 112 12', K.white, 8) + E(100, 162, 72, 18, K.white) + E(100, 159, 48, 10, X.grey) +
    P('M58 46H142C142 78 124 86 124 104C124 122 138 128 134 146C131 160 122 164 100 164C78 164 69 160 66 146C62 128 76 122 76 104C76 86 58 78 58 46Z', K.sky, true) +
    P('M67 62H133C129 80 116 88 116 104C116 124 129 130 126 144C124 153 116 156 100 156C84 156 76 153 74 144C71 130 84 124 84 104C84 88 71 80 67 62Z', '#c8452b') + P('M67 62H133L131 70H69Z', X.gold) + L('M78 78C82 86 90 92 91 104', K.white, 6) +
    P(hr(30, 136, 24, 22, 4), K.cream) + P('M46 136H50C52.500 136 54 137.500 54 140V154C54 156.500 52.500 158 50 158H46Z', '#e2cfae'),
};
const setIds = Object.keys(set);
function drawSet(id, asMap = false) {
  map = asMap;
  const body = set[id]();
  map = false;
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" width="200" height="200">${body.replace(/(\.\d*?[1-9])0+(?=\D)/g, '$1')}</svg>`;
}
module.exports = { drawSet, setIds };
