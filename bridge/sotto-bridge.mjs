#!/usr/bin/env node
/**
 * SottoBridge — Zero-Knowledge Self-Hosted Personal Relay & Offline Mailbox
 *
 * - Runs on ANY Linux/Windows/macOS VPS or Home PC with Node.js (ZERO npm dependencies!)
 * - Enforces X25519 Challenge-Response ownership proof before binding a mailbox
 * - Enforces pre-auth DoS caps (connection limits, frame limits, timeouts, rate limits)
 * - Quantizes offline expiry timestamps to reduce metadata leakage
 *
 * Usage:
 *   node sotto-bridge.mjs --port 48295 [--secret MY_SECRET]
 */
import net from 'node:net';
import crypto from 'node:crypto';

const args = process.argv.slice(2);
let PORT = 48295;
let SECRET = '';
let EXTRA_PORTS = [443, 53];
for (let i = 0; i < args.length; i++) {
  if (args[i] === '--port' && args[i + 1]) PORT = parseInt(args[++i], 10) || 48295;
  else if (args[i] === '--secret' && args[i + 1]) SECRET = args[++i];
  else if (args[i] === '--no-extra-ports') EXTRA_PORTS = [];
  else if (args[i] === '--extra-ports' && args[i + 1]) {
    EXTRA_PORTS = args[++i].split(',').map((x) => parseInt(x.trim(), 10)).filter((p) => p > 0 && p <= 65535);
  }
}

const FRAME_BRIDGE_REGISTER = 0x10;
const FRAME_BRIDGE_ROUTE = 0x11;
const FRAME_BRIDGE_ACK = 0x12;
const FRAME_BRIDGE_CHALLENGE = 0x13;
const FRAME_BRIDGE_AUTH = 0x14;

const MAX_TOTAL_CONNS = 128;
const MAX_CONNS_PER_IP = 8;
const MAX_PREAUTH_FRAME = 16 * 1024;
const MAX_AUTH_FRAME = 25 * 1024 * 1024;
const PREAUTH_TIMEOUT_MS = 10000;

const X25519_SPKI_PREFIX = Buffer.from('302a300506032b656e032100', 'hex');

const byPub = new Map();
const tagToPub = new Map();
const mailbox = new Map();
const ipConnCounts = new Map();
let totalConns = 0;

function writeFrame(sock, kind, buf) {
  if (!sock || sock.destroyed) return false;
  const total = 1 + buf.length;
  const out = Buffer.allocUnsafe(4 + total);
  out.writeUInt32BE(total, 0);
  out[4] = kind;
  buf.copy(out, 5);
  try { sock.write(out); return true; } catch { return false; }
}

function sendJson(sock, kind, obj) {
  return writeFrame(sock, kind, Buffer.from(JSON.stringify(obj), 'utf8'));
}

function queueOffline(pubHex, item) {
  let arr = mailbox.get(pubHex);
  if (!arr) { arr = []; mailbox.set(pubHex, arr); }
  const now = Math.floor(Date.now() / 1000);
  while (arr.length > 0 && arr[0].exp < now) arr.shift();
  if (arr.length >= 250) arr.shift();
  arr.push(item);
}

function computeAuthProof(sharedSecret, nonceHex, pubHex) {
  return crypto.createHmac('sha256', sharedSecret)
    .update(`SOTTO-BRIDGE-AUTH-V1|${nonceHex}|${pubHex}`, 'utf8')
    .digest();
}

