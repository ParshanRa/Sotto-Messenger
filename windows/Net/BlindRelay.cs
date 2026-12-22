using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.WebSockets;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using Sotto.Crypto;

namespace Sotto.Net
{
    /// <summary>
    /// Zero-Knowledge Decentralized Blind Relay Engine (WSS over TCP 443):
    /// - Zero Big Tech servers, zero registration, zero VPS purchase required!
    /// - ZERO metadata/method leak:
    ///   1) Every single message uses a fresh throwaway random secp256k1 BIP-340 Schnorr keypair
    ///   2) Recipient addressed ONLY by blind SHA-256 mailbox tag: SHA256("OBS-MBX-V1:" || peerPub32)
    ///   3) Payload is 100% opaque PC3-encrypted Persian Ghazal (kind=1059 standard Gift Wrap)
    ///   4) Zero "obsidian", "pc3", or sender metadata anywhere on the wire!
    /// - 100% wire-compatible with Android BlindRelay.kt.
    /// </summary>
    public sealed class BlindRelay : IDisposable
    {
        public static readonly string[] DefaultRelays = new string[]
        {
            "wss://nostr.mom",
            "wss://nos.lol",
            "wss://relay.primal.net",
            "wss://relay.snort.social",
            "wss://relay.damus.io"
        };

        private const int RelayEventKind = 1059;
        private const int ChunkMaxChars = 16000;

        private sealed class ChunkGroup
        {
            public int Total;
            public string[] Parts;
            public int Received;
            public long CreatedMs;
        }

        private readonly object _lock = new object();
        private readonly object _chunkLock = new object();
        private readonly Dictionary<string, ChunkGroup> _chunks = new Dictionary<string, ChunkGroup>();
        private readonly List<RelaySlot> _slots = new List<RelaySlot>();
        private readonly ConcurrentDictionary<string, byte> _seenEvents = new ConcurrentDictionary<string, byte>();
        private readonly ConcurrentDictionary<string, ManualResetEventSlim> _okWaiters = new ConcurrentDictionary<string, ManualResetEventSlim>();
        private readonly JavaScriptSerializer _json = new JavaScriptSerializer { MaxJsonLength = 8 * 1024 * 1024 };

        private volatile bool _running;
        private volatile bool _enabled = true;
        private volatile bool _backgroundMode;
        private string _myMailboxTag = "";
        private List<string> _relayUrls = new List<string>(DefaultRelays);

        public bool Enabled { get { return _enabled; } set { _enabled = value; } }
        public bool BackgroundMode { get { return _backgroundMode; } set { _backgroundMode = value; } }
        public int ConnectedCount
        {
            get
            {
                int c = 0;
                lock (_lock)
                {
                    for (int i = 0; i < _slots.Count; i++) if (_slots[i].Connected) c++;
                }
                return c;
            }
        }
        public string StatusSummary
        {
            get
            {
                if (!_enabled) return "غیرفعال";
                int n = ConnectedCount;
                int tot = _relayUrls.Count;
                return n > 0 ? ("متصل به " + n + " از " + tot + " رلهٔ غیرمتمرکز کور (TCP 443)") : ("در حال اتصال به رله‌های غیرمتمرکز (" + tot + ")...");
            }
        }

        public event Action<string> OnBlindContentReceived;
        public event Action OnStatusChanged;

        private sealed class RelaySlot
        {
            public string Url;
            public ClientWebSocket Ws;
            public readonly object SendLock = new object();
            public volatile bool Connected;
            public CancellationTokenSource Cts;
        }

        public static string ComputeBlindMailboxTag(byte[] peerPub32)
        {
            if (peerPub32 == null || peerPub32.Length != 32) return "";
            byte[] pfx = Encoding.ASCII.GetBytes("OBS-MBX-V1:");
            byte[] all = new byte[pfx.Length + 32];
            Buffer.BlockCopy(pfx, 0, all, 0, pfx.Length);
            Buffer.BlockCopy(peerPub32, 0, all, pfx.Length, 32);
            using (var sha = SHA256.Create()) return Pc3Engine.ToHex(sha.ComputeHash(all));
        }

        public void Start(byte[] myPub32, bool enabled, string customRelaysCsv)
        {
            try { ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12 | (SecurityProtocolType)12288; } catch { }
            _enabled = enabled;
            if (myPub32 != null && myPub32.Length == 32) _myMailboxTag = ComputeBlindMailboxTag(myPub32);
            UpdateRelayList(customRelaysCsv);
            if (_running) return;
            _running = true;
            if (_enabled && _myMailboxTag.Length == 64) SpawnSlots();
        }

