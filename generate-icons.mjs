// Run once with: node generate-icons.mjs
// Requires Node 18+ (uses built-in canvas via Skia or falls back to a pure-JS PNG encoder)
// We use a dependency-free approach: write raw PNG bytes manually.

import fs from "fs";
import path from "path";
import { fileURLToPath } from "url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const outDir = path.join(__dirname, "icons");
fs.mkdirSync(outDir, { recursive: true });

// --- Minimal PNG encoder ---
function crc32(buf) {
  let c = 0xffffffff;
  const table = crc32.table || (crc32.table = (() => {
    const t = new Uint32Array(256);
    for (let i = 0; i < 256; i++) {
      let v = i;
      for (let j = 0; j < 8; j++) v = (v & 1) ? (0xedb88320 ^ (v >>> 1)) : (v >>> 1);
      t[i] = v;
    }
    return t;
  })());
  for (const b of buf) c = table[(c ^ b) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function chunk(type, data) {
  const typeBytes = Buffer.from(type, "ascii");
  const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
  const crcBuf = Buffer.concat([typeBytes, data]);
  const crcVal = Buffer.alloc(4); crcVal.writeUInt32BE(crc32(crcBuf));
  return Buffer.concat([len, typeBytes, data, crcVal]);
}

function deflateRaw(buf) {
  // zlib level-0 (no compression) — valid deflate stream
  const blocks = [];
  const BSIZE = 65535;
  for (let offset = 0; offset < buf.length; offset += BSIZE) {
    const slice = buf.slice(offset, offset + BSIZE);
    const last = offset + BSIZE >= buf.length ? 1 : 0;
    const header = Buffer.from([last, slice.length & 0xff, (slice.length >> 8) & 0xff,
      (~slice.length) & 0xff, ((~slice.length) >> 8) & 0xff]);
    blocks.push(header, slice);
  }
  const raw = Buffer.concat(blocks);
  // zlib header + adler32
  let s1 = 1, s2 = 0;
  for (const b of buf) { s1 = (s1 + b) % 65521; s2 = (s2 + s1) % 65521; }
  const adler = Buffer.alloc(4);
  adler.writeUInt32BE((s2 << 16) | s1);
  return Buffer.concat([Buffer.from([0x78, 0x01]), raw, adler]);
}

function makePNG(size, drawFn) {
  // RGBA pixel buffer
  const pixels = new Uint8Array(size * size * 4);

  function setPixel(x, y, r, g, b, a = 255) {
    if (x < 0 || y < 0 || x >= size || y >= size) return;
    const i = (y * size + x) * 4;
    // Alpha blend over existing
    const aa = a / 255, ia = 1 - aa;
    pixels[i]     = Math.round(r * aa + pixels[i]     * ia);
    pixels[i + 1] = Math.round(g * aa + pixels[i + 1] * ia);
    pixels[i + 2] = Math.round(b * aa + pixels[i + 2] * ia);
    pixels[i + 3] = Math.min(255, pixels[i + 3] + a);
  }

  function fillRect(x0, y0, w, h, r, g, b, a = 255) {
    for (let y = y0; y < y0 + h; y++)
      for (let x = x0; x < x0 + w; x++)
        setPixel(x, y, r, g, b, a);
  }

  function fillCircle(cx, cy, radius, r, g, b, a = 255) {
    for (let y = Math.floor(cy - radius); y <= Math.ceil(cy + radius); y++)
      for (let x = Math.floor(cx - radius); x <= Math.ceil(cx + radius); x++) {
        const dist = Math.sqrt((x - cx) ** 2 + (y - cy) ** 2);
        if (dist <= radius) setPixel(x, y, r, g, b, a);
        else if (dist <= radius + 1) setPixel(x, y, r, g, b, Math.round(a * (radius + 1 - dist)));
      }
  }

  function fillRoundRect(x0, y0, w, h, rx, r, g, b, a = 255) {
    for (let y = y0; y < y0 + h; y++) {
      for (let x = x0; x < x0 + w; x++) {
        const dx = Math.max(x0 + rx - x, 0, x - (x0 + w - rx - 1));
        const dy = Math.max(y0 + rx - y, 0, y - (y0 + h - rx - 1));
        const dist = Math.sqrt(dx * dx + dy * dy);
        if (dist <= rx) setPixel(x, y, r, g, b, a);
        else if (dist <= rx + 1) setPixel(x, y, r, g, b, Math.round(a * (rx + 1 - dist)));
      }
    }
  }

  drawFn({ size, setPixel, fillRect, fillCircle, fillRoundRect });

  // Build PNG
  const scanlines = [];
  for (let y = 0; y < size; y++) {
    scanlines.push(0); // filter byte
    for (let x = 0; x < size; x++) {
      const i = (y * size + x) * 4;
      scanlines.push(pixels[i], pixels[i+1], pixels[i+2], pixels[i+3]);
    }
  }

  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(size, 0); ihdr.writeUInt32BE(size, 4);
  ihdr[8] = 8; ihdr[9] = 6; // 8-bit RGBA

  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), // PNG sig
    chunk("IHDR", ihdr),
    chunk("IDAT", deflateRaw(Buffer.from(scanlines))),
    chunk("IEND", Buffer.alloc(0))
  ]);
}

function drawIcon({ size, fillRect, fillRoundRect, fillCircle }) {
  const s = size;

  // Background
  fillRect(0, 0, s, s, 0x11, 0x10, 0x15);

  // Rounded card
  const pad = Math.round(s * 0.08);
  fillRoundRect(pad, pad, s - pad * 2, s - pad * 2, Math.round(s * 0.14),
    0x24, 0x21, 0x2c);

  // Three rank bars (top to bottom), accent coloured, decreasing width
  const barH = Math.round(s * 0.09);
  const barGap = Math.round(s * 0.055);
  const barX = Math.round(s * 0.2);
  const bar1W = Math.round(s * 0.6);
  const bar2W = Math.round(s * 0.48);
  const bar3W = Math.round(s * 0.36);
  const totalH = barH * 3 + barGap * 2;
  const startY = Math.round((s - totalH) / 2);
  const rx = Math.round(barH * 0.4);

  fillRoundRect(barX, startY,              bar1W, barH, rx, 0xb9, 0x6a, 0xff);
  fillRoundRect(barX, startY + barH + barGap,     bar2W, barH, rx, 0x8a, 0x4d, 0xcc);
  fillRoundRect(barX, startY + (barH + barGap)*2, bar3W, barH, rx, 0x5e, 0x34, 0x99);
}

for (const size of [192, 512]) {
  const png = makePNG(size, drawIcon);
  fs.writeFileSync(path.join(outDir, `icon-${size}.png`), png);
  console.log(`icons/icon-${size}.png written (${png.length} bytes)`);
}
