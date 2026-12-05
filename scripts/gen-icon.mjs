// 生成 256x256 同步中心图标 PNG（纯 Node，无外部依赖）
import zlib from 'node:zlib';
import fs from 'node:fs';

const W = 256, H = 256;
const px = Buffer.alloc(W * H * 4, 0);

function set(x, y, r, g, b, a = 255) {
  if (x < 0 || y < 0 || x >= W || y >= H) return;
  const i = (y * W + x) * 4;
  px[i] = r; px[i + 1] = g; px[i + 2] = b; px[i + 3] = a;
}

// 圆角矩形背景（半径 40）
function inRoundRect(x, y, rad) {
  const cx = Math.min(Math.max(x, rad), W - rad);
  const cy = Math.min(Math.max(y, rad), H - rad);
  return (x - cx) ** 2 + (y - cy) ** 2 <= rad ** 2;
}

// 深蓝渐变背景
for (let y = 0; y < H; y++) {
  for (let x = 0; x < W; x++) {
    if (inRoundRect(x, y, 44)) {
      const t = y / H;
      set(x, y, Math.round(30 + t * 12), Math.round(41 + t * 20), Math.round(59 + t * 26));
    }
  }
}

// 两个旋转箭头（青蓝色圆弧 + 三角箭头）
const cx = 128, cy = 128, R = 66, thick = 13;
function arc(x, y, startDeg, endDeg) {
  const dx = x - cx, dy = y - cy;
  const d = Math.sqrt(dx * dx + dy * dy);
  if (d < R - thick / 2 || d > R + thick / 2) return false;
  let a = Math.atan2(dy, dx) * 180 / Math.PI;
  if (a < 0) a += 360;
  return a >= startDeg && a <= endDeg;
}
function tri(x, y, pts) {
  let inside = false;
  for (let i = 0, j = pts.length - 1; i < pts.length; j = i++) {
    const [xi, yi] = pts[i], [xj, yj] = pts[j];
    if ((yi > y) !== (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi) inside = !inside;
  }
  return inside;
}
for (let y = 0; y < H; y++) {
  for (let x = 0; x < W; x++) {
    if (arc(x, y, 200, 340) || arc(x, y, 20, 160)
      || tri(x, y, [[194, 78], [232, 96], [196, 122]])
      || tri(x, y, [[62, 178], [24, 160], [60, 134]])) {
      set(x, y, 147, 197, 253);
    }
  }
}

// --- PNG 编码 ---
const crcTable = [];
for (let n = 0; n < 256; n++) {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  crcTable[n] = c >>> 0;
}
function crc32(buf) {
  let c = 0xffffffff;
  for (const b of buf) c = crcTable[(c ^ b) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}
function chunk(type, data) {
  const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
  const t = Buffer.from(type, 'ascii');
  const crc = Buffer.alloc(4); crc.writeUInt32BE(crc32(Buffer.concat([t, data])));
  return Buffer.concat([len, t, data, crc]);
}
const ihdr = Buffer.alloc(13);
ihdr.writeUInt32BE(W, 0); ihdr.writeUInt32BE(H, 4);
ihdr[8] = 8; ihdr[9] = 6; ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
const raw = Buffer.alloc(H * (1 + W * 4));
for (let y = 0; y < H; y++) {
  raw[y * (1 + W * 4)] = 0;
  px.copy(raw, y * (1 + W * 4) + 1, y * W * 4, (y + 1) * W * 4);
}
const png = Buffer.concat([
  Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
  chunk('IHDR', ihdr),
  chunk('IDAT', zlib.deflateSync(raw, { level: 9 })),
  chunk('IEND', Buffer.alloc(0)),
]);
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const __dirname = path.dirname(fileURLToPath(import.meta.url));
const iconsDir = path.join(__dirname, '..', 'src-tauri', 'icons');
fs.writeFileSync(path.join(iconsDir, 'icon.png'), png);
console.log('icon.png', png.length, 'bytes');

// --- ICO 编码（单条目，内嵌 256x256 PNG）---
// ICONDIR: reserved(2)=0, type(2)=1, count(2)=1
// ICONDIRENTRY: width(1)=0 表示 256, height(1)=0, colors(1)=0, reserved(1)=0,
//               planes(2)=1, bitCount(2)=32, bytesInRes(4), imageOffset(4)=22
const icoHeader = Buffer.alloc(6);
icoHeader.writeUInt16LE(0, 0);
icoHeader.writeUInt16LE(1, 2);
icoHeader.writeUInt16LE(1, 4);
const entry = Buffer.alloc(16);
entry[0] = 0; entry[1] = 0; entry[2] = 0; entry[3] = 0;
entry.writeUInt16LE(1, 4);
entry.writeUInt16LE(32, 6);
entry.writeUInt32LE(png.length, 8);
entry.writeUInt32LE(22, 12);
const ico = Buffer.concat([icoHeader, entry, png]);
fs.writeFileSync(path.join(iconsDir, 'icon.ico'), ico);
console.log('icon.ico', ico.length, 'bytes');