        public void Reconfigure(byte[] myPub32, bool enabled, string customRelaysCsv)
        {
            try { ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12 | (SecurityProtocolType)12288; } catch { }
            if (myPub32 != null && myPub32.Length == 32) _myMailboxTag = ComputeBlindMailboxTag(myPub32);
            _enabled = enabled;
            UpdateRelayList(customRelaysCsv);
            CloseAllSlots();
            if (!_running && _enabled && _myMailboxTag.Length == 64) _running = true;
            if (_running && _enabled && _myMailboxTag.Length == 64) SpawnSlots();
            var cb = OnStatusChanged;
            if (cb != null) ThreadPool.QueueUserWorkItem(_ => { try { cb(); } catch { } });
        }

        private void UpdateRelayList(string customCsv)
        {
            var urls = new List<string>();
            if (!string.IsNullOrWhiteSpace(customCsv))
            {
                string[] parts = customCsv.Split(new char[] { ',', '\n', '\r', ';', ' ' }, StringSplitOptions.RemoveEmptyEntries);
                for (int i = 0; i < parts.Length; i++)
                {
                    string u = parts[i].Trim();
                    if (u.StartsWith("wss://", StringComparison.OrdinalIgnoreCase) || u.StartsWith("ws://", StringComparison.OrdinalIgnoreCase))
                    {
                        if (!urls.Contains(u)) urls.Add(u);
                    }
                }
            }
            for (int i = 0; i < DefaultRelays.Length && urls.Count < 6; i++)
            {
                if (!urls.Contains(DefaultRelays[i])) urls.Add(DefaultRelays[i]);
            }
            _relayUrls = urls;
        }

        private void SpawnSlots()
        {
            lock (_lock)
            {
                for (int i = 0; i < _relayUrls.Count; i++)
                {
                    var slot = new RelaySlot { Url = _relayUrls[i] };
                    _slots.Add(slot);
                    RelaySlot cap = slot;
                    var t = new Thread(() => RelayWorkerLoop(cap)) { IsBackground = true, Name = "obs-relay-" + i };
                    t.Start();
                }
            }
        }

        private void CloseAllSlots()
        {
            List<RelaySlot> old;
            lock (_lock) { old = new List<RelaySlot>(_slots); _slots.Clear(); }
            for (int i = 0; i < old.Count; i++)
            {
                old[i].Connected = false;
                try { if (old[i].Cts != null) old[i].Cts.Cancel(); } catch { }
                try { if (old[i].Ws != null) old[i].Ws.Dispose(); } catch { }
            }
        }

        private void RelayWorkerLoop(RelaySlot slot)
        {
            while (_running && _enabled)
            {
                bool stillActive;
                lock (_lock) { stillActive = _slots.Contains(slot); }
                if (!stillActive) return;

                ClientWebSocket ws = null;
                CancellationTokenSource cts = null;
                try
                {
                    ws = new ClientWebSocket();
                    ws.Options.KeepAliveInterval = TimeSpan.FromSeconds(25);
                    cts = new CancellationTokenSource();
                    slot.Ws = ws;
                    slot.Cts = cts;

                    var connCts = new CancellationTokenSource(4500);
                    ws.ConnectAsync(new Uri(slot.Url), connCts.Token).GetAwaiter().GetResult();
                    connCts.Dispose();

                    slot.Connected = true;
                    var scb = OnStatusChanged;
                    if (scb != null) ThreadPool.QueueUserWorkItem(_ => { try { scb(); } catch { } });

                    // Subscribe to our blind 64-hex mailbox tag (last 7 days offline + real-time live stream!)
                    long since = DateTimeOffset.UtcNow.ToUnixTimeSeconds() - 7L * 86400L;
                    string sub = "[\"REQ\",\"s1\",{\"kinds\":[" + RelayEventKind + "],\"#p\":[\"" + _myMailboxTag + "\"],\"since\":" + since + ",\"limit\":120}]";
                    SendWsText(slot, sub);

                    byte[] buf = new byte[16384];
                    var msgMs = new MemoryStream();
                    while (_running && _enabled && ws.State == WebSocketState.Open)
                    {
                        var res = ws.ReceiveAsync(new ArraySegment<byte>(buf), cts.Token).GetAwaiter().GetResult();
                        if (res.MessageType == WebSocketMessageType.Close) break;
                        if (res.Count > 0) msgMs.Write(buf, 0, res.Count);
                        if (res.EndOfMessage)
                        {
                            string txt = Encoding.UTF8.GetString(msgMs.ToArray());
                            msgMs.SetLength(0);
                            HandleRelayMessage(txt);
                        }
                    }
                }
                catch { }
                finally
                {
                    bool wasConn = slot.Connected;
                    slot.Connected = false;
                    try { if (ws != null) ws.Dispose(); } catch { }
                    try { if (cts != null) cts.Dispose(); } catch { }
                    if (wasConn)
                    {
                        var scb = OnStatusChanged;
                        if (scb != null) ThreadPool.QueueUserWorkItem(_ => { try { scb(); } catch { } });
                    }
                }

                int backoffSec = _backgroundMode ? 20 : 3;
                for (int i = 0; i < backoffSec * 5 && _running && _enabled; i++) Thread.Sleep(200);
            }
        }

