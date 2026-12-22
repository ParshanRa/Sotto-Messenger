#!/usr/bin/env node
/**
 * Sotto Messenger — Full Linux P2P Client (Node.js 18+, zero external dependencies)
 * Feature & Wire Parity with Sotto Windows & Android:
 *  - X25519 + XEd25519 + HKDF-SHA256 + AES-256-GCM (PC3 E2EE in ~L4: format)
 *  - 4-Word Persian Safety Words (identical to Windows & Android)
 *  - Multi-Path SOT-ID Short Invites (Crockford Base32 + CRC8 + 128-bit Burn Token + KeyHash anti-MITM)
 *  - Direct TCP P2P (48291), LAN UDP Radar (48292), and Personal Bridge (X25519 Challenge-Response)
 *  - Full Messaging: Text, Photos, Files, Voice notes, Replies, Edit, React, Pin, Star, Forward, Multi-select, Hard Delete
 *  - Encrypted local vault + App Lock PIN + Plausible-Deniability Emergency Wipe / Duress PIN
 */
import http from 'node:http';
import net from 'node:net';
import dgram from 'node:dgram';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { spawn } from 'node:child_process';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DEFAULT_PORT = 48291;
const DISCOVERY_PORT = 48292;
const DEFAULT_BRIDGE_PORT = 48295;

const FRAME_PERSIAN = 0x00;
const FRAME_HANDSHAKE = 0x02;
const FRAME_KEEPALIVE = 0x04;
const FRAME_BRIDGE_REG = 0x10;
const FRAME_BRIDGE_ROUTE = 0x11;
const FRAME_BRIDGE_ACK = 0x12;
const FRAME_BRIDGE_CHALLENGE = 0x13;
const FRAME_BRIDGE_AUTH = 0x14;

/* ==================== 256 SAFETY WORDS (Identical to Windows & Android) ==================== */

const SAFETY_WORDS = [
  "آسمان","ستاره","مهتاب","خورشید","باران","نسیم","دریا","ساحل","جنگل","کوهستان",
  "چشمه","رودخانه","آبشار","دشت","صحرا","باغچه","شکوفه","لاله","نرگس","یاسمن",
  "سرو","صنوبر","چنار","بید","انار","بادام","پسته","زیتون","زعفران","گلاب",
  "پروانه","کبوتر","پرستو","بلبل","آهو","گوزن","عقاب","قو","ماهی","مرجان",
  "سپیده","سحرگاه","بامداد","نیمروز","عصر","غروب","شفق","شبنم","مه","ابری",
  "بهار","تابستان","پاییز","زمستان","فروردین","اردیبهشت","خرداد","تیر","مرداد","شهریور",
  "مهر","آبان","آذر","دی","بهمن","اسفند","شنبه","یکشنبه","دوشنبه","آدینه",
  "کوچه","خیابان","میدان","ایوان","حیاط","پنجره","دروازه","طاق","گنبد","مناره",
  "کاشی","فیروزه","لاجورد","زمرد","یاقوت","الماس","مروارید","عقیق","کهربا","صدف",
  "آینه","شمعدان","فانوس","چراغ","قالی","ابریشم","مخمل","حریر","دیبا","اطلس",
  "دفتر","قلم","مرکب","کاغذ","نامه","کتاب","دیوان","غزل","قصیده","رباعی",
  "ترانه","آواز","نغمه","ملودی","تار","سهتار","سنتور","کمانچه","نی","دف",
  "تنبک","عود","قانون","چنگ","رباب","آهنگ","ضرب","سکوت","پژواک","صدا",
  "لبخند","امید","آرامش","مهربانی","صداقت","وفاداری","شجاعت","حکمت","دانش","هنر",
  "خیال","رویا","خاطره","قصه","افسانه","حکایت","سفر","جاده","کاروان","منزل",
  "چای","قهوه","شربت","عسل","خرما","انجیر","توت","گیلاس","آلبالو","سیب",
  "گلابی","هلو","زردآلو","نارنگی","پرتقال","لیمو","خربزه","هندوانه","انگور","گردو",
  "فندق","دارچین","هل","میخک","نعناع","ریحان","آویشن","بابونه","بنفشه","نیلوفر",
  "ارکیده","مریم","شقایق","اقاقیا","نسترن","ارغوان","پونه","کاسنی","سوسن","سنبل",
  "سفید","نقره","طلا","آبی","سبز","سرخ","نارنجی","زرد","بنفش","نیلی",
  "روشن","شفاف","زلال","نرم","گرم","خنک","تازه","شیرین","خوشبو","دلنشین",
  "آرام","پایدار","ماندگار","استوار","بلند","عمیق","گسترده","سرسبز","خرم","آباد",
  "پاک","ساده","زیبا","نیکو","شایسته","بخشنده","صبور","دانا","بینا","بیدار",
  "هماهنگ","یکدل","همراه","همسفر","دوست","یار","رفیق","آشنا","میهمان","میزبان",
  "پگاه","طلوع","فروغ","تابش","درخشش","پرتو","سایه","نگاه","چشم","جان",
  "دل","روح","نفس","تپش","نبض","گرما"
];

/* ==================== X25519 & XEd25519 ==================== */

const X25519_PKCS8_PREFIX = Buffer.from('302e020100300506032b656e04220420', 'hex');
const X25519_SPKI_PREFIX = Buffer.from('302a300506032b656e032100', 'hex');

function x25519Generate() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('x25519');
  const pubDer = publicKey.export({ type: 'spki', format: 'der' });
  const privDer = privateKey.export({ type: 'pkcs8', format: 'der' });
  return {
    priv: Buffer.from(privDer.subarray(privDer.length - 32)),
    pub: Buffer.from(pubDer.subarray(pubDer.length - 32))
  };
}

function x25519Shared(priv32, pub32) {
  const privObj = crypto.createPrivateKey({ key: Buffer.concat([X25519_PKCS8_PREFIX, priv32]), format: 'der', type: 'pkcs8' });
  const pubObj = crypto.createPublicKey({ key: Buffer.concat([X25519_SPKI_PREFIX, pub32]), format: 'der', type: 'spki' });
  return crypto.diffieHellman({ privateKey: privObj, publicKey: pubObj });
}

const ED_P = (1n << 255n) - 19n;
const ED_L = (1n << 252n) + 27742317777372353535851937790883648493n;
const modP = a => { const r = a % ED_P; return r < 0n ? r + ED_P : r; };
const modL = a => { const r = a % ED_L; return r < 0n ? r + ED_L : r; };
function modPow(base, exp, mod) {
  let r = 1n, b = ((base % mod) + mod) % mod, e = exp;
  while (e > 0n) { if (e & 1n) r = (r * b) % mod; b = (b * b) % mod; e >>= 1n; }
  return r;
}
const modInvP = a => modPow(modP(a), ED_P - 2n, ED_P);
const ED_D = modP(-121665n * modInvP(121666n));
const ED_SQRTM1 = modPow(2n, (ED_P - 1n) / 4n, ED_P);
const ED_BY = modP(4n * modInvP(5n));
function recoverX(y, sign) {
  const y2 = modP(y * y);
  const x2 = modP(modP(y2 - 1n) * modInvP(modP(ED_D * y2 + 1n)));
  let x = modPow(x2, (ED_P + 3n) / 8n, ED_P);
  if (modP(x * x - x2) !== 0n) x = modP(x * ED_SQRTM1);
  if (modP(x * x - x2) !== 0n) return -1n;
  if (Number(x & 1n) !== (sign & 1)) x = modP(ED_P - x);
  return x;
}
const ED_BX = recoverX(ED_BY, 0);
const ED_BASE = { x: ED_BX, y: ED_BY, z: 1n, t: modP(ED_BX * ED_BY) };
const ED_NEUTRAL = { x: 0n, y: 1n, z: 1n, t: 0n };
const SIG_DOMAIN = Buffer.from('SOTTO-XED25519-V1', 'utf8');

function ptAdd(p, q) {
  const a = modP((p.y - p.x) * (q.y - q.x));
  const b = modP((p.y + p.x) * (q.y + q.x));
  const c = modP(2n * p.t * q.t * ED_D);
  const d = modP(2n * p.z * q.z);
  const e = modP(b - a), f = modP(d - c), g = modP(d + c), h = modP(b + a);
  return { x: modP(e * f), y: modP(g * h), z: modP(f * g), t: modP(e * h) };
}
function ptMul(p, s) {
  let r = ED_NEUTRAL, cur = p, k = modL(s);
  while (k > 0n) { if (k & 1n) r = ptAdd(r, cur); cur = ptAdd(cur, cur); k >>= 1n; }
  return r;
}
function leToBig(buf) {
  let n = 0n;
  for (let i = buf.length - 1; i >= 0; i--) n = (n << 8n) | BigInt(buf[i]);
  return n;
}
function bigToLe32(n) {
  const out = Buffer.alloc(32);
  let v = n;
  for (let i = 0; i < 32; i++) { out[i] = Number(v & 0xFFn); v >>= 8n; }
  return out;
}
function encodePt(p) {
  const zi = modInvP(p.z);
  const x = modP(p.x * zi), y = modP(p.y * zi);
  const out = bigToLe32(y);
  if ((x & 1n) === 1n) out[31] |= 0x80;
  return out;
}
function decodePt(b) {
  if (!b || b.length !== 32) return null;
  const sign = (b[31] >> 7) & 1;
  const copy = Buffer.from(b); copy[31] &= 0x7F;
  const y = leToBig(copy);
  if (y >= ED_P) return null;
  const x = recoverX(y, sign);
  if (x < 0n) return null;
  return { x, y, z: 1n, t: modP(x * y) };
}
function montToEdPub(x25519Pub) {
  const uB = Buffer.from(x25519Pub); uB[31] &= 0x7F;
  const u = modP(leToBig(uB));
  const y = modP((u - 1n) * modInvP(u + 1n));
  const aB = bigToLe32(y); aB[31] &= 0x7F;
  return aB;
}
function xedSign(priv32, msg) {
  const cl = Buffer.from(priv32);
  cl[0] &= 248; cl[31] &= 127; cl[31] |= 64;
  let a = modL(leToBig(cl));
  const aEnc = encodePt(ptMul(ED_BASE, a));
  if ((aEnc[31] & 0x80) !== 0) { a = modL(ED_L - a); aEnc[31] &= 0x7F; }
  const rnd = crypto.randomBytes(32);
  const rHash = crypto.createHash('sha512').update(SIG_DOMAIN).update(bigToLe32(a)).update(msg).update(rnd).digest();
  const r = modL(leToBig(rHash));
  const rEnc = encodePt(ptMul(ED_BASE, r));
  const hHash = crypto.createHash('sha512').update(SIG_DOMAIN).update(rEnc).update(aEnc).update(msg).digest();
  const h = modL(leToBig(hHash));
  const s = modL(r + h * a);
  return Buffer.concat([rEnc, bigToLe32(s)]);
}
function xedVerify(x25519Pub, msg, sig) {
  if (!x25519Pub || x25519Pub.length !== 32 || !sig || sig.length !== 64) return false;
  const aEnc = montToEdPub(x25519Pub);
  const A = decodePt(aEnc);
  const R = decodePt(sig.subarray(0, 32));
  if (!A || !R) return false;
  const s = leToBig(sig.subarray(32, 64));
  if (s >= ED_L) return false;
  const hHash = crypto.createHash('sha512').update(SIG_DOMAIN).update(sig.subarray(0, 32)).update(aEnc).update(msg).digest();
  const h = modL(leToBig(hHash));
  const lhs = encodePt(ptMul(ED_BASE, s));
  const rhs = encodePt(ptAdd(R, ptMul(A, h)));
  return crypto.timingSafeEqual(lhs, rhs);
}