function handleBridgeSocket(sock) {
  const remoteIp = sock.remoteAddress || 'unknown';
  const curIpCnt = ipConnCounts.get(remoteIp) || 0;
  if (totalConns >= MAX_TOTAL_CONNS || curIpCnt >= MAX_CONNS_PER_IP) {
    sock.destroy();
    return;
  }
  totalConns++;
  ipConnCounts.set(remoteIp, curIpCnt + 1);

  sock.setNoDelay(true);
  sock.setKeepAlive(true, 30000);
  sock.setTimeout(PREAUTH_TIMEOUT_MS, () => {
    if (!myPub) sock.destroy();
  });

  let rxBuf = Buffer.alloc(0);
  let myPub = '';
  let chalPrivObj = null;
  let chalNonceHex = '';
  let pendingPub = '';
  let pendingTag = '';
  let rateSec = 0;
  let framesInSec = 0;

  sock.on('data', (chunk) => {
    const maxBuf = myPub ? MAX_AUTH_FRAME + 64 : MAX_PREAUTH_FRAME + 64;
    if (rxBuf.length + chunk.length > maxBuf) { sock.destroy(); return; }
    rxBuf = Buffer.concat([rxBuf, chunk]);

    while (rxBuf.length >= 5) {
      const total = rxBuf.readUInt32BE(0);
      const maxLen = myPub ? MAX_AUTH_FRAME : MAX_PREAUTH_FRAME;
      if (total < 1 || total > maxLen) { sock.destroy(); return; }
      if (rxBuf.length < 4 + total) break;
      const kind = rxBuf[4];
      const payload = rxBuf.subarray(5, 4 + total);
      rxBuf = rxBuf.subarray(4 + total);

      const nowSec = Math.floor(Date.now() / 1000);
      if (nowSec !== rateSec) { rateSec = nowSec; framesInSec = 0; }
      if (++framesInSec > 60) { sock.destroy(); return; }

      try {
        if (kind === FRAME_BRIDGE_REGISTER) {
          const reg = JSON.parse(payload.toString('utf8'));
          if (SECRET) {
            const secBuf = Buffer.from(String(reg.sec || ''), 'utf8');
            const expBuf = Buffer.from(SECRET, 'utf8');
            if (secBuf.length !== expBuf.length || !crypto.timingSafeEqual(secBuf, expBuf)) {
              sendJson(sock, FRAME_BRIDGE_ACK, { ok: false, err: 'رمز گره شخصی اشتباه است' });
              sock.end();
              return;
            }
          }
          const pub = String(reg.pub || '').toLowerCase();
          const tag = String(reg.tag || pub.slice(0, 8)).toLowerCase();
          if (pub.length !== 64) { sock.destroy(); return; }

          const kp = crypto.generateKeyPairSync('x25519');
          const bpubRaw = kp.publicKey.export({ type: 'spki', format: 'der' }).subarray(-32);
          chalPrivObj = kp.privateKey;
          chalNonceHex = crypto.randomBytes(32).toString('hex');
          pendingPub = pub;
          pendingTag = tag;
          sendJson(sock, FRAME_BRIDGE_CHALLENGE, { bpub: bpubRaw.toString('hex'), nonce: chalNonceHex });
        } else if (kind === FRAME_BRIDGE_AUTH) {
          if (!chalPrivObj || !chalNonceHex || !pendingPub) { sock.destroy(); return; }
          const auth = JSON.parse(payload.toString('utf8'));
          const proofBuf = Buffer.from(String(auth.proof || ''), 'hex');
          const peerPubRaw = Buffer.from(pendingPub, 'hex');
          if (proofBuf.length !== 32 || peerPubRaw.length !== 32) { sock.destroy(); return; }

          const peerKeyObj = crypto.createPublicKey({
            key: Buffer.concat([X25519_SPKI_PREFIX, peerPubRaw]),
            format: 'der',
            type: 'spki'
          });
          const ss = crypto.diffieHellman({ privateKey: chalPrivObj, publicKey: peerKeyObj });
          const expected = computeAuthProof(ss, chalNonceHex, pendingPub);
          chalPrivObj = null;
          chalNonceHex = '';
          if (!crypto.timingSafeEqual(proofBuf, expected)) {
            sendJson(sock, FRAME_BRIDGE_ACK, { ok: false, err: 'اثبات مالکیت کلید نامعتبر است' });
            sock.end();
            return;
          }

          sock.setTimeout(0);
          const pub = pendingPub;
          const tag = pendingTag;
          const prev = byPub.get(pub);
          if (prev && prev !== sock) { try { prev.destroy(); } catch {} }
          myPub = pub;
          byPub.set(pub, sock);
          tagToPub.set(tag, pub);
          sendJson(sock, FRAME_BRIDGE_ACK, { ok: true, online: true, tag });

          const queued = mailbox.get(pub);
          if (queued && queued.length > 0) {
            const now = Math.floor(Date.now() / 1000);
            mailbox.delete(pub);
            for (const item of queued) {
              if (item.exp >= now) sendJson(sock, FRAME_BRIDGE_ROUTE, item);
            }
          }
        } else if (kind === FRAME_BRIDGE_ROUTE) {
          if (!myPub) { sock.destroy(); return; }
          const msg = JSON.parse(payload.toString('utf8'));
          const rawTo = String(msg.to || '').toLowerCase();
          const targetPub = rawTo.length === 64 ? rawTo : (tagToPub.get(rawTo) || '');
          const quantizedExp = Math.floor(Date.now() / 3600000) * 3600 + 7 * 24 * 3600;
          const routeObj = {
            to: targetPub || rawTo,
            from: myPub,
            fk: Number(msg.fk) || 0,
            b64: String(msg.b64 || ''),
            exp: quantizedExp
          };
          const targetSock = targetPub ? byPub.get(targetPub) : null;
          if (targetSock && !targetSock.destroyed) {
            sendJson(targetSock, FRAME_BRIDGE_ROUTE, routeObj);
            sendJson(sock, FRAME_BRIDGE_ACK, { ok: true, online: true, delivered: true });
          } else if (targetPub) {
            queueOffline(targetPub, routeObj);
            sendJson(sock, FRAME_BRIDGE_ACK, { ok: true, online: false, queued: true });
          } else {
            sendJson(sock, FRAME_BRIDGE_ACK, { ok: false, online: false, err: 'مخاطب هنوز به این گره شخصی متصل نشده است' });
          }
        }
      } catch {
        sock.destroy();
        return;
      }
    }
  });

  sock.on('close', () => {
    if (myPub && byPub.get(myPub) === sock) byPub.delete(myPub);
    totalConns = Math.max(0, totalConns - 1);
    const c = ipConnCounts.get(remoteIp) || 0;
    if (c <= 1) ipConnCounts.delete(remoteIp);
    else ipConnCounts.set(remoteIp, c - 1);
  });
  sock.on('error', () => {});
}

const server = net.createServer(handleBridgeSocket);
server.listen(PORT, '0.0.0.0', () => {
  console.log(`[SottoBridge] Zero-Knowledge Blind Relay listening on 0.0.0.0:${PORT} (secret=${SECRET ? 'ON' : 'OFF'}, challenge-auth=ON)`);
});

for (const ep of EXTRA_PORTS) {
  if (ep === PORT) continue;
  const extra = net.createServer(handleBridgeSocket);
  extra.on('error', () => {});
  extra.listen(ep, '0.0.0.0', () => {
    console.log(`[SottoBridge] Stealth multi-port active on TCP 0.0.0.0:${ep}`);
  });
}