        private bool SendWsText(RelaySlot slot, string text)
        {
            var ws = slot.Ws;
            if (ws == null || ws.State != WebSocketState.Open) return false;
            try
            {
                byte[] bytes = Encoding.UTF8.GetBytes(text);
                lock (slot.SendLock)
                {
                    ws.SendAsync(new ArraySegment<byte>(bytes), WebSocketMessageType.Text, true, CancellationToken.None).GetAwaiter().GetResult();
                }
                return true;
            }
            catch { return false; }
        }

        private void HandleRelayMessage(string raw)
        {
            if (string.IsNullOrEmpty(raw)) return;
            try
            {
                var arr = _json.Deserialize<object[]>(raw);
                if (arr == null || arr.Length < 2) return;
                string typ = Convert.ToString(arr[0]);
                if (typ == "OK" && arr.Length >= 3)
                {
                    string evId = Convert.ToString(arr[1]);
                    bool ok = arr[2] is bool && (bool)arr[2];
                    if (ok)
                    {
                        ManualResetEventSlim ev;
                        if (_okWaiters.TryGetValue(evId, out ev)) ev.Set();
                    }
                }
                else if (typ == "EVENT" && arr.Length >= 3)
                {
                    var evObj = arr[2] as Dictionary<string, object>;
                    if (evObj == null) return;
                    string evId = evObj.ContainsKey("id") ? Convert.ToString(evObj["id"]) : "";
                    string content = evObj.ContainsKey("content") ? Convert.ToString(evObj["content"]) : "";
                    if (string.IsNullOrEmpty(evId) || string.IsNullOrEmpty(content)) return;
                    if (_seenEvents.Count > 4000) _seenEvents.Clear();
                    if (!_seenEvents.TryAdd(evId, 1)) return;

                    string finalContent = ReassembleChunkIfNeeded(content);
                    if (string.IsNullOrEmpty(finalContent)) return;
                    string cleanContent = finalContent.TrimEnd();

                    var cb = OnBlindContentReceived;
                    if (cb != null) ThreadPool.QueueUserWorkItem(_ => { try { cb(cleanContent); } catch { } });
                }
            }
            catch { }
        }

        private string ReassembleChunkIfNeeded(string content)
        {
            if (string.IsNullOrEmpty(content) || !content.StartsWith("~C4:")) return content;
            int c1 = content.IndexOf(':', 4);
            if (c1 < 5) return null;
            int c2 = content.IndexOf(':', c1 + 1);
            if (c2 < 0) return null;
            int c3 = content.IndexOf(':', c2 + 1);
            if (c3 < 0) return null;
            string cid = content.Substring(4, c1 - 4);
            int idx, total;
            if (!int.TryParse(content.Substring(c1 + 1, c2 - c1 - 1), out idx)) return null;
            if (!int.TryParse(content.Substring(c2 + 1, c3 - c2 - 1), out total)) return null;
            if (total < 1 || total > 64 || idx < 0 || idx >= total) return null;
            string slice = content.Substring(c3 + 1);

            long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            lock (_chunkLock)
            {
                if (_chunks.Count > 32)
                {
                    var stale = new List<string>();
                    foreach (var kv in _chunks) if (now - kv.Value.CreatedMs > 300000L) stale.Add(kv.Key);
                    for (int i = 0; i < stale.Count; i++) _chunks.Remove(stale[i]);
                }
                ChunkGroup g;
                if (!_chunks.TryGetValue(cid, out g))
                {
                    g = new ChunkGroup { Total = total, Parts = new string[total], Received = 0, CreatedMs = now };
                    _chunks[cid] = g;
                }
                if (g.Total != total) return null;
                if (g.Parts[idx] == null) { g.Parts[idx] = slice; g.Received++; }
                if (g.Received < g.Total) return null;
                _chunks.Remove(cid);
                var sb = new StringBuilder();
                for (int i = 0; i < g.Total; i++) sb.Append(g.Parts[i] ?? "");
                return sb.ToString();
            }
        }