/* ==================== PC3 ENVELOPE, SAFETY WORDS & SIGNED CONTACT CARD ==================== */

const AD_ENV = Buffer.from('PC3-OBS-ENV', 'utf8');
const INFO_ROOT = Buffer.from('PC3 root', 'utf8');
const INFO_MSG = Buffer.from('PC3 msg', 'utf8');
const TAG_SAFETY = Buffer.from('PC3-safety', 'utf8');

function computeSafetyWords(pubA, pubB) {
  const cmp = Buffer.compare(pubA, pubB);
  const first = cmp <= 0 ? pubA : pubB;
  const second = cmp <= 0 ? pubB : pubA;
  const h = crypto.createHash('sha256').update(TAG_SAFETY).update(first).update(second).digest();
  return [SAFETY_WORDS[h[0]], SAFETY_WORDS[h[1]], SAFETY_WORDS[h[2]], SAFETY_WORDS[h[3]]];
}

function encodeCompactL4(buf) {
  return '~L4:' + buf.toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}
function decodeCompactL4(str) {
  let s = str.trim();
  if (s.startsWith('~L4:')) s = s.slice(4);
  s = s.replace(/-/g, '+').replace(/_/g, '/');
  if (s.length % 4 === 2) s += '==';
  else if (s.length % 4 === 3) s += '=';
  return Buffer.from(s, 'base64');
}

function deriveRootKey(myPriv, myPub, peerPub) {
  const dhStatic = x25519Shared(myPriv, peerPub);
  const cmp = Buffer.compare(myPub, peerPub);
  const first = cmp <= 0 ? myPub : peerPub;
  const second = cmp <= 0 ? peerPub : myPub;
  const salt = crypto.createHash('sha256').update(TAG_SAFETY).update(first).update(second).digest();
  return Buffer.from(crypto.hkdfSync('sha256', dhStatic, salt, INFO_ROOT, 32));
}

function pc3Seal(me, peerPub, kind, plaintextBuf) {
  const rootKey = deriveRootKey(me.priv, me.pub, peerPub);
  const eph = x25519Generate();
  const dhEph = x25519Shared(eph.priv, peerPub);
  const nonce = crypto.randomBytes(12);
  const ikm = Buffer.concat([dhEph, rootKey]);
  const msgKey = Buffer.from(crypto.hkdfSync('sha256', ikm, nonce, INFO_MSG, 32));
  const aad = Buffer.concat([AD_ENV, Buffer.from([kind]), me.pub, eph.pub]);
  const cipher = crypto.createCipheriv('aes-256-gcm', msgKey, nonce);
  cipher.setAAD(aad);
  const ct = Buffer.concat([cipher.update(plaintextBuf), cipher.final(), cipher.getAuthTag()]);
  const env = Buffer.concat([Buffer.from([0xC3, kind]), me.pub, eph.pub, nonce, ct]);
  return { raw: env, wireText: encodeCompactL4(env) };
}

function pc3Open(me, wireText) {
  try {
    const t = wireText.trim();
    if (!t.startsWith('~L4:')) return null;
    const env = decodeCompactL4(t);
    if (env.length < 2 + 32 + 32 + 12 + 16 || env[0] !== 0xC3) return null;
    const kind = env[1];
    const senderPub = env.subarray(2, 34);
    const ephPub = env.subarray(34, 66);
    const nonce = env.subarray(66, 78);
    const ctAndTag = env.subarray(78);
    const ct = ctAndTag.subarray(0, ctAndTag.length - 16);
    const tag = ctAndTag.subarray(ctAndTag.length - 16);

    const rootKey = deriveRootKey(me.priv, me.pub, senderPub);
    const dhEph = x25519Shared(me.priv, ephPub);
    const ikm = Buffer.concat([dhEph, rootKey]);
    const msgKey = Buffer.from(crypto.hkdfSync('sha256', ikm, nonce, INFO_MSG, 32));
    const aad = Buffer.concat([AD_ENV, Buffer.from([kind]), senderPub, ephPub]);
    const decipher = crypto.createDecipheriv('aes-256-gcm', msgKey, nonce);
    decipher.setAAD(aad);
    decipher.setAuthTag(tag);
    const pt = Buffer.concat([decipher.update(ct), decipher.final()]);
    return { senderPub: Buffer.from(senderPub), kind, plaintext: pt };
  } catch {
    return null;
  }
}

function exportContactCard(me, port, endpoints) {
  const nameB = Buffer.from((me.name || 'Sotto Linux').slice(0, 60), 'utf8');
  const epB = Buffer.from((endpoints || []).join(','), 'utf8');
  const body = Buffer.alloc(1 + 32 + 2 + 1 + nameB.length + 2 + epB.length);
  let p = 0;
  body[p++] = 0x02;
  me.pub.copy(body, p); p += 32;
  body[p++] = (port >> 8) & 0xFF; body[p++] = port & 0xFF;
  body[p++] = nameB.length;
  nameB.copy(body, p); p += nameB.length;
  body[p++] = (epB.length >> 8) & 0xFF; body[p++] = epB.length & 0xFF;
  epB.copy(body, p);
  const sig = xedSign(me.priv, body);
  return encodeCompactL4(Buffer.concat([body, sig]));
}

function importContactCard(text) {
  const lines = String(text || '').trim().split(/\r?\n/);
  const cardLine = lines.find(l => l.trim().startsWith('~L4:')) || text.trim();
  const raw = decodeCompactL4(cardLine);
  if (raw.length < 102 || raw[0] !== 0x02) throw new Error('Invalid contact card');
  const bodyLen = raw.length - 64;
  const body = raw.subarray(0, bodyLen);
  const sig = raw.subarray(bodyLen);
  const pub = Buffer.from(raw.subarray(1, 33));
  if (!xedVerify(pub, body, sig)) throw new Error('Invalid XEd25519 card signature');
  let p = 33;
  const port = (raw[p] << 8) | raw[p + 1]; p += 2;
  const nl = raw[p++];
  const name = raw.subarray(p, p + nl).toString('utf8'); p += nl;
  const el = (raw[p] << 8) | raw[p + 1]; p += 2;
  const epsStr = raw.subarray(p, p + el).toString('utf8');
  const endpoints = epsStr ? epsStr.split(',').map(s => s.trim()).filter(Boolean) : [];
  return { pub, pubHex: pub.toString('hex'), displayName: name, port, endpoints };
}

/* ==================== SOT-ID SHORT INVITE CODEC ==================== */

const B32_ALPHA = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
const B32_MAP = new Int8Array(128).fill(-1);
for (let i = 0; i < B32_ALPHA.length; i++) {
  B32_MAP[B32_ALPHA.charCodeAt(i)] = i;
  const lo = B32_ALPHA[i].toLowerCase().charCodeAt(0);
  if (lo < 128) B32_MAP[lo] = i;
}
B32_MAP[79] = B32_MAP[111] = 0;
B32_MAP[73] = B32_MAP[105] = B32_MAP[76] = B32_MAP[108] = 1;

function crc8(buf, len) {
  let c = 0;
  for (let i = 0; i < len; i++) {
    c ^= buf[i];
    for (let b = 0; b < 8; b++) c = (c & 0x80) ? (((c << 1) ^ 0x07) & 0xFF) : ((c << 1) & 0xFF);
  }
  return c;
}
function b32Enc(buf) {
  let out = '', acc = 0, bits = 0;
  for (const b of buf) {
    acc = (acc << 8) | b; bits += 8;
    while (bits >= 5) { bits -= 5; out += B32_ALPHA[(acc >> bits) & 31]; }
  }
  if (bits > 0) out += B32_ALPHA[(acc << (5 - bits)) & 31];
  return out;
}
function b32Dec(s) {
  const out = [];
  let acc = 0, bits = 0;
  for (let i = 0; i < s.length; i++) {
    const ch = s.charCodeAt(i);
    if (ch === 45 || ch === 32 || ch === 9 || ch === 10 || ch === 13) continue;
    if (ch >= 128) return null;
    const v = B32_MAP[ch]; if (v < 0) return null;
    acc = (acc << 5) | v; bits += 5;
    if (bits >= 8) { bits -= 8; out.push((acc >> bits) & 0xFF); }
  }
  return Buffer.from(out);
}
function formatSotId(pkt) {
  const raw = b32Enc(pkt);
  const parts = ['SOT'];
  for (let i = 0; i < raw.length; i += 4) parts.push(raw.slice(i, i + 4));
  return parts.join('-');
}
function computeKeyHash8(pub32) {
  return crypto.createHash('sha256').update('SOTTO-INV-KEY').update(pub32).digest().subarray(0, 8);
}

function encodeSotDirect(ipv4, port, otHex, pub32) {
  const octs = ipv4.trim().split('.').map(Number);
  if (octs.length !== 4 || octs.some(x => Number.isNaN(x) || x < 0 || x > 255)) return null;
  let flags = 0x04;
  const hasPort = port > 0 && port !== DEFAULT_PORT;
  if (hasPort) flags |= 0x10;
  const otB = otHex && otHex.length === 32 ? Buffer.from(otHex, 'hex') : null;
  if (otB) flags |= 0x20;
  const kh = pub32 && pub32.length === 32 ? computeKeyHash8(pub32) : null;
  if (kh) flags |= 0x80;
  const parts = [Buffer.from([flags]), Buffer.from(octs)];
  if (hasPort) parts.push(Buffer.from([(port >> 8) & 0xFF, port & 0xFF]));
  if (otB) parts.push(otB);
  if (kh) parts.push(kh);
  const body = Buffer.concat(parts);
  return formatSotId(Buffer.concat([body, Buffer.from([crc8(body, body.length)])]));
}

function encodeSotBridge(host, port, peerTagHex, otHex, pub32) {
  const tagB = Buffer.from(peerTagHex.slice(0, 8), 'hex');
  const otB = otHex && otHex.length === 32 ? Buffer.from(otHex, 'hex') : null;
  const kh = pub32 && pub32.length === 32 ? computeKeyHash8(pub32) : null;
  const bPort = port > 0 ? port : DEFAULT_BRIDGE_PORT;
  const octs = host.trim().split('.').map(Number);
  const isV4 = octs.length === 4 && !octs.some(x => Number.isNaN(x) || x < 0 || x > 255);
  let flags = isV4 ? 0x0B : 0x0C;
  if (otB) flags |= 0x20;
  if (kh) flags |= 0x80;
  const parts = [Buffer.from([flags])];
  if (isV4) parts.push(Buffer.from(octs));
  else { const hb = Buffer.from(host.trim(), 'ascii'); parts.push(Buffer.from([hb.length]), hb); }
  parts.push(Buffer.from([(bPort >> 8) & 0xFF, bPort & 0xFF]), tagB);
  if (otB) parts.push(otB);
  if (kh) parts.push(kh);
  const body = Buffer.concat(parts);
  return formatSotId(Buffer.concat([body, Buffer.from([crc8(body, body.length)])]));
}

