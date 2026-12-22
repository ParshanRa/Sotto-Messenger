using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

namespace SottoBridge
{
    /// <summary>
    /// Standalone Zero-Knowledge Personal Bridge for Windows (home PC or Windows VPS).
    /// Enforces X25519 Challenge-Response ownership proof before binding a mailbox,
    /// plus pre-auth DoS caps (connection limits, frame size limits, read timeouts, rate limits)
    /// and quantized metadata expiry.
    /// Usage: SottoBridge.exe [--port 48295] [--secret MY_SECRET]
    /// </summary>
    public static class Program
    {
        private const byte FrameBridgeRegister = 0x10;
        private const byte FrameBridgeRoute = 0x11;
        private const byte FrameBridgeAck = 0x12;
        private const byte FrameBridgeChallenge = 0x13;
        private const byte FrameBridgeAuth = 0x14;

        private const int MaxTotalConnections = 128;
        private const int MaxConnectionsPerIp = 8;
        private const int MaxPreAuthFrameBytes = 16 * 1024;
        private const int MaxAuthFrameBytes = 25 * 1024 * 1024;
        private const int PreAuthTimeoutMs = 10000;

        private static readonly object Gate = new object();
        private static readonly Dictionary<string, TcpClient> ByPub = new Dictionary<string, TcpClient>();
        private static readonly Dictionary<string, string> TagToPub = new Dictionary<string, string>();
        private static readonly Dictionary<string, List<Dictionary<string, object>>> Mailbox = new Dictionary<string, List<Dictionary<string, object>>>();
        private static readonly Dictionary<TcpClient, object> WriteLocks = new Dictionary<TcpClient, object>();
        private static readonly Dictionary<string, int> IpConnCounts = new Dictionary<string, int>();
        private static int _totalConns = 0;
        private static string _secret = "";

        public static void Main(string[] args)
        {
            Console.OutputEncoding = Encoding.UTF8;
            int port = 48295;
            bool extraStealthPorts = true;
            for (int i = 0; i < args.Length; i++)
            {
                if (args[i] == "--port" && i + 1 < args.Length) int.TryParse(args[++i], out port);
                else if (args[i] == "--secret" && i + 1 < args.Length) _secret = args[++i];
                else if (args[i] == "--no-extra-ports") extraStealthPorts = false;
            }

            TcpListener listener = StartDualListener(port);
            var extraListeners = new List<int>();
            if (extraStealthPorts)
            {
                int[] stealth = new int[] { 443, 53 };
                for (int si = 0; si < stealth.Length; si++)
                {
                    int sp = stealth[si];
                    if (sp == port) continue;
                    try
                    {
                        TcpListener ex = StartDualListener(sp);
                        extraListeners.Add(sp);
                        var at = new Thread(() => AcceptLoop(ex)) { IsBackground = true };
                        at.Start();
                    }
                    catch { }
                }
            }

            Console.WriteLine("============================================================");
            Console.WriteLine("  SottoBridge — Zero-Knowledge Personal Bridge & Mailbox");
            Console.WriteLine("  Primary Port: " + port + " | Stealth TCP Ports: " + (extraListeners.Count > 0 ? string.Join(", ", extraListeners.ConvertAll(x => x.ToString()).ToArray()) : "none"));
            Console.WriteLine("  Secret: " + (string.IsNullOrEmpty(_secret) ? "OFF" : "ON") + " | Challenge-Response Auth: ON");
            Console.WriteLine("============================================================");

            AcceptLoop(listener);
        }

        private static TcpListener StartDualListener(int port)
        {
            try
            {
                var l = new TcpListener(IPAddress.IPv6Any, port);
                l.Server.DualMode = true;
                l.Start(64);
                return l;
            }
            catch
            {
                var l = new TcpListener(IPAddress.Any, port);
                l.Start(64);
                return l;
            }
        }