        public bool PublishBlindContent(byte[] targetPub32, string opaqueWireText, int timeoutMs)
        {
            if (!_enabled || !_running || targetPub32 == null || targetPub32.Length != 32 || string.IsNullOrEmpty(opaqueWireText)) return false;
            string tag = ComputeBlindMailboxTag(targetPub32);
            return PublishBlindByTag(tag, opaqueWireText, timeoutMs);
        }

        public bool PublishBlindByTag(string blindTagHex64, string opaqueWireText, int timeoutMs)
        {
            if (!_enabled || !_running || string.IsNullOrEmpty(blindTagHex64) || blindTagHex64.Length != 64 || string.IsNullOrEmpty(opaqueWireText)) return false;
            List<RelaySlot> live = new List<RelaySlot>();
            int waitEnd = Environment.TickCount + Math.Min(2500, timeoutMs);
            while (live.Count == 0 && _running && _enabled)
            {
                lock (_lock)
                {
                    for (int i = 0; i < _slots.Count; i++) if (_slots[i].Connected) live.Add(_slots[i]);
                }
                if (live.Count > 0 || Environment.TickCount - waitEnd >= 0) break;
                Thread.Sleep(100);
            }
            if (live.Count == 0) return false;

            if (opaqueWireText.Length <= ChunkMaxChars)
                return PublishSingleEvent(live, blindTagHex64, opaqueWireText, timeoutMs);

            int total = (opaqueWireText.Length + ChunkMaxChars - 1) / ChunkMaxChars;
            if (total > 64) return false;
            string cid = Pc3Engine.ToHex(AesGcmNative.RandomBytes(4));
            bool allOk = true;
            var latch = new CountdownEvent(total);
            for (int ci = 0; ci < total; ci++)
            {
                int idx = ci;
                int start = idx * ChunkMaxChars;
                int len = Math.Min(ChunkMaxChars, opaqueWireText.Length - start);
                string chunkStr = "~C4:" + cid + ":" + idx + ":" + total + ":" + opaqueWireText.Substring(start, len);
                ThreadPool.QueueUserWorkItem(_ =>
                {
                    bool ok = PublishSingleEvent(live, blindTagHex64, chunkStr, Math.Max(3000, timeoutMs));
                    if (!ok) ok = PublishSingleEvent(live, blindTagHex64, chunkStr, Math.Max(3000, timeoutMs));
                    if (!ok) allOk = false;
                    latch.Signal();
                });
            }
            latch.Wait(Math.Max(6000, timeoutMs + total * 1200));
            return allOk && latch.CurrentCount == 0;
        }

        private bool PublishSingleEvent(List<RelaySlot> live, string blindTagHex64, string content, int timeoutMs)
        {
            string evId;
            string eventJson = BuildSignedBlindEvent(blindTagHex64, content, out evId);
            if (string.IsNullOrEmpty(eventJson)) return false;

            var waiter = new ManualResetEventSlim(false);
            _okWaiters[evId] = waiter;
            try
            {
                int sent = 0;
                for (int i = 0; i < live.Count; i++)
                {
                    if (SendWsText(live[i], eventJson)) sent++;
                }
                if (sent == 0) return false;
                return waiter.Wait(timeoutMs);
            }
            finally
            {
                ManualResetEventSlim dummy;
                _okWaiters.TryRemove(evId, out dummy);
                try { waiter.Dispose(); } catch { }
            }
        }

        private static string PadContentBucket(string content)
        {
            if (string.IsNullOrEmpty(content)) return "";
            int[] buckets = new int[] { 512, 1024, 2048, 4096, 8192, 16384 };
            int target = content.Length;
            for (int i = 0; i < buckets.Length; i++)
            {
                if (content.Length <= buckets[i]) { target = buckets[i]; break; }
            }
            if (target <= content.Length) return content;
            return content + new string(' ', target - content.Length);
        }