function encodeSotUniversal(pub32, directHost, port, otHex) {
  if (!pub32 || pub32.length !== 32) return null;
  let flags = 0x0F;
  let ipB = null;
  if (directHost) {
    const clean = String(directHost).trim().replace(/^\[|\]$/g, '');
    const octs = clean.split('.').map(Number);
    if (octs.length === 4 && !octs.some(x => Number.isNaN(x) || x < 0 || x > 255)) {
      ipB = Buffer.from(octs);
      flags |= 0x10;
    }
  }
  const pPort = port > 0 ? port : DEFAULT_PORT;
  const otB = otHex && otHex.length === 32 ? Buffer.from(otHex, 'hex') : null;
  if (otB) flags |= 0x20;
  const parts = [Buffer.from([flags]), pub32];
  if (ipB) parts.push(ipB, Buffer.from([(pPort >> 8) & 0xFF, pPort & 0xFF]));
  if (otB) parts.push(otB);
  const body = Buffer.concat(parts);
  return formatSotId(Buffer.concat([body, Buffer.from([crc8(body, body.length)])]));
}

function decodeSotId(input) {
  let s = String(input || '').trim();
  if (/^sotto:\/\//i.test(s)) s = s.slice(8).trim();
  else if (/^obsidian:\/\//i.test(s)) s = s.slice(11).trim();
  const up = s.toUpperCase();
  if (up.startsWith('SOT-') || up.startsWith('OBS-')) s = up.slice(4);
  else if (up.startsWith('SOT') || up.startsWith('OBS')) s = up.slice(3);
  else return null;
  const pkt = b32Dec(s);
  if (!pkt || pkt.length < 6) return null;
  if (crc8(pkt, pkt.length - 1) !== pkt[pkt.length - 1]) return null;
  const flags = pkt[0];
  const type = flags & 0x0F;
  const hasFlag10 = (flags & 0x10) !== 0;
  const hasOt = (flags & 0x20) !== 0;
  const hasV6 = (flags & 0x40) !== 0;
  const hasKh = (flags & 0x80) !== 0;
  let p = 1;
  const res = { kind: 'direct', host: '', port: DEFAULT_PORT, ot: null, peerTag: null, pubHex: null, dhtHashHex: null, keyHashHex: null };
  const fmtV6 = (buf) => {
    const groups = [];
    for (let i = 0; i < 16; i += 2) groups.push(((buf[i] << 8) | buf[i + 1]).toString(16));
    return '[' + groups.join(':') + ']';
  };
  if (type === 0x04) {
    res.host = `${pkt[p]}.${pkt[p + 1]}.${pkt[p + 2]}.${pkt[p + 3]}`; p += 4;
    if (hasFlag10) { res.port = (pkt[p] << 8) | pkt[p + 1]; p += 2; }
  } else if (type === 0x06) {
    res.host = fmtV6(pkt.subarray(p, p + 16)); p += 16;
    if (hasFlag10) { res.port = (pkt[p] << 8) | pkt[p + 1]; p += 2; }
  } else if (type === 0x0B) {
    res.kind = 'bridge';
    res.host = `${pkt[p]}.${pkt[p + 1]}.${pkt[p + 2]}.${pkt[p + 3]}`; p += 4;
    res.port = (pkt[p] << 8) | pkt[p + 1]; p += 2;
    res.peerTag = pkt.subarray(p, p + 4).toString('hex'); p += 4;
  } else if (type === 0x0C) {
    res.kind = 'bridge';
    const hl = pkt[p++];
    res.host = pkt.subarray(p, p + hl).toString('ascii'); p += hl;
    res.port = (pkt[p] << 8) | pkt[p + 1]; p += 2;
    res.peerTag = pkt.subarray(p, p + 4).toString('hex'); p += 4;
  } else if (type === 0x0D) {
    res.kind = 'dht';
    res.dhtHashHex = pkt.subarray(p, p + 20).toString('hex'); p += 20;
    if (hasFlag10) {
      res.host = `${pkt[p]}.${pkt[p + 1]}.${pkt[p + 2]}.${pkt[p + 3]}`; p += 4;
      res.port = (pkt[p] << 8) | pkt[p + 1]; p += 2;
    }
  } else if (type === 0x0E) {
    res.kind = 'dual';
    res.host = fmtV6(pkt.subarray(p, p + 16)); p += 16;
    res.port = (pkt[p] << 8) | pkt[p + 1]; p += 2;
    res.dhtHashHex = pkt.subarray(p, p + 20).toString('hex'); p += 20;
  } else if (type === 0x0F) {
    res.kind = 'universal';
    res.pubHex = pkt.subarray(p, p + 32).toString('hex'); p += 32;
    if (hasFlag10) {
      res.host = `${pkt[p]}.${pkt[p + 1]}.${pkt[p + 2]}.${pkt[p + 3]}`; p += 4;
      res.port = (pkt[p] << 8) | pkt[p + 1]; p += 2;
    } else if (hasV6) {
      res.host = fmtV6(pkt.subarray(p, p + 16)); p += 16;
      res.port = (pkt[p] << 8) | pkt[p + 1]; p += 2;
    }
  } else {
    return null;
  }
  if (hasOt && p + 16 <= pkt.length - 1) { res.ot = pkt.subarray(p, p + 16).toString('hex'); p += 16; }
  if (type !== 0x0F && hasKh && p + 8 <= pkt.length - 1) { res.keyHashHex = pkt.subarray(p, p + 8).toString('hex'); p += 8; }
  return res;
}

/* ==================== DECENTRALIZED BLIND RELAY (NIP-59 / BIP-340 SCHNORR) ==================== */

const SECP_P = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2Fn;
const SECP_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141n;
const SECP_GX = 0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798n;
const SECP_GY = 0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8n;
const modS = (a, m) => ((a % m) + m) % m;
function powS(b, e, m) { let r = 1n; b = modS(b, m); while (e > 0n) { if (e & 1n) r = (r * b) % m; e >>= 1n; b = (b * b) % m; } return r; }
function secpAdd(P, Q) {
  if (!P) return Q; if (!Q) return P;
  const [x1, y1] = P, [x2, y2] = Q;
  if (x1 === x2 && y1 !== y2) return null;
  const lam = (x1 === x2)
    ? modS(3n * x1 * x1 * powS(2n * y1, SECP_P - 2n, SECP_P), SECP_P)
    : modS((y2 - y1) * powS(x2 - x1, SECP_P - 2n, SECP_P), SECP_P);
  const x3 = modS(lam * lam - x1 - x2, SECP_P);
  return [x3, modS(lam * (x1 - x3) - y1, SECP_P)];
}
function secpMul(k, pt = [SECP_GX, SECP_GY]) {
  let r = null, a = pt;
  for (let n = modS(k, SECP_N); n > 0n; n >>= 1n) { if (n & 1n) r = secpAdd(r, a); a = secpAdd(a, a); }
  return r;
}
function bigToBe32(v) {
  const b = Buffer.alloc(32);
  let x = v;
  for (let i = 31; i >= 0; i--) { b[i] = Number(x & 0xFFn); x >>= 8n; }
  return b;
}
function beToBig(buf) { let v = 0n; for (const b of buf) v = (v << 8n) | BigInt(b); return v; }
function taggedHash(tag, ...parts) {
  const th = crypto.createHash('sha256').update(tag, 'utf8').digest();
  const h = crypto.createHash('sha256').update(th).update(th);
  for (const p of parts) h.update(p);
  return h.digest();
}
function schnorrSignBip340(skBuf, msg32) {
  let d0 = modS(beToBig(skBuf), SECP_N);
  if (d0 === 0n) d0 = 1n;
  const P = secpMul(d0);
  const d = (P[1] & 1n) === 0n ? d0 : (SECP_N - d0);
  const px = bigToBe32(P[0]);
  const aux = crypto.randomBytes(32);
  const t = Buffer.alloc(32);
  const hAux = taggedHash('BIP0340/aux', aux);
  const dBytes = bigToBe32(d);
  for (let i = 0; i < 32; i++) t[i] = dBytes[i] ^ hAux[i];
  let k0 = modS(beToBig(taggedHash('BIP0340/nonce', t, px, msg32)), SECP_N);
  if (k0 === 0n) k0 = 1n;
  const R = secpMul(k0);
  const k = (R[1] & 1n) === 0n ? k0 : (SECP_N - k0);
  const rx = bigToBe32(R[0]);
  const e = modS(beToBig(taggedHash('BIP0340/challenge', rx, px, msg32)), SECP_N);
  const s = modS(k + e * d, SECP_N);
  return { pubHex: px.toString('hex'), sigHex: Buffer.concat([rx, bigToBe32(s)]).toString('hex') };
}
function computeBlindMailboxTag(pub32) {
  return crypto.createHash('sha256').update('OBS-MBX-V1:', 'ascii').update(pub32).digest('hex');
}
function padBlindBucket(content) {
  const buckets = [512, 1024, 2048, 4096, 8192, 16384];
  for (const b of buckets) if (content.length <= b) return content + ' '.repeat(b - content.length);
  return content;
}
function buildSignedBlindEvent(blindTagHex64, content) {
  const sk = crypto.randomBytes(32);
  const d0 = modS(beToBig(sk), SECP_N) || 1n;
  const pubHex = bigToBe32(secpMul(d0)[0]).toString('hex');
  const jitter = crypto.randomBytes(2).readUInt16BE(0) % 900;
  const createdAt = Math.floor(Date.now() / 1000) - jitter;
  const padded = padBlindBucket(content);
  const tags = [['p', blindTagHex64]];
  const ser = JSON.stringify([0, pubHex, createdAt, 1059, tags, padded]);
  const idBuf = crypto.createHash('sha256').update(ser, 'utf8').digest();
  const { sigHex } = schnorrSignBip340(sk, idBuf);
  const ev = { id: idBuf.toString('hex'), pubkey: pubHex, created_at: createdAt, kind: 1059, tags, content: padded, sig: sigHex };
  return { id: ev.id, frame: JSON.stringify(['EVENT', ev]) };
}

const DEFAULT_BLIND_RELAYS = [
  'wss://nostr.mom',
  'wss://nos.lol',
  'wss://relay.primal.net',
  'wss://relay.snort.social',
  'wss://relay.damus.io'
];

class BlindRelayClient {
  constructor(onContent) {
    this.onContent = onContent;
    this.myTag = '';
    this.slots = new Map();
    this.seen = new Set();
    this.chunks = new Map();
    this.running = false;
  }
  get connectedCount() {
    let n = 0;
    for (const s of this.slots.values()) if (s.readyState === 1) n++;
    return n;
  }
  start(myPub32) {
    if (!myPub32 || myPub32.length !== 32 || typeof WebSocket === 'undefined') return;
    this.myTag = computeBlindMailboxTag(myPub32);
    if (this.running) return;
    this.running = true;
    for (const url of DEFAULT_BLIND_RELAYS) this._connectSlot(url);
  }
  stop() {
    this.running = false;
    for (const s of this.slots.values()) { try { s.close(); } catch {} }
    this.slots.clear();
  }
  _connectSlot(url) {
    if (!this.running) return;
    try {
      const ws = new WebSocket(url);
      this.slots.set(url, ws);
      ws.addEventListener('open', () => {
        try {
          const since = Math.floor(Date.now() / 1000) - 86400;
          ws.send(JSON.stringify(['REQ', 's1', { kinds: [1059], '#p': [this.myTag], since }]));
        } catch {}
      });
      ws.addEventListener('message', ev => {
        try {
          const arr = JSON.parse(String(ev.data || ''));
          if (!Array.isArray(arr) || arr[0] !== 'EVENT' || !arr[2]) return;
          const e = arr[2];
          if (!e.id || !e.content || this.seen.has(e.id)) return;
          if (this.seen.size > 4000) this.seen.clear();
          this.seen.add(e.id);
          const assembled = this._reassemble(String(e.content));
          if (assembled && this.onContent) this.onContent(assembled.trimEnd());
        } catch {}
      });
      ws.addEventListener('close', () => {
        if (this.running) setTimeout(() => this._connectSlot(url), 6000);
      });
      ws.addEventListener('error', () => {});
    } catch {
      if (this.running) setTimeout(() => this._connectSlot(url), 10000);
    }
  }
  _reassemble(content) {
    if (!content.startsWith('~C4:')) return content;
    const m = /^~C4:([^:]+):(\d+):(\d+):([\s\S]*)$/.exec(content);
    if (!m) return null;
    const [, cid, idxStr, totStr, slice] = m;
    const idx = parseInt(idxStr, 10), tot = parseInt(totStr, 10);
    if (tot < 1 || tot > 64 || idx < 0 || idx >= tot) return null;
    let g = this.chunks.get(cid);
    if (!g) { g = { total: tot, parts: new Array(tot).fill(null), got: 0 }; this.chunks.set(cid, g); }
    if (g.parts[idx] === null) { g.parts[idx] = slice; g.got++; }
    if (g.got < g.total) return null;
    this.chunks.delete(cid);
    return g.parts.join('');
  }
  publish(targetPub32, wireText) {
    if (!this.running || !targetPub32 || targetPub32.length !== 32 || !wireText) return false;
    const tag = computeBlindMailboxTag(targetPub32);
    const live = [...this.slots.values()].filter(s => s.readyState === 1);
    if (!live.length) return false;
    const sendOne = (txt) => {
      const { frame } = buildSignedBlindEvent(tag, txt);
      let sent = 0;
      for (const ws of live) { try { ws.send(frame); sent++; } catch {} }
      return sent > 0;
    };
    if (wireText.length <= 16000) return sendOne(wireText);
    const total = Math.ceil(wireText.length / 16000);
    if (total > 64) return false;
    const cid = crypto.randomBytes(4).toString('hex');
    let ok = true;
    for (let i = 0; i < total; i++) {
      if (!sendOne(`~C4:${cid}:${i}:${total}:${wireText.slice(i * 16000, (i + 1) * 16000)}`)) ok = false;
    }
    return ok;
  }
}

/* ==================== TCP FRAMING & HELPERS ==================== */

function writeFrame(sock, kind, payloadBuf) {
  const total = 1 + payloadBuf.length;
  const hdr = Buffer.alloc(5);
  hdr.writeUInt32BE(total, 0);
  hdr[4] = kind;
  sock.write(Buffer.concat([hdr, payloadBuf]));
}

function attachFrameReader(sock, onFrame) {
  sock.on('error', () => {});
  let acc = Buffer.alloc(0);
  sock.on('data', chunk => {
    acc = Buffer.concat([acc, chunk]);
    while (acc.length >= 4) {
      const total = acc.readUInt32BE(0);
      if (total < 1 || total > 40 * 1024 * 1024) { sock.destroy(); return; }
      if (acc.length < 4 + total) break;
      const kind = acc[4];
      const payload = acc.subarray(5, 4 + total);
      acc = acc.subarray(4 + total);
      onFrame(kind, payload);
    }
  });
}

function getLocalLanIp() {
  const nets = os.networkInterfaces();
  for (const name of Object.keys(nets)) {
    for (const ni of nets[name] || []) {
      if (ni.family === 'IPv4' && !ni.internal) return ni.address;
    }
  }
  return '127.0.0.1';
}

function secureWipeFile(filePath) {
  try {
    if (!fs.existsSync(filePath)) return;
    const st = fs.statSync(filePath);
    if (st.size > 0 && st.size <= 64 * 1024 * 1024) {
      fs.writeFileSync(filePath, Buffer.alloc(st.size, 0));
    }
    fs.unlinkSync(filePath);
  } catch { try { fs.unlinkSync(filePath); } catch {} }
}

/* ==================== ENCRYPTED STORE, DURESS PIN & PEER NODE ==================== */

class SottoLinuxNode {
  constructor(dataDir, listenPort = DEFAULT_PORT) {
    this.dataDir = dataDir;
    this.mediaDir = path.join(this.dataDir, 'media');
    fs.mkdirSync(this.mediaDir, { recursive: true });
    this.keyFile = path.join(this.dataDir, 'vault.key');
    this.vaultFile = path.join(this.dataDir, 'vault.enc');
    this.vaultKey = this._loadOrCreateKey();
    this.state = this._loadVault();
    this.unlocked = !this.state.prefs.lockPin;
    this.listenPort = listenPort;
    this.peers = new Map();
    this.nearby = new Map();
    this.typingMap = new Map(); // peerId -> expiresMs
    this.activeTokens = new Map();
    this.bridgeSock = null;
    this.bridgeConnected = false;
    this.tcpServer = null;
    this.radarSock = null;
    this.relay = new BlindRelayClient(txt => this._handleBlindContent(txt));
  }

  _loadOrCreateKey() {
    if (fs.existsSync(this.keyFile)) return fs.readFileSync(this.keyFile);
    const k = crypto.randomBytes(32);
    fs.writeFileSync(this.keyFile, k, { mode: 0o600 });
    return k;
  }

  _defaultState(hasId = false, name = '') {
    const kp = x25519Generate();
    const pubHex = kp.pub.toString('hex');
    return {
      hasIdentity: hasId,
      me: hasId ? { name: name || os.userInfo().username || 'Sotto User', pubHex, privHex: kp.priv.toString('hex'), bio: 'در دسترس روی سوتو', avatarB64: '' } : null,
      prefs: { theme: 'auto', lang: 'fa', accent: '#1F4D3A', bridgeHost: '', bridgePort: DEFAULT_BRIDGE_PORT, lockPin: '', lockAuxHex: crypto.randomBytes(64).toString('hex') },
      contacts: hasId ? [{ id: pubHex, name: name || 'Saved Messages', pubHex, isSelf: true, endpoints: [], port: DEFAULT_PORT, unread: 0, lastSeen: 0, pinned: false, archived: false, muted: false, favourite: false, avatarB64: '', bio: '' }] : [],
      messages: []
    };
  }

  _loadVault() {
    if (fs.existsSync(this.vaultFile)) {
      try {
        const raw = fs.readFileSync(this.vaultFile);
        const iv = raw.subarray(0, 12), tag = raw.subarray(12, 28), ct = raw.subarray(28);
        const dec = crypto.createDecipheriv('aes-256-gcm', this.vaultKey, iv);
        dec.setAuthTag(tag);
        const st = JSON.parse(Buffer.concat([dec.update(ct), dec.final()]).toString('utf8'));
        if (!st.prefs) st.prefs = {};
        if (!st.prefs.lockAuxHex || st.prefs.lockAuxHex.length !== 128) st.prefs.lockAuxHex = crypto.randomBytes(64).toString('hex');
        if (st.me && st.hasIdentity === undefined) st.hasIdentity = true;
        return st;
      } catch {}
    }
    const st = this._defaultState(true, os.userInfo().username || 'Sotto User');
    this.state = st;
    this.save();
    return st;
  }

  save() {
    if (!this.vaultKey) this.vaultKey = this._loadOrCreateKey();
    const iv = crypto.randomBytes(12);
    const cip = crypto.createCipheriv('aes-256-gcm', this.vaultKey, iv);
    const ct = Buffer.concat([cip.update(Buffer.from(JSON.stringify(this.state), 'utf8')), cip.final()]);
    const tag = cip.getAuthTag();
    fs.writeFileSync(this.vaultFile, Buffer.concat([iv, tag, ct]), { mode: 0o600 });
  }

  initIdentity(displayName) {
    this.vaultKey = this._loadOrCreateKey();
    this.state = this._defaultState(true, String(displayName || '').trim() || 'Sotto User');
    this.unlocked = true;
    this.save();
  }

  /* ---- App Lock & Plausible-Deniability Emergency Wipe PIN ---- */
  setPin(plainPin) {
    const p = String(plainPin || '').trim();
    if (!p) {
      this.state.prefs.lockPin = '';
      this.state.prefs.lockAuxHex = crypto.randomBytes(64).toString('hex');
    } else {
      const salt = crypto.randomBytes(16);
      const dk = crypto.pbkdf2Sync(p, salt, 60000, 32, 'sha256');
      this.state.prefs.lockPin = `pbkdf2$v1$${salt.toString('hex')}$${dk.toString('hex')}`;
      if (!this.state.prefs.lockAuxHex || this.state.prefs.lockAuxHex.length !== 128)
        this.state.prefs.lockAuxHex = crypto.randomBytes(64).toString('hex');
    }
    this.save();
  }

  verifyPin(candidate) {
    const stored = String(this.state.prefs.lockPin || '').trim();
    if (!stored) return true;
    const parts = stored.split('$');
    if (parts.length !== 4 || parts[0] !== 'pbkdf2') return false;
    const salt = Buffer.from(parts[2], 'hex');
    const exp = Buffer.from(parts[3], 'hex');
    const act = crypto.pbkdf2Sync(String(candidate || '').trim(), salt, 60000, 32, 'sha256');
    return act.length === exp.length && crypto.timingSafeEqual(act, exp);
  }

  setWipePin(currentNormalPin, newWipePin) {
    if (!this.state.prefs.lockPin) return { ok: false, error: 'ابتدا باید رمز ورود اصلی را تنظیم کنید.' };
    if (!this.verifyPin(currentNormalPin)) return { ok: false, error: 'رمز ورود اصلی اشتباه است.' };
    const w = String(newWipePin || '').trim();
    if (w.length < 4) return { ok: false, error: 'رمز نابودی باید حداقل ۴ رقم/کاراکتر باشد.' };
    if (this.verifyPin(w)) return { ok: false, error: 'رمز نابودی نمی‌تواند با رمز ورود اصلی یکسان باشد.' };
    const salt = crypto.randomBytes(16);
    const dk = crypto.pbkdf2Sync(w, salt, 60000, 32, 'sha256');
    const pad = crypto.randomBytes(16);
    this.state.prefs.lockAuxHex = Buffer.concat([salt, dk, pad]).toString('hex');
    this.save();
    return { ok: true };
  }

  clearWipePin(currentNormalPin) {
    if (!this.state.prefs.lockPin) return { ok: false, error: 'رمز ورود اصلی تنظیم نشده است.' };
    if (!this.verifyPin(currentNormalPin)) return { ok: false, error: 'رمز ورود اصلی اشتباه است.' };
    this.state.prefs.lockAuxHex = crypto.randomBytes(64).toString('hex');
    this.save();
    return { ok: true };
  }

  checkPinOrWipe(candidate) {
    if (this.verifyPin(candidate)) return 1;
    const aux = String(this.state.prefs.lockAuxHex || '').trim();
    const cand = String(candidate || '').trim();
    if (aux.length === 128 && cand.length > 0) {
      try {
        const raw = Buffer.from(aux, 'hex');
        const salt = raw.subarray(0, 16);
        const exp = raw.subarray(16, 48);
        const act = crypto.pbkdf2Sync(cand, salt, 60000, 32, 'sha256');
        if (crypto.timingSafeEqual(act, exp)) return 2;
      } catch {}
    }
    return 0;
  }

  executeEmergencyWipe() {
    for (const s of this.peers.values()) { try { s.destroy(); } catch {} }
    this.peers.clear();
    try { this.bridgeSock?.destroy(); } catch {}
    this.bridgeConnected = false;
    try {
      if (fs.existsSync(this.mediaDir)) {
        for (const f of fs.readdirSync(this.mediaDir)) secureWipeFile(path.join(this.mediaDir, f));
      }
      secureWipeFile(this.vaultFile);
      secureWipeFile(this.keyFile);
    } catch {}
    this.vaultKey = null;
    this.state = this._defaultState(false, '');
    this.unlocked = true;
  }

  /* ---- Encrypted Media Storage ---- */
  saveMediaBytes(fileName, bytes) {
    if (!this.vaultKey) this.vaultKey = this._loadOrCreateKey();
    const id = crypto.randomBytes(12).toString('hex');
    const safeExt = path.extname(fileName || '').replace(/[^a-zA-Z0-9.]/g, '').slice(0, 8);
    const fname = `${id}${safeExt}.senc`;
    const full = path.join(this.mediaDir, fname);
    const iv = crypto.randomBytes(12);
    const cip = crypto.createCipheriv('aes-256-gcm', this.vaultKey, iv);
    const ct = Buffer.concat([cip.update(bytes), cip.final()]);
    fs.writeFileSync(full, Buffer.concat([iv, cip.getAuthTag(), ct]), { mode: 0o600 });
    return fname;
  }

  readMediaBytes(fname) {
    if (!fname || !this.vaultKey) return null;
    const full = path.join(this.mediaDir, path.basename(fname));
    if (!fs.existsSync(full)) return null;
    try {
      const raw = fs.readFileSync(full);
      const iv = raw.subarray(0, 12), tag = raw.subarray(12, 28), ct = raw.subarray(28);
      const dec = crypto.createDecipheriv('aes-256-gcm', this.vaultKey, iv);
      dec.setAuthTag(tag);
      return Buffer.concat([dec.update(ct), dec.final()]);
    } catch { return null; }
  }

  get meObj() {
    if (!this.state.me) return null;
    return { name: this.state.me.name, pub: Buffer.from(this.state.me.pubHex, 'hex'), priv: Buffer.from(this.state.me.privHex, 'hex') };
  }

  createInvite(oneTime = false, lanOnly = false) {
    if (!this.meObj) return '';
    const ot = oneTime ? crypto.randomBytes(16).toString('hex') : null;
    if (ot) this.activeTokens.set(ot, Date.now() + 24 * 3600 * 1000);
    if (lanOnly) {
      return encodeSotDirect(getLocalLanIp(), this.listenPort, ot || crypto.randomBytes(16).toString('hex'), this.meObj.pub);
    }
    if (this.state.prefs.bridgeHost) {
      return encodeSotBridge(this.state.prefs.bridgeHost, this.state.prefs.bridgePort || DEFAULT_BRIDGE_PORT, this.state.me.pubHex.slice(0, 8), ot, this.meObj.pub);
    }
    return encodeSotUniversal(this.meObj.pub, getLocalLanIp(), this.listenPort, ot);
  }

  upsertContact(pubHex, name, port, eps) {
    let c = this.state.contacts.find(x => x.id === pubHex);
    const isEn = this.state.prefs.lang === 'en';
    if (!c) {
      c = {
        id: pubHex, pubHex,
        name: name || ((isEn ? 'Contact ' : 'مخاطب ') + pubHex.slice(0, 6)),
        isSelf: false, endpoints: eps || [], port: port || DEFAULT_PORT,
        unread: 0, lastSeen: Math.floor(Date.now() / 1000),
        pinned: false, archived: false, muted: false, favourite: false, avatarB64: '', bio: ''
      };
      this.state.contacts.push(c);
    } else {
      if (name) c.name = name;
      if (port) c.port = port;
      if (eps && eps.length) {
        for (const e of eps) if (!c.endpoints.includes(e)) c.endpoints.unshift(e);
        c.endpoints = c.endpoints.slice(0, 6);
      }
      c.lastSeen = Math.floor(Date.now() / 1000);
    }
    this.save();
    return c;
  }

  hardDeleteMessage(msgId, broadcastForEveryone = false) {
    const idx = this.state.messages.findIndex(m => m.id === msgId);
    if (idx < 0) return;
    const m = this.state.messages[idx];
    if (m.mediaFile) secureWipeFile(path.join(this.mediaDir, path.basename(m.mediaFile)));
    this.state.messages.splice(idx, 1);
    this.save();
    if (broadcastForEveryone && m.fromMe) {
      const c = this.state.contacts.find(x => x.id === m.peerId);
      if (c) this._sendControl(c, { t: 'del', mid: m.id });
    }
  }

  start(enableRelay = true) {
    return new Promise((resolve) => {
      this.tcpServer = net.createServer(sock => { sock.on('error', () => {}); this._handleIncomingSocket(sock); });
      const onListen = () => {
        this.listenPort = this.tcpServer.address().port;
        this._startRadar();
        if (this.state.prefs.bridgeHost) this.connectBridge();
        if (enableRelay && this.meObj && this.state.prefs.blindRelaysEnabled !== false) {
          this.relay.start(this.meObj.pub);
        }
        resolve(this.listenPort);
      };
      this.tcpServer.on('error', () => {
        this.tcpServer.listen(0, '0.0.0.0', onListen);
      });
      this.tcpServer.listen(this.listenPort, '0.0.0.0', onListen);
    });
  }

  stop() {
    try { clearInterval(this._radarTimer); } catch {}
    try { this.relay?.stop(); } catch {}
    try { this.tcpServer?.close(); } catch {}
    try { this.radarSock?.close(); } catch {}
    try { this.bridgeSock?.destroy(); } catch {}
    for (const s of this.peers.values()) { try { s.destroy(); } catch {} }
    this.peers.clear();
  }

  _startRadar() {
    try {
      this.radarSock = dgram.createSocket({ type: 'udp4', reuseAddr: true });
      this.radarSock.on('message', (msg, rinfo) => {
        try {
          if (!this.state.me) return;
          const o = JSON.parse(msg.toString('utf8'));
          if (o && o.pub && o.pub !== this.state.me.pubHex) {
            this.nearby.set(o.pub, { pub: o.pub, name: String(o.name || 'Sotto Peer'), ip: rinfo.address, port: o.port || DEFAULT_PORT, seen: Date.now() });
          }
        } catch {}
      });
      this.radarSock.bind(DISCOVERY_PORT, () => { try { this.radarSock.setBroadcast(true); } catch {} });
      this._radarTimer = setInterval(() => {
        try {
          if (!this.state.me) return;
          const b = Buffer.from(JSON.stringify({ t: 'sotto_lan', pub: this.state.me.pubHex, name: this.state.me.name, port: this.listenPort }));
          this.radarSock.send(b, DISCOVERY_PORT, '255.255.255.255');
        } catch {}
        const now = Date.now();
        for (const [k, v] of this.nearby) if (now - v.seen > 20000) this.nearby.delete(k);
      }, 5000);
      this._radarTimer.unref();
    } catch {}
  }

  _handleIncomingSocket(sock) {
    const remoteIp = (sock.remoteAddress || '').replace(/^::ffff:/, '');
    attachFrameReader(sock, (kind, payload) => {
      if (!this.meObj) return;
      if (kind === FRAME_KEEPALIVE) return;
      if (kind === FRAME_HANDSHAKE) {
        try {
          const txt = payload.toString('utf8').trim();
          let ot = null, cardTxt = txt;
          if (txt.startsWith('OT:')) {
            const nl = txt.indexOf('\n');
            if (nl > 3) { ot = txt.slice(3, nl).trim().toLowerCase(); cardTxt = txt.slice(nl + 1).trim(); }
          }
          const card = importContactCard(cardTxt);
          const known = this.state.contacts.find(c => c.id === card.pubHex);
          if (!known) {
            const exp = ot ? this.activeTokens.get(ot) : null;
            if (!exp || exp < Date.now()) { sock.destroy(); return; }
            this.activeTokens.delete(ot);
          }
          const eps = remoteIp ? [remoteIp] : card.endpoints;
          this.upsertContact(card.pubHex, card.displayName, card.port, eps);
          this.peers.set(card.pubHex, sock);
          const myCard = exportContactCard(this.meObj, this.listenPort, [getLocalLanIp()]);
          writeFrame(sock, FRAME_HANDSHAKE, Buffer.from(myCard, 'utf8'));
        } catch { sock.destroy(); }
        return;
      }
      if (kind === FRAME_PERSIAN) this._handleWireMessage(payload.toString('utf8'), remoteIp, sock);
    });
  }

  _handleWireMessage(wireText, remoteIp, sock) {
    if (!this.meObj) return;
    const opened = pc3Open(this.meObj, wireText);
    if (!opened) return;
    const peerId = opened.senderPub.toString('hex');
    if (sock) this.peers.set(peerId, sock);
    let obj;
    try { obj = JSON.parse(opened.plaintext.toString('utf8')); } catch { return; }
    const t = obj.t;
    if (t === 'hello') {
      this.upsertContact(peerId, obj.name || '', obj.port || DEFAULT_PORT, remoteIp ? [remoteIp] : []);
      return;
    }
    if (t === 'typing') {
      this.typingMap.set(peerId, Date.now() + 4500);
      return;
    }
    if (t === 'profile') {
      const c = this.state.contacts.find(x => x.id === peerId);
      if (c) {
        if (obj.name) c.name = obj.name;
        if (typeof obj.bio === 'string') c.bio = obj.bio;
        if (typeof obj.av === 'string') c.avatarB64 = obj.av;
        this.save();
      }
      return;
    }
    if (t === 'msg' || t === 'file') {
      const c = this.upsertContact(peerId, obj.name || '', obj.port || DEFAULT_PORT, remoteIp ? [remoteIp] : []);
      const id = obj.id || crypto.randomUUID().replace(/-/g, '');
      if (!this.state.messages.some(m => m.id === id)) {
        let mediaFile = '', fileSize = 0;
        if (t === 'file' && obj.data) {
          const buf = Buffer.from(obj.data, 'base64');
          fileSize = buf.length;
          mediaFile = this.saveMediaBytes(obj.fname || 'file.bin', buf);
        }
        this.state.messages.push({
          id, peerId, fromMe: false, kind: t === 'file' ? (obj.kind || 'file') : 'text',
          body: obj.body || '', fileName: obj.fname || '', mime: obj.mime || '', mediaFile, fileSize,
          dur: obj.dur || 0, replyToId: obj.rid || '', replyToSender: obj.rsnd || '', replyToBody: obj.rbdy || '',
          ts: obj.ts || Math.floor(Date.now() / 1000), delivered: true, acked: true, read: false,
          reaction: '', pinned: false, starred: false, edited: false
        });
        c.unread = (c.unread || 0) + 1;
        this.save();
      }
      this._sendControl(c, { t: 'ack', mid: id });
    } else if (t === 'ack' && obj.mid) {
      const m = this.state.messages.find(x => x.id === obj.mid);
      if (m) { m.delivered = true; m.acked = true; this.save(); }
    } else if (t === 'read') {
      for (const m of this.state.messages) if (m.peerId === peerId && m.fromMe) { m.delivered = true; m.acked = true; m.read = true; }
      this.save();
    } else if (t === 'react' && obj.mid) {
      const m = this.state.messages.find(x => x.id === obj.mid);
      if (m) { m.reaction = obj.em || ''; this.save(); }
    } else if (t === 'edit' && obj.mid && typeof obj.body === 'string') {
      const m = this.state.messages.find(x => x.id === obj.mid && !x.fromMe);
      if (m) { m.body = obj.body; m.edited = true; this.save(); }
    } else if (t === 'del' && obj.mid) {
      this.hardDeleteMessage(obj.mid, false);
    }
  }

  _handleBlindContent(text) {
    if (!this.meObj || !text) return;
    const trimmed = String(text).trim();
    // Try signed Contact Card (handshake over Blind Relay)
    try {
      const card = importContactCard(trimmed);
      if (card && card.pubHex && card.pubHex !== this.state.me.pubHex) {
        const existed = this.state.contacts.some(x => x.id === card.pubHex);
        this.upsertContact(card.pubHex, card.displayName, card.port || DEFAULT_PORT, card.endpoints || []);
        if (!existed) {
          const myCard = exportContactCard(this.meObj, this.listenPort, [getLocalLanIp()]);
          this.relay.publish(card.pub, myCard);
        }
        return;
      }
    } catch {}
    // Otherwise treat as PC3 encrypted message/control envelope
    this._handleWireMessage(trimmed, 'relay', null);
  }

  async connectByAddress(rawInput) {
    if (!this.meObj) throw new Error('Identity not initialized');
    const clean = String(rawInput || '').trim();
    if (!clean) throw new Error('Empty invite or address');
    const looksLikeSot = /^(sotto:\/\/|obsidian:\/\/)?(SOT|OBS)-?/i.test(clean);
    const dec = decodeSotId(clean);
    if (looksLikeSot && !dec) {
      throw new Error('شناسهٔ دعوت نامعتبر است / Invalid invite ID');
    }
    if (dec && dec.kind === 'bridge') {
      this.state.prefs.bridgeHost = dec.host;
      this.state.prefs.bridgePort = dec.port;
      this.save();
      this.connectBridge();
      throw new Error('Bridge configured; waiting for peer handshake via Bridge');
    }
    if (dec && dec.kind === 'universal' && dec.pubHex) {
      if (dec.pubHex === this.state.me.pubHex) throw new Error('Cannot add yourself');
      const peerPub = Buffer.from(dec.pubHex, 'hex');
      const myCard = exportContactCard(this.meObj, this.listenPort, [getLocalLanIp()]);
      const hs = dec.ot ? `OT:${dec.ot}\n${myCard}` : myCard;
      // 1) Try direct TCP if IP hint is embedded (fast 2s timeout)
      if (dec.host) {
        try {
          const directC = await new Promise((resolve, reject) => {
            const sock = net.createConnection({ host: dec.host.replace(/^\[|\]$/g, ''), port: dec.port || DEFAULT_PORT });
            const timer = setTimeout(() => { sock.destroy(); reject(new Error('timeout')); }, 2000);
            sock.on('error', err => { clearTimeout(timer); reject(err); });
            sock.on('connect', () => writeFrame(sock, FRAME_HANDSHAKE, Buffer.from(hs, 'utf8')));
            attachFrameReader(sock, (kind, payload) => {
              if (kind === FRAME_HANDSHAKE) {
                clearTimeout(timer);
                try {
                  const card = importContactCard(payload.toString('utf8'));
                  if (card.pubHex !== dec.pubHex) { sock.destroy(); reject(new Error('Key mismatch')); return; }
                  const c = this.upsertContact(card.pubHex, card.displayName, card.port || dec.port, [dec.host]);
                  this.peers.set(card.pubHex, sock);
                  resolve(c);
                } catch (e) { sock.destroy(); reject(e); }
              } else if (kind === FRAME_PERSIAN) {
                this._handleWireMessage(payload.toString('utf8'), dec.host, sock);
              }
            });
          });
          if (directC) return directC;
        } catch {}
      }
      // 2) Universal Internet path via Decentralized Blind Relays (zero-server WSS)
      const c = this.upsertContact(dec.pubHex, '', dec.port || DEFAULT_PORT, dec.host ? [dec.host] : []);
      if (this.relay && this.relay.running) {
        this.relay.publish(peerPub, hs);
      }
      return c;
    }
    if (dec && (dec.kind === 'dht' || dec.kind === 'dual')) {
      throw new Error('DHT-only invite requires an internet Universal SOT-ID (0x0F) or LAN ID');
    }
    let host = '', port = DEFAULT_PORT, ot = null, keyHashHex = null;
    if (dec && dec.kind === 'direct') {
      host = dec.host.replace(/^\[|\]$/g, ''); port = dec.port; ot = dec.ot; keyHashHex = dec.keyHashHex;
    } else {
      const idx = clean.lastIndexOf(':');
      host = idx > 0 ? clean.slice(0, idx) : clean;
      port = idx > 0 ? (parseInt(clean.slice(idx + 1), 10) || DEFAULT_PORT) : DEFAULT_PORT;
    }
    return new Promise((resolve, reject) => {
      const sock = net.createConnection({ host, port });
      const timer = setTimeout(() => { sock.destroy(); reject(new Error('Connection timeout')); }, 5000);
      sock.on('error', err => { clearTimeout(timer); reject(err); });
      sock.on('connect', () => {
        const myCard = exportContactCard(this.meObj, this.listenPort, [getLocalLanIp()]);
        const hs = ot ? `OT:${ot}\n${myCard}` : myCard;
        writeFrame(sock, FRAME_HANDSHAKE, Buffer.from(hs, 'utf8'));
      });
      attachFrameReader(sock, (kind, payload) => {
        if (kind === FRAME_HANDSHAKE) {
          clearTimeout(timer);
          try {
            const card = importContactCard(payload.toString('utf8'));
            if (keyHashHex && computeKeyHash8(card.pub).toString('hex') !== keyHashHex) {
              sock.destroy();
              reject(new Error('Key hash mismatch (possible MITM)'));
              return;
            }
            const c = this.upsertContact(card.pubHex, card.displayName, card.port || port, [host]);
            this.peers.set(card.pubHex, sock);
            resolve(c);
          } catch (e) { sock.destroy(); reject(e); }
          return;
        }
        if (kind === FRAME_PERSIAN) this._handleWireMessage(payload.toString('utf8'), host, sock);
      });
    });
  }

  connectBridge() {
    if (!this.meObj) return;
    const host = this.state.prefs.bridgeHost;
    const port = this.state.prefs.bridgePort || DEFAULT_BRIDGE_PORT;
    if (!host) { this.bridgeConnected = false; return; }
    try { this.bridgeSock?.destroy(); } catch {}
    const sock = net.createConnection({ host, port });
    this.bridgeSock = sock;
    sock.on('error', () => { this.bridgeConnected = false; });
    sock.on('close', () => { this.bridgeConnected = false; });
    sock.on('connect', () => {
      const reg = JSON.stringify({ pub: this.state.me.pubHex, tag: this.state.me.pubHex.slice(0, 8) });
      writeFrame(sock, FRAME_BRIDGE_REG, Buffer.from(reg, 'utf8'));
    });
    attachFrameReader(sock, (kind, payload) => {
      if (kind === FRAME_BRIDGE_CHALLENGE) {
        try {
          const ch = JSON.parse(payload.toString('utf8'));
          const ss = x25519Shared(this.meObj.priv, Buffer.from(ch.bpub, 'hex'));
          const proof = crypto.createHmac('sha256', ss).update(`SOTTO-BRIDGE-AUTH-V1|${ch.nonce}|${this.state.me.pubHex}`).digest('hex');
          writeFrame(sock, FRAME_BRIDGE_AUTH, Buffer.from(JSON.stringify({ pub: this.state.me.pubHex, proof }), 'utf8'));
        } catch {}
      } else if (kind === FRAME_BRIDGE_ACK) {
        this.bridgeConnected = true;
      } else if (kind === FRAME_BRIDGE_ROUTE) {
        try {
          const env = JSON.parse(payload.toString('utf8'));
          if (env.wire) this._handleWireMessage(env.wire, host, null);
        } catch {}
      }
    });
  }

  _sendControl(contact, obj) {
    if (!this.meObj || !contact || contact.isSelf) return;
    const env = pc3Seal(this.meObj, Buffer.from(contact.pubHex, 'hex'), 1, Buffer.from(JSON.stringify(obj), 'utf8'));
    this._deliverWire(contact, env.wireText);
  }

  async _deliverWire(contact, wireText) {
    const existing = this.peers.get(contact.id);
    if (existing && !existing.destroyed) {
      try { writeFrame(existing, FRAME_PERSIAN, Buffer.from(wireText, 'utf8')); return true; } catch {}
    }
    if (contact.endpoints && contact.endpoints.length) {
      const ok = await new Promise(resolve => {
        const s = net.createConnection({ host: contact.endpoints[0], port: contact.port || DEFAULT_PORT });
        const t = setTimeout(() => { s.destroy(); resolve(false); }, 3500);
        s.on('error', () => { clearTimeout(t); resolve(false); });
        s.on('connect', () => {
          clearTimeout(t);
          this.peers.set(contact.id, s);
          attachFrameReader(s, (k, p) => { if (k === FRAME_PERSIAN) this._handleWireMessage(p.toString('utf8'), contact.endpoints[0], s); });
          writeFrame(s, FRAME_PERSIAN, Buffer.from(wireText, 'utf8'));
          resolve(true);
        });
      });
      if (ok) return true;
    }
    if (this.bridgeConnected && this.bridgeSock && !this.bridgeSock.destroyed) {
      writeFrame(this.bridgeSock, FRAME_BRIDGE_ROUTE, Buffer.from(JSON.stringify({ to: contact.id, wire: wireText }), 'utf8'));
      return true;
    }
    if (this.relay && this.relay.running && contact.pubHex && contact.pubHex.length === 64) {
      if (this.relay.publish(Buffer.from(contact.pubHex, 'hex'), wireText)) return true;
    }
    return false;
  }

  async sendText(peerId, body, replyToId = '') {
    const c = this.state.contacts.find(x => x.id === peerId);
    if (!c) throw new Error('Contact not found');
    const id = crypto.randomUUID().replace(/-/g, '');
    const ts = Math.floor(Date.now() / 1000);
    const rep = replyToId ? this.state.messages.find(m => m.id === replyToId) : null;
    const msg = {
      id, peerId, fromMe: true, kind: 'text', body, fileName: '', mime: '', mediaFile: '', fileSize: 0, dur: 0,
      replyToId: rep ? rep.id : '', replyToSender: rep ? (rep.fromMe ? this.state.me.name : c.name) : '',
      replyToBody: rep ? (rep.body || rep.fileName || '').slice(0, 100) : '',
      ts, delivered: c.isSelf, acked: c.isSelf, read: c.isSelf, reaction: '', pinned: false, starred: false, edited: false
    };
    this.state.messages.push(msg);
    this.save();
    if (!c.isSelf) {
      const payload = { t: 'msg', id, name: this.state.me.name, port: this.listenPort, body, ts };
      if (rep) { payload.rid = msg.replyToId; payload.rsnd = msg.replyToSender; payload.rbdy = msg.replyToBody; }
      const env = pc3Seal(this.meObj, Buffer.from(c.pubHex, 'hex'), 2, Buffer.from(JSON.stringify(payload), 'utf8'));
      const ok = await this._deliverWire(c, env.wireText);
      if (ok) { msg.delivered = true; this.save(); }
    }
    return msg;
  }

  async sendFile(peerId, fileName, mime, kind, dataB64, caption = '', dur = 0, replyToId = '') {
    const c = this.state.contacts.find(x => x.id === peerId);
    if (!c) throw new Error('Contact not found');
    const buf = Buffer.from(dataB64, 'base64');
    const mediaFile = this.saveMediaBytes(fileName || 'file.bin', buf);
    const id = crypto.randomUUID().replace(/-/g, '');
    const ts = Math.floor(Date.now() / 1000);
    const rep = replyToId ? this.state.messages.find(m => m.id === replyToId) : null;
    const msg = {
      id, peerId, fromMe: true, kind: kind || 'file', body: caption || '', fileName: fileName || 'file.bin',
      mime: mime || 'application/octet-stream', mediaFile, fileSize: buf.length, dur: dur || 0,
      replyToId: rep ? rep.id : '', replyToSender: rep ? (rep.fromMe ? this.state.me.name : c.name) : '',
      replyToBody: rep ? (rep.body || rep.fileName || '').slice(0, 100) : '',
      ts, delivered: c.isSelf, acked: c.isSelf, read: c.isSelf, reaction: '', pinned: false, starred: false, edited: false
    };
    this.state.messages.push(msg);
    this.save();
    if (!c.isSelf) {
      const payload = { t: 'file', id, name: this.state.me.name, port: this.listenPort, fname: msg.fileName, mime: msg.mime, kind: msg.kind, body: msg.body, dur: msg.dur, data: dataB64, ts };
      if (rep) { payload.rid = msg.replyToId; payload.rsnd = msg.replyToSender; payload.rbdy = msg.replyToBody; }
      const env = pc3Seal(this.meObj, Buffer.from(c.pubHex, 'hex'), 3, Buffer.from(JSON.stringify(payload), 'utf8'));
      const ok = await this._deliverWire(c, env.wireText);
      if (ok) { msg.delivered = true; this.save(); }
    }
    return msg;
  }
}

/* ==================== AUTOMATED SELFTEST (--selftest) ==================== */

async function runSelfTest() {
  let passed = 0, failed = 0;
  const check = (name, ok) => {
    if (ok) { passed++; console.log('PASS:', name); }
    else { failed++; console.error('FAIL:', name); }
  };

  const a = x25519Generate(), b = x25519Generate();
  check('X25519 DH symmetry', x25519Shared(a.priv, b.pub).equals(x25519Shared(b.priv, a.pub)));
  const sig = xedSign(a.priv, Buffer.from('sotto-linux-test'));
  const badSig = Buffer.from(sig); badSig[0] ^= 0xFF;
  check('XEd25519 sign/verify & reject forgery', xedVerify(a.pub, Buffer.from('sotto-linux-test'), sig) && !xedVerify(a.pub, Buffer.from('sotto-linux-test'), badSig));
  check('4-Word Safety Words identical on both peers', computeSafetyWords(a.pub, b.pub).join('|') === computeSafetyWords(b.pub, a.pub).join('|'));

  const card = exportContactCard({ name: 'Omid', pub: a.pub, priv: a.priv }, 48291, ['127.0.0.1']);
  const parsed = importContactCard(card);
  check('Signed Contact Card roundtrip', parsed.displayName === 'Omid' && parsed.pub.equals(a.pub));
  const ot = crypto.randomBytes(16).toString('hex');
  const sid = encodeSotDirect('192.168.1.25', 48291, ot, a.pub);
  const dsid = decodeSotId(sid);
  check('SOT-ID Direct encode/decode + CRC8 + KeyHash', dsid && dsid.host === '192.168.1.25' && dsid.ot === ot && dsid.keyHashHex === computeKeyHash8(a.pub).toString('hex'));
  const usid = encodeSotUniversal(a.pub, '192.168.1.50', 48291, ot);
  const dusid = decodeSotId(usid);
  const realUniversal = decodeSotId('SOT-5W6K-D9HG-SGAK-S99T-C9RD-JNPP-F0AX-NPDX-5QDP-1ZQE-06CC-4Q2Y-D0Y7-Q5P4-47G4-ENWA-1KBN-6GFA-7NYE-3TXW');
  const blindEv = buildSignedBlindEvent(computeBlindMailboxTag(a.pub), '~L4:test');
  check('SOT-ID Universal (0x0F) encode/decode + BlindRelay BIP-340 Schnorr event', Boolean(dusid && dusid.kind === 'universal' && dusid.pubHex === a.pub.toString('hex') && dusid.ot === ot && realUniversal && realUniversal.kind === 'universal' && realUniversal.pubHex && realUniversal.pubHex.length === 64 && blindEv.id.length === 64));

  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sotto-lin-test-'));
  const n1 = new SottoLinuxNode(path.join(tmp, 'n1'), 0);
  const n2 = new SottoLinuxNode(path.join(tmp, 'n2'), 0);
  try {
    const p1 = await n1.start(false);
    await n2.start(false);
    const otLive = crypto.randomBytes(16).toString('hex');
    n1.activeTokens.set(otLive, Date.now() + 60000);
    const inv = encodeSotDirect('127.0.0.1', p1, otLive, n1.meObj.pub);
    const added = await n2.connectByAddress(inv);
    const mTxt = await n2.sendText(added.id, 'Hello from Sotto Linux E2EE!');
    const imgB64 = Buffer.from([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]).toString('base64');
    await n2.sendFile(added.id, 'pic.jpg', 'image/jpeg', 'image', imgB64, 'Photo with reply', 0, mTxt.id);
    await new Promise(r => setTimeout(r, 300));
    const gotTxt = n1.state.messages.find(m => m.body === 'Hello from Sotto Linux E2EE!');
    const gotImg = n1.state.messages.find(m => m.kind === 'image' && m.replyToId === mTxt.id);
    check('Live Linux TCP P2P handshake + E2EE text & photo-with-reply', Boolean(added && gotTxt && gotImg));

    // Hard delete leaves zero tombstone & wipes media
    const mf = gotImg.mediaFile;
    n1.hardDeleteMessage(gotImg.id, false);
    check('Hard delete removes message completely & wipes encrypted media', !n1.state.messages.some(m => m.id === gotImg.id) && !fs.existsSync(path.join(n1.mediaDir, mf)));

    // Emergency Wipe PIN (opaque storage, normal keeps data, clear disables, wipe erases all)
    n1.setPin('1234');
    const auxLen1 = n1.state.prefs.lockAuxHex.length === 128;
    const sameRej = !n1.setWipePin('1234', '1234').ok;
    const setOk = n1.setWipePin('1234', '9999').ok;
    const normOk = n1.checkPinOrWipe('1234') === 1;
    const wipeDet = n1.checkPinOrWipe('9999') === 2;
    const clrOk = n1.clearWipePin('1234').ok && n1.checkPinOrWipe('9999') === 0;
    const reSet = n1.setWipePin('1234', '7777').ok && n1.checkPinOrWipe('7777') === 2;
    n1.executeEmergencyWipe();
    const wiped = !n1.state.hasIdentity && n1.state.contacts.length === 0 && n1.state.messages.length === 0 && !fs.existsSync(n1.vaultFile) && !fs.existsSync(n1.keyFile);
    check('Emergency Wipe PIN (plausible deniability, normal keeps data, clear disables, wipe erases all)', auxLen1 && sameRej && setOk && normOk && wipeDet && clrOk && reSet && wiped);
  } finally {
    n1.stop(); n2.stop();
    fs.rmSync(tmp, { recursive: true, force: true });
  }
  console.log(`LINUX SELFTEST SUMMARY: ${passed} passed, ${failed} failed`);
  process.exit(failed === 0 ? 0 : 1);
}

if (process.argv.includes('--selftest')) {
  runSelfTest();
} else {
  const DATA_DIR = path.join(os.homedir(), '.config', 'sotto-messenger');
  const node = new SottoLinuxNode(DATA_DIR, DEFAULT_PORT);
  await node.start();

  const uiHtmlPath = path.join(__dirname, 'ui.html');
  const fontSearchDirs = [path.join(__dirname, 'fonts'), path.join(__dirname, '..', 'assets', 'fonts')];
  const readJson = req => new Promise((res, rej) => {
    const chunks = [];
    let len = 0;
    req.on('data', c => { len += c.length; if (len > 30 * 1024 * 1024) { req.destroy(); rej(new Error('Too large')); return; } chunks.push(c); });
    req.on('end', () => { try { res(JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}')); } catch { res({}); } });
  });

  const srv = http.createServer(async (req, res) => {
    try {
      const u = new URL(req.url, 'http://127.0.0.1');
      if (u.pathname === '/' || u.pathname === '/index.html') {
        res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
        res.end(fs.readFileSync(uiHtmlPath));
        return;
      }
      if (u.pathname.startsWith('/fonts/')) {
        const fname = path.basename(u.pathname);
        for (const d of fontSearchDirs) {
          const fp = path.join(d, fname);
          if (fs.existsSync(fp)) { res.writeHead(200, { 'content-type': 'font/ttf', 'cache-control': 'public, max-age=86400' }); res.end(fs.readFileSync(fp)); return; }
        }
        res.writeHead(404); res.end(); return;
      }
      if (u.pathname === '/api/state') {
        if (!node.state.hasIdentity) {
          res.writeHead(200, { 'content-type': 'application/json' });
          res.end(JSON.stringify({ hasIdentity: false, unlocked: true, prefs: node.state.prefs }));
          return;
        }
        if (!node.unlocked) {
          res.writeHead(200, { 'content-type': 'application/json' });
          res.end(JSON.stringify({ hasIdentity: true, unlocked: false, prefs: { theme: node.state.prefs.theme, lang: node.state.prefs.lang, accent: node.state.prefs.accent } }));
          return;
        }
        const now = Date.now();
        const myPub = Buffer.from(node.state.me.pubHex, 'hex');
        const contacts = node.state.contacts.map(c => ({
          ...c,
          online: !c.isSelf && node.peers.has(c.id),
          typing: !c.isSelf && (node.typingMap.get(c.id) || 0) > now,
          safetyWords: !c.isSelf && c.pubHex && c.pubHex.length === 64 ? computeSafetyWords(myPub, Buffer.from(c.pubHex, 'hex')) : []
        }));
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(JSON.stringify({
          hasIdentity: true, unlocked: true,
          me: { name: node.state.me.name, pubHex: node.state.me.pubHex, bio: node.state.me.bio || '', avatarB64: node.state.me.avatarB64 || '' },
          prefs: { theme: node.state.prefs.theme, lang: node.state.prefs.lang, accent: node.state.prefs.accent || '#1F4D3A', bridgeHost: node.state.prefs.bridgeHost || '', bridgePort: node.state.prefs.bridgePort || DEFAULT_BRIDGE_PORT, hasLockPin: Boolean(node.state.prefs.lockPin) },
          port: node.listenPort, bridgeConnected: Boolean(node.bridgeConnected || (node.relay && node.relay.connectedCount > 0)),
          relayCount: node.relay ? node.relay.connectedCount : 0,
          contacts, messages: node.state.messages, nearby: [...node.nearby.values()]
        }));
        return;
      }
      if (u.pathname === '/api/onboarding' && req.method === 'POST') {
        const { name } = await readJson(req);
        node.initIdentity(name);
        res.writeHead(200, { 'content-type': 'application/json' }); res.end('{"ok":true}'); return;
      }
      if (u.pathname === '/api/lock/unlock' && req.method === 'POST') {
        const { pin } = await readJson(req);
        const r = node.checkPinOrWipe(pin);
        if (r === 1) { node.unlocked = true; res.writeHead(200, { 'content-type': 'application/json' }); res.end('{"status":"unlocked"}'); return; }
        if (r === 2) { node.executeEmergencyWipe(); res.writeHead(200, { 'content-type': 'application/json' }); res.end('{"status":"wiped"}'); return; }
        res.writeHead(403, { 'content-type': 'application/json' }); res.end('{"error":"Incorrect passcode"}'); return;
      }
      if (!node.unlocked) { res.writeHead(403, { 'content-type': 'application/json' }); res.end('{"error":"Locked"}'); return; }

      if (u.pathname.startsWith('/api/media/')) {
        const msgId = u.pathname.slice('/api/media/'.length);
        const m = node.state.messages.find(x => x.id === msgId);
        if (!m || !m.mediaFile) { res.writeHead(404); res.end(); return; }
        const raw = node.readMediaBytes(m.mediaFile);
        if (!raw) { res.writeHead(404); res.end(); return; }
        res.writeHead(200, { 'content-type': m.mime || 'application/octet-stream', 'content-disposition': `inline; filename="${encodeURIComponent(m.fileName || 'file')}"` });
        res.end(raw); return;
      }
      if (u.pathname === '/api/invite' && req.method === 'POST') {
        const { oneTime, lanOnly } = await readJson(req);
        res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify({ invite: node.createInvite(Boolean(oneTime), Boolean(lanOnly)) })); return;
      }
      if (u.pathname === '/api/connect' && req.method === 'POST') {
        const { address } = await readJson(req);
        const contact = await node.connectByAddress(address);
        res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify({ ok: true, contact })); return;
      }
      if (u.pathname === '/api/send' && req.method === 'POST') {
        const { peerId, body, replyToId } = await readJson(req);
        const msg = await node.sendText(peerId, String(body || ''), replyToId || '');
        res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify({ ok: true, msg })); return;
      }
      if (u.pathname === '/api/send-file' && req.method === 'POST') {
        const { peerId, fileName, mime, kind, dataB64, caption, dur, replyToId } = await readJson(req);
        const msg = await node.sendFile(peerId, fileName, mime, kind, dataB64, caption, dur, replyToId);
        res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify({ ok: true, msg })); return;
      }
      if (u.pathname === '/api/msg/action' && req.method === 'POST') {
        const { action, msgId, peerId, value, ids } = await readJson(req);
        const c = peerId ? node.state.contacts.find(x => x.id === peerId) : null;
        if (action === 'react') {
          const m = node.state.messages.find(x => x.id === msgId);
          if (m) { m.reaction = m.reaction === value ? '' : (value || ''); node.save(); if (c) node._sendControl(c, { t: 'react', mid: m.id, em: m.reaction }); }
        } else if (action === 'edit') {
          const m = node.state.messages.find(x => x.id === msgId && m.fromMe);
          if (m && value) { m.body = value; m.edited = true; node.save(); if (c) node._sendControl(c, { t: 'edit', mid: m.id, body: value }); }
        } else if (action === 'pin') {
          const m = node.state.messages.find(x => x.id === msgId); if (m) { m.pinned = !m.pinned; node.save(); }
        } else if (action === 'star') {
          const list = Array.isArray(ids) ? ids : [msgId];
          for (const id of list) { const m = node.state.messages.find(x => x.id === id); if (m) m.starred = !m.starred; }
          node.save();
        } else if (action === 'delete') {
          const list = Array.isArray(ids) ? ids : [msgId];
          for (const id of list) node.hardDeleteMessage(id, Boolean(value));
        } else if (action === 'forward' && value) {
          const m = node.state.messages.find(x => x.id === msgId);
          if (m) {
            if (m.mediaFile) {
              const raw = node.readMediaBytes(m.mediaFile);
              if (raw) await node.sendFile(value, m.fileName, m.mime, m.kind, raw.toString('base64'), m.body, m.dur);
            } else if (m.body) await node.sendText(value, m.body);
          }
        }
        res.writeHead(200, { 'content-type': 'application/json' }); res.end('{"ok":true}'); return;
      }
      if (u.pathname === '/api/contact/action' && req.method === 'POST') {
        const { action, peerId } = await readJson(req);
        const c = node.state.contacts.find(x => x.id === peerId);
        if (c) {
          if (action === 'pin') c.pinned = !c.pinned;
          else if (action === 'archive') c.archived = !c.archived;
          else if (action === 'mute') c.muted = !c.muted;
          else if (action === 'fav') c.favourite = !c.favourite;
          else if (action === 'clear') {
            const toDel = node.state.messages.filter(m => m.peerId === peerId).map(m => m.id);
            for (const id of toDel) node.hardDeleteMessage(id, false);
          } else if (action === 'delete' && !c.isSelf) {
            const toDel = node.state.messages.filter(m => m.peerId === peerId).map(m => m.id);
            for (const id of toDel) node.hardDeleteMessage(id, false);
            node.state.contacts = node.state.contacts.filter(x => x.id !== peerId);
            try { node.peers.get(peerId)?.destroy(); node.peers.delete(peerId); } catch {}
          }
          node.save();
        }
        res.writeHead(200, { 'content-type': 'application/json' }); res.end('{"ok":true}'); return;
      }
      if (u.pathname === '/api/read' && req.method === 'POST') {
        const { peerId } = await readJson(req);
        const c = node.state.contacts.find(x => x.id === peerId);
        if (c && c.unread > 0) { c.unread = 0; node.save(); node._sendControl(c, { t: 'read' }); }
        res.writeHead(200, { 'content-type': 'application/json' }); res.end('{"ok":true}'); return;
      }
      if (u.pathname === '/api/typing' && req.method === 'POST') {
        const { peerId } = await readJson(req);
        const c = node.state.contacts.find(x => x.id === peerId);
        if (c) node._sendControl(c, { t: 'typing' });
        res.writeHead(200, { 'content-type': 'application/json' }); res.end('{"ok":true}'); return;
      }
      if (u.pathname === '/api/profile' && req.method === 'POST') {
        const { name, bio, avatarB64 } = await readJson(req);
        if (name) node.state.me.name = String(name).trim();
        if (typeof bio === 'string') node.state.me.bio = bio.trim();
        if (typeof avatarB64 === 'string') node.state.me.avatarB64 = avatarB64;
        const selfC = node.state.contacts.find(x => x.isSelf);
        if (selfC) selfC.name = node.state.me.name;
        node.save();
        for (const c of node.state.contacts) {
          if (!c.isSelf) node._sendControl(c, { t: 'profile', name: node.state.me.name, bio: node.state.me.bio, av: node.state.me.avatarB64 });
        }
        res.writeHead(200, { 'content-type': 'application/json' }); res.end('{"ok":true}'); return;
      }
      if (u.pathname === '/api/prefs' && req.method === 'POST') {
        const p = await readJson(req);
        if (p.theme) node.state.prefs.theme = p.theme;
        if (p.lang) node.state.prefs.lang = p.lang;
        if (p.accent) node.state.prefs.accent = p.accent;
        if (typeof p.enterToSend === 'boolean') node.state.prefs.enterToSend = p.enterToSend;
        if (typeof p.compactMode === 'boolean') node.state.prefs.compactMode = p.compactMode;
        if (typeof p.blindRelaysEnabled === 'boolean') node.state.prefs.blindRelaysEnabled = p.blindRelaysEnabled;
        if (typeof p.dhtEnabled === 'boolean') node.state.prefs.dhtEnabled = p.dhtEnabled;
        if (typeof p.homeNodeMode === 'boolean') node.state.prefs.homeNodeMode = p.homeNodeMode;
        if (typeof p.bridgeSecret === 'string') node.state.prefs.bridgeSecret = p.bridgeSecret.trim();
        if (typeof p.bridgeHost === 'string') {
          node.state.prefs.bridgeHost = p.bridgeHost.trim();
          node.state.prefs.bridgePort = parseInt(p.bridgePort, 10) || DEFAULT_BRIDGE_PORT;
          node.connectBridge();
        }
        node.save();
        res.writeHead(200, { 'content-type': 'application/json' }); res.end('{"ok":true}'); return;
      }
      if (u.pathname === '/api/lock/set-pin' && req.method === 'POST') {
        const { pin } = await readJson(req);
        node.setPin(pin);
        res.writeHead(200, { 'content-type': 'application/json' }); res.end('{"ok":true}'); return;
      }
      if (u.pathname === '/api/lock/set-wipe' && req.method === 'POST') {
        const { currentPin, wipePin } = await readJson(req);
        const r = node.setWipePin(currentPin, wipePin);
        res.writeHead(r.ok ? 200 : 400, { 'content-type': 'application/json' }); res.end(JSON.stringify(r)); return;
      }
      if (u.pathname === '/api/lock/clear-wipe' && req.method === 'POST') {
        const { currentPin } = await readJson(req);
        const r = node.clearWipePin(currentPin);
        res.writeHead(r.ok ? 200 : 400, { 'content-type': 'application/json' }); res.end(JSON.stringify(r)); return;
      }
      if (u.pathname === '/api/update-check') {
        try {
          const r = await fetch('https://api.github.com/repos/ParshanRa/Sotto-Messenger/releases/latest', {
            headers: { 'user-agent': 'Sotto-Messenger/1.0.0', 'accept': 'application/vnd.github+json' }
          });
          if (!r.ok) throw new Error('HTTP ' + r.status);
          const rel = await r.json();
          const tag = String(rel.tag_name || '').trim();
          const clean = tag.replace(/^v/i, '');
          const cmp = (a, b) => {
            const pa = a.split('.').map(x => parseInt(x, 10) || 0);
            const pb = b.split('.').map(x => parseInt(x, 10) || 0);
            for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
              if ((pa[i] || 0) !== (pb[i] || 0)) return (pa[i] || 0) > (pb[i] || 0) ? 1 : -1;
            }
            return 0;
          };
          const linuxAsset = (rel.assets || []).find(a => /linux/i.test(a.name || ''));
          res.writeHead(200, { 'content-type': 'application/json' });
          res.end(JSON.stringify({
            ok: true,
            current: '1.0.0',
            latest: tag || 'v1.0.0',
            hasUpdate: cmp(clean, '1.0.0') > 0,
            downloadUrl: (linuxAsset && linuxAsset.browser_download_url) || rel.html_url || 'https://github.com/ParshanRa/Sotto-Messenger/releases/latest'
          }));
        } catch (err) {
          res.writeHead(200, { 'content-type': 'application/json' });
          res.end(JSON.stringify({ ok: false, error: err.message }));
        }
        return;
      }
      res.writeHead(404); res.end('Not found');
    } catch (e) {
      res.writeHead(400, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ error: e.message || String(e) }));
    }
  });

  srv.listen(0, '127.0.0.1', () => {
    const url = `http://127.0.0.1:${srv.address().port}`;
    console.log(`Sotto Messenger Linux running at ${url} (P2P TCP :${node.listenPort})`);
    if (!process.argv.includes('--no-open') && process.platform === 'linux') {
      try { const ch = spawn('xdg-open', [url], { stdio: 'ignore', detached: true }); ch.on('error', () => {}); ch.unref(); } catch {}
    }
  });
}