        private static void AcceptLoop(TcpListener listener)
        {
            while (true)
            {
                try
                {
                    TcpClient cli = listener.AcceptTcpClient();
                    string ip = "unknown";
                    var rep = cli.Client.RemoteEndPoint as IPEndPoint;
                    if (rep != null) ip = rep.Address.ToString();

                    bool allow = false;
                    lock (Gate)
                    {
                        int ipCnt;
                        IpConnCounts.TryGetValue(ip, out ipCnt);
                        if (_totalConns < MaxTotalConnections && ipCnt < MaxConnectionsPerIp)
                        {
                            _totalConns++;
                            IpConnCounts[ip] = ipCnt + 1;
                            allow = true;
                        }
                    }
                    if (!allow) { try { cli.Close(); } catch { } continue; }

                    cli.NoDelay = true;
                    var t = new Thread(() => HandleClient(cli, ip)) { IsBackground = true };
                    t.Start();
                }
                catch { Thread.Sleep(100); }
            }
        }

        private static void HandleClient(TcpClient cli, string remoteIp)
        {
            var json = new JavaScriptSerializer { MaxJsonLength = MaxAuthFrameBytes };
            string myPub = "";
            byte[] chalPriv = null;
            string chalNonceHex = null;
            string pendingPub = null;
            string pendingTag = null;
            long rateWindowSec = 0;
            int framesInSec = 0;

            try
            {
                cli.ReceiveTimeout = PreAuthTimeoutMs;
                NetworkStream ns = cli.GetStream();
                while (cli.Connected)
                {
                    bool authed = !string.IsNullOrEmpty(myPub);
                    int maxLen = authed ? MaxAuthFrameBytes : MaxPreAuthFrameBytes;
                    byte kind;
                    byte[] payload = ReadFrame(ns, maxLen, out kind);
                    if (payload == null) break;

                    long nowSec = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                    if (nowSec != rateWindowSec) { rateWindowSec = nowSec; framesInSec = 0; }
                    if (++framesInSec > 60) break;

                    if (kind == FrameBridgeRegister)
                    {
                        var reg = json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(payload));
                        if (reg == null) break;
                        string sec = reg.ContainsKey("sec") ? Convert.ToString(reg["sec"]) : "";
                        if (!string.IsNullOrEmpty(_secret) && !ConstantTimeEquals(Encoding.UTF8.GetBytes(sec), Encoding.UTF8.GetBytes(_secret)))
                        {
                            SendJson(cli, json, FrameBridgeAck, new Dictionary<string, object> { { "ok", false }, { "err", "رمز گره شخصی اشتباه است" } });
                            break;
                        }
                        string pub = (reg.ContainsKey("pub") ? Convert.ToString(reg["pub"]) : "").ToLowerInvariant();
                        if (pub.Length != 64) break;
                        string tag = (reg.ContainsKey("tag") ? Convert.ToString(reg["tag"]) : pub.Substring(0, 8)).ToLowerInvariant();

                        // Issue cryptographic X25519 challenge-response before binding mailbox!
                        byte[] bPriv, bPub;
                        BridgeX25519.GenerateKeyPair(out bPriv, out bPub);
                        byte[] nonce = RandomBytes(32);
                        chalPriv = bPriv;
                        chalNonceHex = ToHex(nonce);
                        pendingPub = pub;
                        pendingTag = tag;
                        SendJson(cli, json, FrameBridgeChallenge, new Dictionary<string, object>
                        {
                            { "bpub", ToHex(bPub) },
                            { "nonce", chalNonceHex }
                        });
                    }
                    else if (kind == FrameBridgeAuth)
                    {
                        if (chalPriv == null || string.IsNullOrEmpty(chalNonceHex) || string.IsNullOrEmpty(pendingPub)) break;
                        var auth = json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(payload));
                        if (auth == null) break;
                        string proofHex = (auth.ContainsKey("proof") ? Convert.ToString(auth["proof"]) : "").ToLowerInvariant();
                        byte[] proofBytes = FromHex(proofHex);
                        byte[] peerPubBytes = FromHex(pendingPub);
                        if (proofBytes.Length != 32 || peerPubBytes.Length != 32) break;

                        byte[] ss = BridgeX25519.SharedSecret(chalPriv, peerPubBytes);
                        byte[] expected = ComputeAuthProof(ss, chalNonceHex, pendingPub);
                        chalPriv = null;
                        chalNonceHex = null;
                        if (!ConstantTimeEquals(proofBytes, expected))
                        {
                            SendJson(cli, json, FrameBridgeAck, new Dictionary<string, object> { { "ok", false }, { "err", "اثبات مالکیت کلید نامعتبر است" } });
                            break;
                        }

                        cli.ReceiveTimeout = 0; // Authenticated!
                        string pub = pendingPub;
                        string tag = pendingTag;
                        List<Dictionary<string, object>> queued = null;
                        lock (Gate)
                        {
                            TcpClient old;
                            if (ByPub.TryGetValue(pub, out old) && !ReferenceEquals(old, cli))
                            {
                                try { old.Close(); } catch { }
                            }
                            myPub = pub;
                            ByPub[pub] = cli;
                            TagToPub[tag] = pub;
                            if (Mailbox.TryGetValue(pub, out queued)) Mailbox.Remove(pub);
                        }
                        SendJson(cli, json, FrameBridgeAck, new Dictionary<string, object> { { "ok", true }, { "online", true }, { "tag", tag } });

                        if (queued != null)
                        {
                            long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                            for (int i = 0; i < queued.Count; i++)
                            {
                                long exp = queued[i].ContainsKey("exp") ? Convert.ToInt64(queued[i]["exp"]) : now + 1;
                                if (exp >= now) SendJson(cli, json, FrameBridgeRoute, queued[i]);
                            }
                        }
                    }
                    else if (kind == FrameBridgeRoute)
                    {
                        if (string.IsNullOrEmpty(myPub)) break;
                        var msg = json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(payload));
                        if (msg == null) continue;
                        string rawTo = (msg.ContainsKey("to") ? Convert.ToString(msg["to"]) : "").ToLowerInvariant();
                        int fk = msg.ContainsKey("fk") ? Convert.ToInt32(msg["fk"]) : 0;
                        string b64 = msg.ContainsKey("b64") ? Convert.ToString(msg["b64"]) : "";

                        string targetPub = "";
                        TcpClient targetSock = null;
                        lock (Gate)
                        {
                            if (rawTo.Length == 64) targetPub = rawTo;
                            else TagToPub.TryGetValue(rawTo, out targetPub);
                            if (!string.IsNullOrEmpty(targetPub)) ByPub.TryGetValue(targetPub, out targetSock);
                        }

                        // Quantize expiry to the hour for metadata reduction
                        long quantizedExp = ((DateTimeOffset.UtcNow.ToUnixTimeSeconds() / 3600L) * 3600L) + 7L * 24L * 3600L;
                        var routeObj = new Dictionary<string, object>
                        {
                            { "to", string.IsNullOrEmpty(targetPub) ? rawTo : targetPub },
                            { "from", myPub },
                            { "fk", fk },
                            { "b64", b64 },
                            { "exp", quantizedExp }
                        };

                        bool targetAlive = targetSock != null && targetSock.Connected;
                        if (targetAlive)
                        {
                            try { if (targetSock.Client.Poll(0, SelectMode.SelectRead) && targetSock.Client.Available == 0) targetAlive = false; }
                            catch { targetAlive = false; }
                        }
                        if (targetAlive)
                        {
                            SendJson(targetSock, json, FrameBridgeRoute, routeObj);
                            SendJson(cli, json, FrameBridgeAck, new Dictionary<string, object> { { "ok", true }, { "online", true }, { "delivered", true } });
                        }
                        else if (!string.IsNullOrEmpty(targetPub))
                        {
                            lock (Gate)
                            {
                                List<Dictionary<string, object>> q;
                                if (!Mailbox.TryGetValue(targetPub, out q)) { q = new List<Dictionary<string, object>>(); Mailbox[targetPub] = q; }
                                if (q.Count >= 250) q.RemoveAt(0);
                                q.Add(routeObj);
                            }
                            SendJson(cli, json, FrameBridgeAck, new Dictionary<string, object> { { "ok", true }, { "online", false }, { "queued", true } });
                        }
                        else
                        {
                            SendJson(cli, json, FrameBridgeAck, new Dictionary<string, object> { { "ok", false }, { "online", false }, { "err", "مخاطب هنوز به این گره شخصی متصل نشده است" } });
                        }
                    }
                }
            }
            catch { }
            finally
            {
                lock (Gate)
                {
                    TcpClient cur;
                    if (!string.IsNullOrEmpty(myPub) && ByPub.TryGetValue(myPub, out cur) && ReferenceEquals(cur, cli))
                        ByPub.Remove(myPub);
                    WriteLocks.Remove(cli);
                    _totalConns = Math.Max(0, _totalConns - 1);
                    int cnt;
                    if (IpConnCounts.TryGetValue(remoteIp, out cnt))
                    {
                        if (cnt <= 1) IpConnCounts.Remove(remoteIp);
                        else IpConnCounts[remoteIp] = cnt - 1;
                    }
                }
                try { cli.Close(); } catch { }
            }
        }

        private static byte[] ComputeAuthProof(byte[] sharedSecret, string nonceHex, string pubHex)
        {
            using (var hmac = new HMACSHA256(sharedSecret))
            {
                byte[] msg = Encoding.UTF8.GetBytes("SOTTO-BRIDGE-AUTH-V1|" + nonceHex + "|" + pubHex);
                return hmac.ComputeHash(msg);
            }
        }

        private static bool ConstantTimeEquals(byte[] a, byte[] b)
        {
            if (a == null || b == null || a.Length != b.Length) return false;
            int diff = 0;
            for (int i = 0; i < a.Length; i++) diff |= a[i] ^ b[i];
            return diff == 0;
        }

        private static byte[] RandomBytes(int n)
        {
            byte[] b = new byte[n];
            using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(b);
            return b;
        }

        private static string ToHex(byte[] b)
        {
            var sb = new StringBuilder(b.Length * 2);
            for (int i = 0; i < b.Length; i++) sb.Append(b[i].ToString("x2"));
            return sb.ToString();
        }

        private static byte[] FromHex(string s)
        {
            if (string.IsNullOrEmpty(s) || (s.Length & 1) == 1) return new byte[0];
            try
            {
                byte[] b = new byte[s.Length / 2];
                for (int i = 0; i < b.Length; i++) b[i] = Convert.ToByte(s.Substring(i * 2, 2), 16);
                return b;
            }
            catch { return new byte[0]; }
        }

        private static void SendJson(TcpClient cli, JavaScriptSerializer json, byte kind, Dictionary<string, object> obj)
        {
            byte[] payload = Encoding.UTF8.GetBytes(json.Serialize(obj));
            int total = 1 + payload.Length;
            byte[] buf = new byte[4 + total];
            buf[0] = (byte)((total >> 24) & 255);
            buf[1] = (byte)((total >> 16) & 255);
            buf[2] = (byte)((total >> 8) & 255);
            buf[3] = (byte)(total & 255);
            buf[4] = kind;
            Buffer.BlockCopy(payload, 0, buf, 5, payload.Length);
            object wlock;
            lock (Gate)
            {
                if (!WriteLocks.TryGetValue(cli, out wlock)) { wlock = new object(); WriteLocks[cli] = wlock; }
            }
            lock (wlock)
            {
                try { var ns = cli.GetStream(); ns.Write(buf, 0, buf.Length); ns.Flush(); } catch { }
            }
        }

        private static byte[] ReadFrame(NetworkStream ns, int maxLen, out byte kind)
        {
            kind = 0;
            byte[] hdr = ReadExact(ns, 4);
            if (hdr == null) return null;
            int total = (hdr[0] << 24) | (hdr[1] << 16) | (hdr[2] << 8) | hdr[3];
            if (total < 1 || total > maxLen) return null;
            byte[] body = ReadExact(ns, total);
            if (body == null) return null;
            kind = body[0];
            byte[] payload = new byte[total - 1];
            Buffer.BlockCopy(body, 1, payload, 0, payload.Length);
            return payload;
        }

        private static byte[] ReadExact(NetworkStream ns, int len)
        {
            byte[] buf = new byte[len];
            int got = 0;
            while (got < len)
            {
                int r = ns.Read(buf, got, len - got);
                if (r <= 0) return null;
                got += r;
            }
            return buf;
        }

        private static class BridgeX25519
        {
            private static readonly byte[] BasePoint = MakeBase();
            private static readonly long[] _121665 = Make121665();
            private static byte[] MakeBase() { byte[] b = new byte[32]; b[0] = 9; return b; }
            private static long[] Make121665() { long[] r = new long[16]; r[0] = 0xDB41; r[1] = 1; return r; }

            private static void Car(long[] o)
            {
                for (int i = 0; i < 16; i++)
                {
                    o[i] += 1L << 16;
                    long c = o[i] >> 16;
                    o[(i + 1) * (i < 15 ? 1 : 0)] += c - 1 + 37 * (c - 1) * (i == 15 ? 1 : 0);
                    o[i] -= c << 16;
                }
            }
            private static void Sel(long[] p, long[] q, int b)
            {
                long c = ~(b - 1);
                for (int i = 0; i < 16; i++) { long t = c & (p[i] ^ q[i]); p[i] ^= t; q[i] ^= t; }
            }
            private static void Pack(byte[] o, long[] n)
            {
                long[] m = new long[16], t = new long[16];
                for (int i = 0; i < 16; i++) t[i] = n[i];
                Car(t); Car(t); Car(t);
                for (int j = 0; j < 2; j++)
                {
                    m[0] = t[0] - 0xffed;
                    for (int i = 1; i < 15; i++) { m[i] = t[i] - 0xffff - ((m[i - 1] >> 16) & 1); m[i - 1] &= 0xffff; }
                    m[15] = t[15] - 0x7fff - ((m[14] >> 16) & 1);
                    int b = (int)((m[15] >> 16) & 1);
                    m[14] &= 0xffff;
                    Sel(t, m, 1 - b);
                }
                for (int i = 0; i < 16; i++) { o[2 * i] = (byte)(t[i] & 0xff); o[2 * i + 1] = (byte)((t[i] >> 8) & 0xff); }
            }
            private static void Unpack(long[] o, byte[] n)
            {
                for (int i = 0; i < 16; i++) o[i] = n[2 * i] + ((long)n[2 * i + 1] << 8);
                o[15] &= 0x7fff;
            }
            private static void A(long[] o, long[] a, long[] b) { for (int i = 0; i < 16; i++) o[i] = a[i] + b[i]; }
            private static void Z(long[] o, long[] a, long[] b) { for (int i = 0; i < 16; i++) o[i] = a[i] - b[i]; }
            private static void M(long[] o, long[] a, long[] b)
            {
                long[] t = new long[31];
                for (int i = 0; i < 16; i++) for (int j = 0; j < 16; j++) t[i + j] += a[i] * b[j];
                for (int i = 0; i < 15; i++) t[i] += 38 * t[i + 16];
                for (int i = 0; i < 16; i++) o[i] = t[i];
                Car(o); Car(o);
            }
            private static void S(long[] o, long[] a) { M(o, a, a); }
            private static void Inv(long[] o, long[] i)
            {
                long[] c = new long[16];
                for (int a = 0; a < 16; a++) c[a] = i[a];
                for (int a = 253; a >= 0; a--) { S(c, c); if (a != 2 && a != 4) M(c, c, i); }
                for (int a = 0; a < 16; a++) o[a] = c[a];
            }
            public static byte[] ScalarMult(byte[] scalar, byte[] point)
            {
                byte[] z = new byte[32]; Buffer.BlockCopy(scalar, 0, z, 0, 32);
                z[0] &= 248; z[31] &= 127; z[31] |= 64;
                long[] x = new long[16], a = new long[16], b = new long[16], c = new long[16], d = new long[16], e = new long[16], f = new long[16];
                Unpack(x, point);
                for (int i = 0; i < 16; i++) b[i] = x[i];
                a[0] = 1; d[0] = 1;
                for (int i = 254; i >= 0; i--)
                {
                    int r = (z[i >> 3] >> (i & 7)) & 1;
                    Sel(a, b, r); Sel(c, d, r);
                    A(e, a, c); Z(a, a, c); A(c, b, d); Z(b, b, d);
                    S(d, e); S(f, a); M(a, c, a); M(c, b, e);
                    A(e, a, c); Z(a, a, c); S(b, a); Z(c, d, f);
                    M(a, c, _121665); A(a, a, d); M(c, c, a); M(a, d, f); M(d, b, x); S(b, e);
                    Sel(a, b, r); Sel(c, d, r);
                }
                Inv(c, c); M(a, a, c);
                byte[] q = new byte[32]; Pack(q, a);
                return q;
            }
            public static void GenerateKeyPair(out byte[] priv, out byte[] pub)
            {
                priv = RandomBytes(32);
                pub = ScalarMult(priv, BasePoint);
            }
            public static byte[] SharedSecret(byte[] priv, byte[] peerPub)
            {
                byte[] ss = ScalarMult(priv, peerPub);
                int acc = 0;
                for (int i = 0; i < 32; i++) acc |= ss[i];
                if (acc == 0) throw new CryptographicException("Invalid peer key");
                return ss;
            }
        }
    }
}