        private static string JsonEscape(string s)
        {
            var sb = new StringBuilder(s.Length + 16);
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                if (c == '"') sb.Append("\\\"");
                else if (c == '\\') sb.Append("\\\\");
                else if (c == '\n') sb.Append("\\n");
                else if (c == '\r') sb.Append("\\r");
                else if (c == '\t') sb.Append("\\t");
                else if (c == '\b') sb.Append("\\b");
                else if (c == '\f') sb.Append("\\f");
                else if (c < 0x20) sb.Append("\\u" + ((int)c).ToString("x4"));
                else sb.Append(c);
            }
            return sb.ToString();
        }

        public static string BuildSignedBlindEvent(string blindTagHex64, string content, out string eventIdHex)
        {
            eventIdHex = "";
            byte[] sk = AesGcmNative.RandomBytes(32);
            byte[] pubX = Secp256k1Schnorr.GetPublicKeyX(sk);
            string pubHex = Pc3Engine.ToHex(pubX);
            // NIP-59 metadata reduction: randomize created_at backwards by 0..900s (15 min) + bucket-pad content size
            byte[] jBytes = AesGcmNative.RandomBytes(2);
            long jitterSec = ((jBytes[0] << 8) | jBytes[1]) % 900;
            long createdAt = DateTimeOffset.UtcNow.ToUnixTimeSeconds() - jitterSec;
            string padded = PadContentBucket(content);
            string esc = JsonEscape(padded);

            // NIP-01 canonical preimage: [0,<pubkey>,<created_at>,<kind>,<tags>,<content>]
            string canonical = "[0,\"" + pubHex + "\"," + createdAt + "," + RelayEventKind + ",[[\"p\",\"" + blindTagHex64 + "\"]],\"" + esc + "\"]";
            byte[] idBytes;
            using (var sha = SHA256.Create()) idBytes = sha.ComputeHash(Encoding.UTF8.GetBytes(canonical));
            eventIdHex = Pc3Engine.ToHex(idBytes);

            byte[] sigBytes = Secp256k1Schnorr.SignBip340(sk, idBytes);
            string sigHex = Pc3Engine.ToHex(sigBytes);

            return "[\"EVENT\",{\"id\":\"" + eventIdHex + "\",\"pubkey\":\"" + pubHex + "\",\"created_at\":" + createdAt +
                   ",\"kind\":" + RelayEventKind + ",\"tags\":[[\"p\",\"" + blindTagHex64 + "\"]],\"content\":\"" + esc + "\",\"sig\":\"" + sigHex + "\"}]";
        }

