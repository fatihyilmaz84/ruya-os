// node image/avatars/make.js : from drawings.js, writes svg/<id>.svg and the image's PNGs (512 x 512,
// transparent ground) and prints what it measured on every profile colour of looks.toml. It needs Node and
// Chrome (CHROME=<path> names another one), so it runs on a developer's PC: what it writes is committed, and
// scripts/lint-looks.ps1 checks those files without a browser. A new picture: draw it in drawings.js, run this,
// add its [[avatar]] entry to looks.toml.
const fs = require('fs'), os = require('os'), path = require('path');
const { spawnSync } = require('child_process');
const { drawSet, setIds } = require('./drawings.js');
const looks = path.resolve(__dirname, '../rootfs/usr/share/ruyaos/looks');
const chrome = process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const colours = [...fs.readFileSync(path.join(looks, 'looks.toml'), 'utf8').matchAll(/\[\[color\]\]\s+id = "(\w+)"\s+value = "(#\w{6})"/g)].map(m => [m[1], m[2]]);
if (!colours.length) throw new Error('no colour in looks.toml');
for (const d of [path.join(__dirname, 'svg'), path.join(looks, 'avatars')]) fs.mkdirSync(d, { recursive: true });
const uri = svg => 'data:image/svg+xml;base64,' + Buffer.from(svg).toString('base64');
for (const id of setIds) fs.writeFileSync(path.join(__dirname, 'svg', id + '.svg'), drawSet(id) + '\n');
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'ruya-avatars-'));
const jobs = setIds.map(i => ({ i, pic: uri(drawSet(i)), map: uri(drawSet(i, true)) }));
fs.writeFileSync(path.join(work, 'm.html'), `<!doctype html><pre id=o>wait</pre><script>
const jobs=${JSON.stringify(jobs)},colours=${JSON.stringify(colours)};
const load=u=>new Promise((y,n)=>{const i=new Image;i.onload=()=>y(i);i.onerror=n;i.src=u});
const cv=(img,N,bg)=>{const c=document.createElement('canvas');c.width=c.height=N;const x=c.getContext('2d',{willReadFrequently:true});if(bg){x.fillStyle=bg;x.fillRect(0,0,N,N)}x.drawImage(img,0,0,N,N);return c};
const px=(img,N,bg)=>cv(img,N,bg).getContext('2d').getImageData(0,0,N,N).data;
const li=v=>(v/=255)<=.04045?v/12.92:((v+.055)/1.055)**2.4, lum=(d,k)=>.2126*li(d[k])+.7152*li(d[k+1])+.0722*li(d[k+2]);
const cr=(a,b)=>(Math.max(a,b)+.05)/(Math.min(a,b)+.05), hl=h=>.2126*li(parseInt(h.slice(1,3),16))+.7152*li(parseInt(h.slice(3,5),16))+.0722*li(parseInt(h.slice(5,7),16));
(async()=>{const out=[];for(const j of jobs){const pic=await load(j.pic),map=await load(j.map),m=px(map,48),r={i:j.i,c:{}};
// the main shape at 48 px, the smallest size the console draws: its mean contrast on each colour
for(const [id,hex] of colours){const d=px(pic,48,hex);let sum=0,n=0;for(let k=0;k<d.length;k+=4)if(m[k+3]>=243&&m[k]>=243){sum+=lum(d,k);n++}r.c[id]=cr(sum/n,hl(hex))}
r.png=cv(pic,512).toDataURL('image/png').split(',')[1];out.push(r)}
document.getElementById('o').textContent='JSON'+JSON.stringify(out)+'END'})()
</script>`);
const run = spawnSync(chrome, ['--headless=new', '--disable-gpu', '--no-first-run', '--user-data-dir=' + path.join(work, 'profile'), '--virtual-time-budget=60000', '--dump-dom', 'file:///' + path.join(work, 'm.html').replace(/\\/g, '/')], { encoding: 'utf8', maxBuffer: 1e9, timeout: 120000 });
const hit = run.stdout && run.stdout.match(/JSON(\[.*\])END<\/pre>/s);
if (!hit) throw new Error('measuring failed: ' + (run.error || (run.stdout.slice(-300) + run.stderr.slice(0, 500))));
fs.rmSync(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 });
for (const r of JSON.parse(hit[1])) {
  fs.writeFileSync(path.join(looks, 'avatars', r.i + '.png'), Buffer.from(r.png, 'base64'));
  const [colour, least] = Object.entries(r.c).reduce((a, b) => (a[1] <= b[1] ? a : b));
  console.log(r.i.padEnd(13), 'main shape at least', least.toFixed(2), 'on', colour);
}
