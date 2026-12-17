// Rasterize the same disc and five Bezier curves as OrbitArt in the app.
// Run from project root with Node.js. The iOS icon must be opaque RGB.
import { deflateSync } from 'node:zlib'
import { writeFileSync } from 'node:fs'

const dim = 1024
const pixels = Buffer.alloc(dim * (1 + 3 * dim))
const clamp = t => Math.max(0, Math.min(1,t))
const start = [75,30,51], bright = [255,121,93], end=[18,14,30]
const gleam = [255,237,192], white = [255,250,231], dark = [27,18,40]
const blend = (a,b,t) => a.map((v,i)=>v+(b[i]-v)*clamp(t))
const aa = t => clamp(t*8 + .5)
const angle = 23 * Math.PI / 180
const s = Math.sin(angle), c = Math.cos(angle)
const curve = t => 3*(1-t)*(1-t)*t*34-3*(1-t)*t*t*25
for (let row=0; row<dim; row++) {
  for (let col=0; col<dim; col++) {
    const u = (col+.5)/dim-.5, v=(row+.5)/dim-.5
    const x = 89*(u*c - v*s), y=89*(v*c + u*s)
    const r = Math.hypot(x,y)
    let color = blend(start,end,.44+.5*v+.4*u)
    const line = Math.abs((r-35)%4-2)
    if(r>35) color = blend(color, bright, aa(.18-line)*.14)
    const f = (y*.85 + x*.32 + 28) / 58
    const disk = f < .53 ? blend(gleam, bright, f/.53) : blend(bright,start,(f-.53)/.58)
    color = blend(color,disk,aa(29-r))
    const t = clamp((x+54)/108)
    const yp = y - curve(t) + 7
    const d = Math.abs(yp - Math.min(4,Math.max(0,Math.round(yp/4)))*4)
    color = blend(color,dark,aa(2.12-d))
    color = blend(color,yp<2?white:bright,aa(.99-d))
    color = blend(color,white,aa(2.1-Math.hypot(x-34,y+18)))
    const off = row*(dim*3+1) + 1 + col*3
    for (let k=0;k<3;k++) pixels[off+k] = Math.round(color[k])
  }
}
function number(v){const b=Buffer.alloc(4); b.writeUInt32BE(v>>>0); return b}
function chunk(type,data) {
  const block = Buffer.concat([Buffer.from(type),data])
  let crc = ~0
  for(const byte of block) {
    crc ^= byte
    for(let i=0;i<8;i++) crc = (crc>>>1) ^ ((crc&1)?0xedb88320:0)
  }
  return Buffer.concat([number(data.length),block,number(~crc)])
}
const header = Buffer.concat([number(dim),number(dim),Buffer.from([8,2,0,0,0])])
const png = Buffer.concat([Buffer.from('89504e470d0a1a0a','hex'),chunk('IHDR',header),
                           chunk('IDAT',deflateSync(pixels)),chunk('IEND',Buffer.alloc(0))])
writeFileSync('Luno/Assets.xcassets/AppIcon.appiconset/Luno.png',png)
