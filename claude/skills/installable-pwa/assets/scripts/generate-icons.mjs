// scripts/generate-icons.mjs
// Generates the PWA PNG icons procedurally (no image dependencies): a daylight-blue sky gradient, a golden
// sunrise on the horizon and a perspective road with a dashed centre line.
// Usage: npm run gen:icons   (outputs are committed in public/icons)
import { deflateSync } from 'node:zlib';
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const OUT = join(dirname(fileURLToPath(import.meta.url)), '..', 'public', 'icons');

const hex = (h) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16));
const SKY_TOP = hex('#0A6CFF');
const SKY_BOTTOM = hex('#5AC8FA');
const GROUND = hex('#1C1C1E');
const SUN = hex('#FFCC00');
const SUN_GLOW = hex('#FF9F0A');
const ROAD = hex('#3A3A3C');
const EDGE = hex('#FF9F0A');
const DASH = hex('#FFE58A');

const lerp = (a, b, t) => a + (b - a) * t;
const mix = (c1, c2, t) => c1.map((v, i) => lerp(v, c2[i], t));

/** Colour of the artwork at unit coordinates (u, v) in [0,1]². */
function artwork(u, v) {
  const horizon = 0.56;
  let c;
  if (v < horizon) {
    c = mix(SKY_TOP, SKY_BOTTOM, v / horizon);
    const d = Math.hypot(u - 0.5, v - horizon);
    if (d < 0.36) c = mix(c, SUN_GLOW, 0.25 * (1 - d / 0.36));
    if (d < 0.2) c = SUN;
  } else {
    c = GROUND;
    const t = (v - horizon) / (1 - horizon); // 0 at horizon, 1 at bottom
    const half = 0.015 + t * 0.42;
    const dx = Math.abs(u - 0.5);
    if (dx < half) {
      c = ROAD;
      if (dx > half * 0.86) c = EDGE;
      const dashOn = Math.floor(Math.sqrt(t) * 7) % 2 === 0;
      if (dashOn && dx < half * 0.06 + 0.004) c = DASH;
    }
  }
  return c;
}

function roundedMask(u, v, r) {
  const cx = Math.min(Math.max(u, r), 1 - r);
  const cy = Math.min(Math.max(v, r), 1 - r);
  return Math.hypot(u - cx, v - cy) <= r;
}

/**
 * @param {number} size
 * @param {{ rounded: boolean, safeScale: number }} opts safeScale < 1 shrinks the artwork (maskable safe zone)
 */
function render(size, { rounded, safeScale }) {
  const ss = 3; // supersampling factor per axis
  const px = Buffer.alloc(size * size * 4);
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      let r = 0;
      let g = 0;
      let b = 0;
      let hits = 0;
      for (let sy = 0; sy < ss; sy++) {
        for (let sx = 0; sx < ss; sx++) {
          const u0 = (x + (sx + 0.5) / ss) / size;
          const v0 = (y + (sy + 0.5) / ss) / size;
          if (rounded && !roundedMask(u0, v0, 0.22)) continue;
          // Maskable: artwork scaled toward the centre; sky/ground still bleed to the edge.
          const u = 0.5 + (u0 - 0.5) / safeScale;
          const v = 0.5 + (v0 - 0.5) / safeScale;
          const c = artwork(Math.min(Math.max(u, 0), 1), Math.min(Math.max(v, 0), 1));
          r += c[0];
          g += c[1];
          b += c[2];
          hits += 1;
        }
      }
      const i = (y * size + x) * 4;
      px[i] = hits ? Math.round(r / hits) : 0;
      px[i + 1] = hits ? Math.round(g / hits) : 0;
      px[i + 2] = hits ? Math.round(b / hits) : 0;
      px[i + 3] = Math.round((255 * hits) / (ss * ss));
    }
  }
  return encodePng(size, size, px);
}

const CRC_TABLE = new Uint32Array(256).map((_, n) => {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});
function crc32(buf) {
  let c = 0xffffffff;
  for (const byte of buf) c = CRC_TABLE[(c ^ byte) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}
function chunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length);
  const td = Buffer.concat([Buffer.from(type, 'ascii'), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(td));
  return Buffer.concat([len, td, crc]);
}
function encodePng(w, h, rgba) {
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(w, 0);
  ihdr.writeUInt32BE(h, 4);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 6; // RGBA
  const raw = Buffer.alloc((w * 4 + 1) * h);
  for (let y = 0; y < h; y++) {
    raw[y * (w * 4 + 1)] = 0; // filter: none
    rgba.copy(raw, y * (w * 4 + 1) + 1, y * w * 4, (y + 1) * w * 4);
  }
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', ihdr),
    chunk('IDAT', deflateSync(raw, { level: 9 })),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

mkdirSync(OUT, { recursive: true });
const targets = [
  ['icon-192.png', 192, { rounded: true, safeScale: 1 }],
  ['icon-512.png', 512, { rounded: true, safeScale: 1 }],
  ['icon-maskable-512.png', 512, { rounded: false, safeScale: 0.8 }],
  ['apple-touch-icon.png', 180, { rounded: false, safeScale: 1 }],
];
for (const [name, size, opts] of targets) {
  writeFileSync(join(OUT, name), render(size, opts));
  console.log(`wrote public/icons/${name}`);
}