        public void Dispose()
        {
            _running = false;
            CloseAllSlots();
        }
    }

    /// <summary>Pure-C# secp256k1 + BIP-340 Schnorr ephemeral signer (zero external libraries!).</summary>
    internal static class Secp256k1Schnorr
    {
        private static readonly BigInteger P = ParseHex("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F");
        private static readonly BigInteger N = ParseHex("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141");
        private static readonly BigInteger Gx = ParseHex("79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798");
        private static readonly BigInteger Gy = ParseHex("483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8");

        private static BigInteger ParseHex(string hex)
        {
            byte[] be = Pc3Engine.FromHex(hex);
            return FromBigEndianUnsigned(be);
        }

        private static BigInteger FromBigEndianUnsigned(byte[] be)
        {
            byte[] le = new byte[be.Length + 1];
            for (int i = 0; i < be.Length; i++) le[be.Length - 1 - i] = be[i];
            le[be.Length] = 0;
            return new BigInteger(le);
        }

        private static byte[] ToBigEndian32(BigInteger v)
        {
            byte[] le = v.ToByteArray();
            byte[] out32 = new byte[32];
            int len = Math.Min(32, le.Length);
            for (int i = 0; i < len; i++) out32[31 - i] = le[i];
            return out32;
        }

        private static BigInteger Mod(BigInteger a, BigInteger m)
        {
            BigInteger r = a % m;
            return r.Sign < 0 ? r + m : r;
        }

        private static BigInteger ModInv(BigInteger a, BigInteger m)
        {
            return BigInteger.ModPow(Mod(a, m), m - 2, m);
        }

        private struct Pt { public BigInteger X, Y; public bool Inf; }

        private static Pt PointDouble(Pt a)
        {
            if (a.Inf || a.Y.IsZero) return new Pt { Inf = true };
            BigInteger lam = Mod(3 * a.X * a.X * ModInv(2 * a.Y, P), P);
            BigInteger xr = Mod(lam * lam - 2 * a.X, P);
            BigInteger yr = Mod(lam * (a.X - xr) - a.Y, P);
            return new Pt { X = xr, Y = yr, Inf = false };
        }

        private static Pt PointAdd(Pt a, Pt b)
        {
            if (a.Inf) return b;
            if (b.Inf) return a;
            if (a.X == b.X)
            {
                if (a.Y == b.Y) return PointDouble(a);
                return new Pt { Inf = true };
            }
            BigInteger lam = Mod((b.Y - a.Y) * ModInv(b.X - a.X, P), P);
            BigInteger xr = Mod(lam * lam - a.X - b.X, P);
            BigInteger yr = Mod(lam * (a.X - xr) - a.Y, P);
            return new Pt { X = xr, Y = yr, Inf = false };
        }

        private static Pt ScalarMulG(BigInteger k)
        {
            Pt r = new Pt { Inf = true };
            Pt add = new Pt { X = Gx, Y = Gy, Inf = false };
            byte[] kb = ToBigEndian32(Mod(k, N));
            for (int i = 31; i >= 0; i--)
            {
                byte b = kb[i];
                for (int bit = 0; bit < 8; bit++)
                {
                    if ((b & (1 << bit)) != 0) r = PointAdd(r, add);
                    add = PointDouble(add);
                }
            }
            return r;
        }

        private static byte[] TaggedHash(string tag, byte[] msg)
        {
            using (var sha = SHA256.Create())
            {
                byte[] th = sha.ComputeHash(Encoding.ASCII.GetBytes(tag));
                byte[] buf = new byte[64 + msg.Length];
                Buffer.BlockCopy(th, 0, buf, 0, 32);
                Buffer.BlockCopy(th, 0, buf, 32, 32);
                Buffer.BlockCopy(msg, 0, buf, 64, msg.Length);
                return sha.ComputeHash(buf);
            }
        }

        public static byte[] GetPublicKeyX(byte[] sk32)
        {
            BigInteger d = Mod(FromBigEndianUnsigned(sk32), N);
            if (d.IsZero) d = BigInteger.One;
            Pt p = ScalarMulG(d);
            return ToBigEndian32(p.X);
        }

        public static byte[] SignBip340(byte[] sk32, byte[] msg32)
        {
            BigInteger d0 = Mod(FromBigEndianUnsigned(sk32), N);
            if (d0.IsZero) d0 = BigInteger.One;
            Pt Ppt = ScalarMulG(d0);
            BigInteger d = Ppt.Y.IsEven ? d0 : (N - d0);
            byte[] px = ToBigEndian32(Ppt.X);

            byte[] aux = AesGcmNative.RandomBytes(32);
            byte[] hAux = TaggedHash("BIP0340/aux", aux);
            byte[] dBytes = ToBigEndian32(d);
            byte[] t = new byte[32];
            for (int i = 0; i < 32; i++) t[i] = (byte)(dBytes[i] ^ hAux[i]);

            byte[] nonceIn = new byte[96];
            Buffer.BlockCopy(t, 0, nonceIn, 0, 32);
            Buffer.BlockCopy(px, 0, nonceIn, 32, 32);
            Buffer.BlockCopy(msg32, 0, nonceIn, 64, 32);
            BigInteger k0 = Mod(FromBigEndianUnsigned(TaggedHash("BIP0340/nonce", nonceIn)), N);
            if (k0.IsZero) k0 = BigInteger.One;

            Pt Rpt = ScalarMulG(k0);
            BigInteger k = Rpt.Y.IsEven ? k0 : (N - k0);
            byte[] rx = ToBigEndian32(Rpt.X);

            byte[] chIn = new byte[96];
            Buffer.BlockCopy(rx, 0, chIn, 0, 32);
            Buffer.BlockCopy(px, 0, chIn, 32, 32);
            Buffer.BlockCopy(msg32, 0, chIn, 64, 32);
            BigInteger e = Mod(FromBigEndianUnsigned(TaggedHash("BIP0340/challenge", chIn)), N);
            BigInteger s = Mod(k + e * d, N);

            byte[] sig = new byte[64];
            Buffer.BlockCopy(rx, 0, sig, 0, 32);
            Buffer.BlockCopy(ToBigEndian32(s), 0, sig, 32, 32);
            return sig;
        }
    }
}
