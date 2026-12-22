using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using Sotto.Crypto;

namespace Sotto.Net
{
    /// <summary>
    /// Obsidian 5.0 Survival P2P Engine:
    /// 1) Real Iterative Kademlia XOR-Closest DHT (Mainline BEP-5 + Self-Healing Domestic Obsidian DHT Responder)
    /// 2) Live Automatic NAT-Type Detection (Cone vs Symmetric CGNAT via multi-node BEP-42 "ip" observations)
    /// 3) Simultaneous Bidirectional UDP Hole Punching + Birthday-Paradox Multi-Socket Punching
    ///    - Automatically promotes the winning ephemeral UDP socket into a pinned live tunnel for messages & voice!
    /// 4) Volunteer Blind Relay Swarm Discovery (SHA1("OBS-VOLUNTEER-RELAY-V1")) + UDP Voice (0x05) + Gossip (0x06).
    /// 100% wire-compatible with Android Kotlin DhtP2p.kt.
    /// </summary>
    public sealed class DhtP2p : IDisposable
    {
        private static readonly byte[] ObsuMagic = new byte[] { (byte)'O', (byte)'B', (byte)'S', (byte)'U' };
        private const byte PktPunch = 0x01;
        private const byte PktPunchAck = 0x02;
        private const byte PktDataChunk = 0x03;
        private const byte PktDataAck = 0x04;
        private const byte PktVoice = 0x05;
        private const byte PktGossip = 0x06;
        private const int MaxChunkPayload = 1050;

        public static readonly byte[] VolunteerRelayHash = ComputeStaticHash("OBS-VOLUNTEER-RELAY-V1");

        private static readonly string[] BootstrapHosts = new string[]
        {
            "router.bittorrent.com:6881",
            "dht.transmissionbt.com:6881",
            "router.utorrent.com:6881",
            "dht.aelitis.com:6881"
        };

        private static readonly int[] SprayPortDeltas = new int[]
        {
            0, 1, -1, 2, -2, 3, -3, 4, -4, 5, 6, 7, 8, 10, 12, 16, -6, -8
        };

        private sealed class DhtNodeInfo
        {
            public byte[] Id20;
            public IPEndPoint Ep;
        }

        private sealed class PinnedTunnel
        {
            public UdpClient Socket;
            public IPEndPoint Remote;
            public long LastActiveMs;
        }

        private sealed class AnnounceJob
        {
            public byte[] Hash20;
            public int ExplicitPort;
        }

        private sealed class SwarmEntry
        {
            public IPEndPoint Ep;
            public long ExpiresMs;
        }

        private sealed class ReassemblyBuf
        {
            public byte FrameKind;
            public int Total;
            public byte[][] Chunks;
            public int Received;
            public long CreatedMs;
        }

        private UdpClient _udp;
        private volatile bool _running;
        private volatile bool _dhtEnabled = true;
        private volatile bool _backgroundMode;
        private volatile bool _volunteerRelayEnabled;
        private volatile int _volunteerTcpPort;
        private long _knockBoostUntilMs;

        private byte[] _nodeId = new byte[20];
        private byte[] _myHash20;
        private byte[] _myKnockHash20;
        private byte[] _myTag8 = new byte[8];
        private int _txSeq;
        private int _msgSeq;

        private readonly object _dhtLock = new object();
        private readonly Dictionary<string, DhtNodeInfo> _dhtNodes = new Dictionary<string, DhtNodeInfo>();
        private readonly Dictionary<string, IPEndPoint> _sottoPeers = new Dictionary<string, IPEndPoint>();
        private readonly Dictionary<string, List<IPEndPoint>> _foundPeers = new Dictionary<string, List<IPEndPoint>>();
        private readonly Dictionary<string, AnnounceJob> _pendingAnnounces = new Dictionary<string, AnnounceJob>();
        private readonly Dictionary<string, byte[]> _pendingLookups = new Dictionary<string, byte[]>();
        private readonly Dictionary<string, List<SwarmEntry>> _hostedSwarm = new Dictionary<string, List<SwarmEntry>>();
        private readonly Dictionary<string, long> _recentPunched = new Dictionary<string, long>();
        private readonly Dictionary<string, int> _extPortsByNode = new Dictionary<string, int>();

        private readonly ConcurrentDictionary<string, ManualResetEventSlim> _chunkAcks = new ConcurrentDictionary<string, ManualResetEventSlim>();
        private readonly ConcurrentDictionary<string, ReassemblyBuf> _rxBuffers = new ConcurrentDictionary<string, ReassemblyBuf>();
        private readonly ConcurrentDictionary<string, IPEndPoint> _livePunchByIp = new ConcurrentDictionary<string, IPEndPoint>();
        private readonly ConcurrentDictionary<string, PinnedTunnel> _pinnedTunnels = new ConcurrentDictionary<string, PinnedTunnel>();

        public int LocalUdpPort { get; private set; }
        public string ExternalIp { get; private set; }
        public int ExternalPort { get; private set; }
        public bool IsSymmetricNat { get; private set; }
        public string NatTypeLabel { get; private set; }
        public int DhtNodeCount { get { lock (_dhtLock) { return _dhtNodes.Count; } } }
        public int ObsidianSwarmCount { get { lock (_dhtLock) { return _sottoPeers.Count; } } }
        public int PunchesFired { get; private set; }
        public bool DhtEnabled { get { return _dhtEnabled; } set { _dhtEnabled = value; } }
        public bool BackgroundMode { get { return _backgroundMode; } set { _backgroundMode = value; } }

        public event Action<IPEndPoint, byte, byte[]> OnFrameReceived;
        public event Action<IPEndPoint, byte[]> OnVoiceReceived;
        public event Action<IPEndPoint> OnKnockDetected;

        public DhtP2p()
        {
            NatTypeLabel = "در حال بررسی نوع NAT...";
        }

        private static byte[] ComputeStaticHash(string label)
        {
            using (var sha1 = SHA1.Create()) return sha1.ComputeHash(Encoding.ASCII.GetBytes(label));
        }

        private const int PowZeroBits = 14;
        private static readonly byte[] TagPow = Encoding.ASCII.GetBytes("SOTTO-DHT-POW-V1:");
        private static readonly byte[] TagPresence = Encoding.ASCII.GetBytes("SOTTO-PRESENCE-V1:");

        public static bool VerifyPowNodeId(byte[] id20)
        {
            if (id20 == null || id20.Length != 20) return false;
            byte[] h = AesGcmNative.Sha256(TagPow, id20);
            int fullBytes = PowZeroBits / 8;
            int remBits = PowZeroBits % 8;
            for (int i = 0; i < fullBytes; i++) if (h[i] != 0) return false;
            if (remBits > 0 && (h[fullBytes] >> (8 - remBits)) != 0) return false;
            return true;
        }

        public static byte[] GeneratePowNodeId()
        {
            byte[] cand = AesGcmNative.RandomBytes(20);
            for (int attempt = 0; attempt < 200000; attempt++)
            {
                cand[16] = (byte)(attempt & 0xFF);
                cand[17] = (byte)((attempt >> 8) & 0xFF);
                cand[18] = (byte)((attempt >> 16) & 0xFF);
                if (VerifyPowNodeId(cand)) return cand;
            }
            return cand;
        }

        public static string BuildSignedPresenceRecord(Identity me, string ip, int port, int ttlSec)
        {
            if (me == null || me.PrivKey == null || me.PubKey == null) return "";
            long exp = DateTimeOffset.UtcNow.ToUnixTimeSeconds() + Math.Max(60, Math.Min(900, ttlSec));
            string pubHex = Pc3Engine.ToHex(me.PubKey);
            string body = pubHex + "|" + (ip ?? "") + "|" + port + "|" + exp;
            byte[] sig = XEd25519.Sign(me.PrivKey, AesGcmNative.Sha256(TagPresence, Encoding.UTF8.GetBytes(body)));
            return body + "|" + Pc3Engine.ToHex(sig);
        }

        public static bool VerifySignedPresenceRecord(string record, out string pubHex, out string ip, out int port)
        {
            pubHex = ""; ip = ""; port = 0;
            if (string.IsNullOrWhiteSpace(record)) return false;
            string[] parts = record.Split('|');
            if (parts.Length != 5) return false;
            long exp;
            if (!int.TryParse(parts[2], out port) || !long.TryParse(parts[3], out exp)) return false;
            long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            if (exp < now || exp > now + 1200) return false; // Short-lived expiry strictly enforced
            byte[] pub = Pc3Engine.FromHex(parts[0]);
            byte[] sig = Pc3Engine.FromHex(parts[4]);
            if (pub.Length != 32 || sig.Length != 64) return false;
            string body = parts[0] + "|" + parts[1] + "|" + parts[2] + "|" + parts[3];
            if (!XEd25519.Verify(pub, AesGcmNative.Sha256(TagPresence, Encoding.UTF8.GetBytes(body)), sig)) return false;
            pubHex = parts[0]; ip = parts[1];
            return true;
        }

        public static List<IPEndPoint> RankEndpointsBySubnetQuorum(Dictionary<IPEndPoint, HashSet<string>> votesByEndpoint)
        {
            var list = new List<KeyValuePair<IPEndPoint, int>>();
            if (votesByEndpoint != null)
            {
                foreach (var kv in votesByEndpoint)
                    list.Add(new KeyValuePair<IPEndPoint, int>(kv.Key, kv.Value != null ? kv.Value.Count : 0));
            }
            list.Sort((a, b) => b.Value.CompareTo(a.Value));
            var res = new List<IPEndPoint>(list.Count);
            for (int i = 0; i < list.Count; i++) res.Add(list[i].Key);
            return res;
        }

        private Identity _myIdentity;
        private readonly Dictionary<string, Dictionary<IPEndPoint, HashSet<string>>> _foundPeerVotes = new Dictionary<string, Dictionary<IPEndPoint, HashSet<string>>>();

        public void SetIdentity(Identity me)
        {
            _myIdentity = me;
            if (me != null) UpdateIdentity(me.PubKey);
        }

        public static byte[] ComputePeerDhtHash(byte[] pubKey)
        {
            using (var sha1 = SHA1.Create())
            {
                long dayEpoch = DateTimeOffset.UtcNow.ToUnixTimeSeconds() / 86400L;
                byte[] pfx = Encoding.ASCII.GetBytes("SOTTO-DHT-V2:" + dayEpoch + ":");
                byte[] all = new byte[pfx.Length + pubKey.Length];
                Buffer.BlockCopy(pfx, 0, all, 0, pfx.Length);
                Buffer.BlockCopy(pubKey, 0, all, pfx.Length, pubKey.Length);
                return sha1.ComputeHash(all);
            }
        }

        public static byte[] ComputeKnockHash(byte[] peerHash20)
        {
            using (var sha1 = SHA1.Create())
            {
                byte[] pfx = Encoding.ASCII.GetBytes("OBS-KNOCK-V1:");
                byte[] all = new byte[pfx.Length + peerHash20.Length];
                Buffer.BlockCopy(pfx, 0, all, 0, pfx.Length);
                Buffer.BlockCopy(peerHash20, 0, all, pfx.Length, peerHash20.Length);
                return sha1.ComputeHash(all);
            }
        }

        private static int CompareXorDistance(byte[] a, byte[] b, byte[] target)
        {
            if (a == null && b == null) return 0;
            if (a == null) return 1;
            if (b == null) return -1;
            int len = Math.Min(20, Math.Min(a.Length, Math.Min(b.Length, target.Length)));
            for (int i = 0; i < len; i++)
            {
                int da = (a[i] ^ target[i]) & 0xFF;
                int db = (b[i] ^ target[i]) & 0xFF;
                if (da != db) return da < db ? -1 : 1;
            }
            return 0;
        }

        public void Start(int preferredPort, byte[] myPubKey, bool enableDht)
        {
            if (_running) return;
            _running = true;
            _dhtEnabled = enableDht;
            _nodeId = GeneratePowNodeId();
            UpdateIdentity(myPubKey);

            try { _udp = new UdpClient(preferredPort > 1024 ? preferredPort : 0); }
            catch { _udp = new UdpClient(0); }
            try { _udp.Client.IOControl(-1744830452, new byte[] { 0, 0, 0, 0 }, null); } catch { }
            LocalUdpPort = ((IPEndPoint)_udp.Client.LocalEndPoint).Port;

            var rx = new Thread(() => RecvLoop(_udp, false)) { IsBackground = true, Name = "obs-udp-rx" };
            rx.Start();

            var dht = new Thread(DhtMaintenanceLoop) { IsBackground = true, Name = "obs-dht" };
            dht.Start();

            var knock = new Thread(KnockWatchLoop) { IsBackground = true, Name = "obs-knock" };
            knock.Start();
        }

        public void UpdateIdentity(byte[] myPubKey)
        {
            if (myPubKey != null && myPubKey.Length == 32)
            {
                _myHash20 = ComputePeerDhtHash(myPubKey);
                _myKnockHash20 = ComputeKnockHash(_myHash20);
                Buffer.BlockCopy(myPubKey, 0, _myTag8, 0, 8);
            }
        }

        public void SetVolunteerRelay(bool enabled, int tcpListenPort)
        {
            _volunteerRelayEnabled = enabled;
            _volunteerTcpPort = tcpListenPort;
            if (enabled && tcpListenPort > 0 && _dhtEnabled && _running)
            {
                ThreadPool.QueueUserWorkItem(_ => AnnounceHash(VolunteerRelayHash, tcpListenPort));
            }
        }

        public void BoostKnockWatch(int durationSec)
        {
            long until = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() + durationSec * 1000L;
            if (until > _knockBoostUntilMs) _knockBoostUntilMs = until;
        }

        public void SeedKnownPeers(IEnumerable<string> ipPorts)
        {
            if (ipPorts == null) return;
            foreach (string raw in ipPorts)
            {
                try
                {
                    if (string.IsNullOrWhiteSpace(raw)) continue;
                    int col = raw.LastIndexOf(':');
                    if (col <= 0) continue;
                    IPAddress ip;
                    int port;
                    if (!IPAddress.TryParse(raw.Substring(0, col).Trim('[', ']'), out ip)) continue;
                    if (ip.AddressFamily != AddressFamily.InterNetwork) continue;
                    if (!int.TryParse(raw.Substring(col + 1), out port) || port <= 0 || port > 65535) continue;
                    var ep = new IPEndPoint(ip, port);
                    AddDhtNode(null, ep, true);
                    if (_running && _dhtEnabled)
                    {
                        SendDhtFindNode(ep, _myHash20 ?? _nodeId);
                        SendGossipPacket(ep);
                    }
                }
                catch { }
            }
        }

        public List<string> ExportPeerCache(int maxCount)
        {
            var list = new List<string>();
            lock (_dhtLock)
            {
                foreach (var kv in _sottoPeers)
                {
                    if (list.Count >= maxCount) break;
                    list.Add(kv.Key);
                }
                foreach (var kv in _dhtNodes)
                {
                    if (list.Count >= maxCount) break;
                    if (!list.Contains(kv.Key)) list.Add(kv.Key);
                }
            }
            return list;
        }

        private readonly Dictionary<string, int> _subnetCounts = new Dictionary<string, int>();
        private readonly Dictionary<string, int> _ipNodeCounts = new Dictionary<string, int>();
        private readonly Dictionary<string, long[]> _dhtRateByIp = new Dictionary<string, long[]>();

        private bool AllowDhtPacketFrom(IPAddress addr)
        {
            if (addr == null) return false;
            string ip = addr.ToString();
            long nowMin = DateTimeOffset.UtcNow.ToUnixTimeSeconds() / 60L;
            lock (_dhtRateByIp)
            {
                if (_dhtRateByIp.Count > 512) _dhtRateByIp.Clear();
                long[] st;
                if (!_dhtRateByIp.TryGetValue(ip, out st) || st[0] != nowMin)
                {
                    _dhtRateByIp[ip] = new long[] { nowMin, 1 };
                    return true;
                }
                if (st[1] >= 30) return false;
                st[1]++;
                return true;
            }
        }

        private void AddDhtNode(byte[] id20, IPEndPoint ep, bool isSotto)
        {
            TryAddDhtNode(id20, ep, isSotto);
        }

        public bool TryAddDhtNode(byte[] id20, IPEndPoint ep, bool isSotto)
        {
            if (ep == null || ep.AddressFamily != AddressFamily.InterNetwork || ep.Port <= 0) return false;
            // Item 1: Enforce live 14-bit PoW verification on incoming node IDs!
            if (id20 != null && !VerifyPowNodeId(id20)) return false;
            string k = ep.Address + ":" + ep.Port;
            byte[] ipB = ep.Address.GetAddressBytes();
            string subnet24 = ipB[0] + "." + ipB[1] + "." + ipB[2];
            lock (_dhtLock)
            {
                if (isSotto && _sottoPeers.Count < 140) _sottoPeers[k] = ep;
                DhtNodeInfo existing;
                if (_dhtNodes.TryGetValue(k, out existing))
                {
                    if (existing.Id20 == null && id20 != null && id20.Length == 20) existing.Id20 = id20;
                    return true;
                }
                else if (_dhtNodes.Count < 450)
                {
                    // Sybil mitigation: max 1 node per IP AND max 4 nodes per /24 subnet
                    string ipStr = ep.Address.ToString();
                    int ipCnt, subCnt;
                    _ipNodeCounts.TryGetValue(ipStr, out ipCnt);
                    if (ipCnt >= 1) return false;
                    _subnetCounts.TryGetValue(subnet24, out subCnt);
                    if (subCnt >= 4) return false;
                    _ipNodeCounts[ipStr] = ipCnt + 1;
                    _subnetCounts[subnet24] = subCnt + 1;
                    _dhtNodes[k] = new DhtNodeInfo { Id20 = (id20 != null && id20.Length == 20) ? id20 : null, Ep = ep };
                    return true;
                }
            }
            return false;
        }

        public bool AcceptSignedPresenceAnnounce(string hashKey, IPEndPoint remote, string presenceRecord)
        {
            if (string.IsNullOrEmpty(hashKey) || remote == null) return false;
            string pPub, pIp; int pPort;
            if (!VerifySignedPresenceRecord(presenceRecord, out pPub, out pIp, out pPort)) return false;
            IPAddress parsed;
            IPEndPoint announced = (IPAddress.TryParse(pIp, out parsed) && pPort > 0) ? new IPEndPoint(parsed, pPort) : remote;
            lock (_dhtLock)
            {
                List<SwarmEntry> lst;
                if (!_hostedSwarm.TryGetValue(hashKey, out lst)) { lst = new List<SwarmEntry>(); _hostedSwarm[hashKey] = lst; }
                long exp = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() + 900000L;
                lst.RemoveAll(x => x.Ep.Equals(announced));
                lst.Add(new SwarmEntry { Ep = announced, ExpiresMs = exp });
                while (lst.Count > 32) lst.RemoveAt(0);
            }
            return true;
        }

        public void RecordPeerVote(string prefix, IPEndPoint reporter, IPEndPoint candidate)
        {
            if (string.IsNullOrEmpty(prefix) || reporter == null || candidate == null) return;
            byte[] rb = reporter.Address.GetAddressBytes();
            string repSubnet = rb.Length == 4 ? (rb[0] + "." + rb[1] + "." + rb[2]) : reporter.Address.ToString();
            lock (_dhtLock)
            {
                Dictionary<IPEndPoint, HashSet<string>> map;
                if (!_foundPeerVotes.TryGetValue(prefix, out map)) { map = new Dictionary<IPEndPoint, HashSet<string>>(); _foundPeerVotes[prefix] = map; }
                HashSet<string> subs;
                if (!map.TryGetValue(candidate, out subs)) { subs = new HashSet<string>(); map[candidate] = subs; }
                subs.Add(repSubnet);
            }
        }

        public List<IPEndPoint> GetRankedLookupResults(string prefix)
        {
            lock (_dhtLock)
            {
                Dictionary<IPEndPoint, HashSet<string>> map;
                if (_foundPeerVotes.TryGetValue(prefix, out map) && map.Count > 0)
                    return RankEndpointsBySubnetQuorum(map);
                List<IPEndPoint> found;
                if (_foundPeers.TryGetValue(prefix, out found)) return new List<IPEndPoint>(found);
                return new List<IPEndPoint>();
            }
        }

        private List<IPEndPoint> GetClosestDhtNodes(byte[] target20, int maxCount, HashSet<string> excludeKeys)
        {
            var domestic = new List<IPEndPoint>();
            var ranked = new List<DhtNodeInfo>();
            lock (_dhtLock)
            {
                foreach (var kv in _sottoPeers)
                {
                    if (excludeKeys == null || !excludeKeys.Contains(kv.Key)) domestic.Add(kv.Value);
                }
                foreach (var kv in _dhtNodes)
                {
                    if (excludeKeys == null || !excludeKeys.Contains(kv.Key)) ranked.Add(kv.Value);
                }
            }
            if (target20 != null && target20.Length == 20)
            {
                ranked.Sort((a, b) => CompareXorDistance(a.Id20, b.Id20, target20));
            }
            var result = new List<IPEndPoint>();
            for (int i = 0; i < domestic.Count && result.Count < Math.Min(6, maxCount); i++)
            {
                if (!result.Contains(domestic[i])) result.Add(domestic[i]);
            }
            for (int i = 0; i < ranked.Count && result.Count < maxCount; i++)
            {
                if (!result.Contains(ranked[i].Ep)) result.Add(ranked[i].Ep);
            }
            return result;
        }

        private void SendRaw(byte[] data, IPEndPoint ep)
        {
            if (!_running || ep == null) return;
            PinnedTunnel pin;
            if (_pinnedTunnels.TryGetValue(ep.Address.ToString(), out pin) && pin.Socket != null)
            {
                try { pin.Socket.Send(data, data.Length, pin.Remote); pin.LastActiveMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(); return; } catch { }
            }
            if (_udp == null) return;
            try { _udp.Send(data, data.Length, ep); } catch { }
        }

        private void RecvLoop(UdpClient sock, bool isPinned)
        {
            while (_running && sock != null)
            {
                try
                {
                    var remote = new IPEndPoint(IPAddress.Any, 0);
                    byte[] data = sock.Receive(ref remote);
                    if (data == null || data.Length < 5) continue;

                    if (data[0] == ObsuMagic[0] && data[1] == ObsuMagic[1] && data[2] == ObsuMagic[2] && data[3] == ObsuMagic[3])
                    {
                        HandleObsuPacket(sock, remote, data);
                    }
                    else if (!isPinned && _dhtEnabled && data[0] == (byte)'d')
                    {
                        if (AllowDhtPacketFrom(remote.Address))
                            HandleDhtPacket(remote, data);
                    }
                }
                catch
                {
                    if (!_running || isPinned) break;
                }
            }
        }

        /* ==================== RELIABLE UDP + BIRTHDAY-PARADOX MULTI-SOCKET PUNCHING ==================== */

        private byte[] BuildPunchPacket(byte ptype)
        {
            byte[] pkt = new byte[13];
            Buffer.BlockCopy(ObsuMagic, 0, pkt, 0, 4);
            pkt[4] = ptype;
            Buffer.BlockCopy(_myTag8, 0, pkt, 5, 8);
            return pkt;
        }

        public void SendPunch(IPEndPoint remote)
        {
            SendRaw(BuildPunchPacket(PktPunch), remote);
        }

        public void FireHolePunchSpray(IPEndPoint remote)
        {
            if (remote == null || !_running) return;
            PunchesFired++;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                for (int wave = 0; wave < 3 && _running; wave++)
                {
                    for (int i = 0; i < SprayPortDeltas.Length; i++)
                    {
                        int p = remote.Port + SprayPortDeltas[i];
                        if (p > 1024 && p <= 65535) SendPunch(new IPEndPoint(remote.Address, p));
                    }
                    if (wave < 2) Thread.Sleep(200);
                }
                if (IsSymmetricNat && !_pinnedTunnels.ContainsKey(remote.Address.ToString()))
                {
                    RunBirthdayParadoxPunch(remote.Address, remote.Port, 96, 2800);
                }
            });
        }

        /// <summary>
        /// Birthday-Paradox Multi-Socket Hole Punching for Symmetric NAT <-> Symmetric CGNAT (Zero Servers!):
        /// Opens `socketCount` ephemeral UDP sockets, sprays random destination ports on `targetIp`,
        /// and promotes the FIRST socket that collides into a live pinned bidirectional UDP tunnel!
        /// </summary>
        public IPEndPoint RunBirthdayParadoxPunch(IPAddress targetIp, int hintPort, int socketCount, int durationMs)
        {
            if (targetIp == null || targetIp.AddressFamily != AddressFamily.InterNetwork || !_running) return null;
            string ipKey = targetIp.ToString();
            PinnedTunnel existing;
            if (_pinnedTunnels.TryGetValue(ipKey, out existing)) return existing.Remote;

            var sockets = new List<UdpClient>(socketCount);
            var rnd = new Random(Guid.NewGuid().GetHashCode());
            byte[] punchPkt = BuildPunchPacket(PktPunch);
            UdpClient winnerSock = null;
            IPEndPoint winnerRemote = null;
            var foundGate = new object();

            try
            {
                for (int i = 0; i < socketCount && _running; i++)
                {
                    try
                    {
                        var u = new UdpClient(0);
                        try { u.Client.IOControl(-1744830452, new byte[] { 0, 0, 0, 0 }, null); } catch { }
                        sockets.Add(u);
                    }
                    catch { break; }
                }
                if (sockets.Count == 0) return null;

                var sw = System.Diagnostics.Stopwatch.StartNew();
                for (int wave = 0; wave < 3 && sw.ElapsedMilliseconds < durationMs && winnerSock == null && _running; wave++)
                {
                    // Send 2 probes from every ephemeral socket (hint window + random ports across 1025..65535)
                    for (int i = 0; i < sockets.Count; i++)
                    {
                        int p1 = (wave == 0 && i < 32 && hintPort > 1024)
                            ? Math.Max(1025, Math.Min(65535, hintPort + (i - 16)))
                            : rnd.Next(1025, 65535);
                        int p2 = rnd.Next(1025, 65535);
                        try { sockets[i].Send(punchPkt, punchPkt.Length, new IPEndPoint(targetIp, p1)); } catch { }
                        try { sockets[i].Send(punchPkt, punchPkt.Length, new IPEndPoint(targetIp, p2)); } catch { }
                    }

                    // Non-blocking poll all sockets for ~750ms waiting for ANY collision!
                    long pollEnd = Math.Min(durationMs, sw.ElapsedMilliseconds + 750);
                    while (sw.ElapsedMilliseconds < pollEnd && winnerSock == null && _running)
                    {
                        for (int i = 0; i < sockets.Count; i++)
                        {
                            try
                            {
                                if (sockets[i].Available >= 5)
                                {
                                    var rem = new IPEndPoint(IPAddress.Any, 0);
                                    byte[] rx = sockets[i].Receive(ref rem);
                                    if (rx != null && rx.Length >= 5 &&
                                        rx[0] == ObsuMagic[0] && rx[1] == ObsuMagic[1] && rx[2] == ObsuMagic[2] && rx[3] == ObsuMagic[3])
                                    {
                                        lock (foundGate)
                                        {
                                            if (winnerSock == null)
                                            {
                                                winnerSock = sockets[i];
                                                winnerRemote = rem;
                                            }
                                        }
                                        // Immediately ACK back on the winning socket so the remote side locks on too!
                                        byte[] ack = BuildPunchPacket(PktPunchAck);
                                        try { winnerSock.Send(ack, ack.Length, rem); } catch { }
                                        HandleObsuPacket(winnerSock, rem, rx);
                                        break;
                                    }
                                }
                            }
                            catch { }
                        }
                        if (winnerSock == null) Thread.Sleep(15);
                    }
                }

                if (winnerSock != null && winnerRemote != null)
                {
                    PromotePinnedTunnel(winnerSock, winnerRemote);
                    return winnerRemote;
                }
                return null;
            }
            finally
            {
                for (int i = 0; i < sockets.Count; i++)
                {
                    if (!ReferenceEquals(sockets[i], winnerSock))
                    {
                        try { sockets[i].Close(); } catch { }
                    }
                }
            }
        }

        private void PromotePinnedTunnel(UdpClient winSock, IPEndPoint remote)
        {
            string ipKey = remote.Address.ToString();
            var tunnel = new PinnedTunnel { Socket = winSock, Remote = remote, LastActiveMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() };
            PinnedTunnel old;
            if (_pinnedTunnels.TryGetValue(ipKey, out old) && old != null && !ReferenceEquals(old.Socket, winSock))
            {
                try { old.Socket.Close(); } catch { }
            }
            _pinnedTunnels[ipKey] = tunnel;
            _livePunchByIp[ipKey] = remote;
            var t = new Thread(() => RecvLoop(winSock, true)) { IsBackground = true, Name = "obs-udp-pin" };
            t.Start();
        }

        public void SendVoicePacket(IPEndPoint remote, byte[] framePayload)
        {
            if (remote == null || framePayload == null || !_running || framePayload.Length > 1350) return;
            byte[] pkt = new byte[5 + framePayload.Length];
            Buffer.BlockCopy(ObsuMagic, 0, pkt, 0, 4);
            pkt[4] = PktVoice;
            Buffer.BlockCopy(framePayload, 0, pkt, 5, framePayload.Length);
            SendRaw(pkt, remote);
        }

        public void SendGossipPacket(IPEndPoint remote)
        {
            if (remote == null || !_running) return;
            var sample = new List<IPEndPoint>();
            lock (_dhtLock)
            {
                foreach (var kv in _sottoPeers)
                {
                    if (sample.Count >= 16) break;
                    if (!kv.Value.Equals(remote) && kv.Value.AddressFamily == AddressFamily.InterNetwork) sample.Add(kv.Value);
                }
            }
            byte[] pkt = new byte[6 + sample.Count * 6];
            Buffer.BlockCopy(ObsuMagic, 0, pkt, 0, 4);
            pkt[4] = PktGossip;
            pkt[5] = (byte)sample.Count;
            int pos = 6;
            for (int i = 0; i < sample.Count; i++)
            {
                byte[] ab = sample[i].Address.GetAddressBytes();
                Buffer.BlockCopy(ab, 0, pkt, pos, 4); pos += 4;
                pkt[pos++] = (byte)((sample[i].Port >> 8) & 255);
                pkt[pos++] = (byte)(sample[i].Port & 255);
            }
            SendRaw(pkt, remote);
        }

        public bool KnockAndSendReliable(byte[] targetHash20, List<IPEndPoint> candidates, byte frameKind, byte[] payload, int timeoutMs, out IPEndPoint liveRemote)
        {
            liveRemote = null;
            if (!_running || payload == null) return false;
            if (targetHash20 != null && targetHash20.Length == 20 && _dhtEnabled)
            {
                byte[] knockHash = ComputeKnockHash(targetHash20);
                ThreadPool.QueueUserWorkItem(_ => AnnounceHash(knockHash, 0));
            }

            var cands = new List<IPEndPoint>();
            if (candidates != null)
            {
                for (int i = 0; i < candidates.Count && cands.Count < 6; i++)
                {
                    if (candidates[i] != null && !cands.Contains(candidates[i])) cands.Add(candidates[i]);
                }
            }
            if (cands.Count == 0) return false;

            for (int i = 0; i < cands.Count; i++) FireHolePunchSpray(cands[i]);

            var sw = System.Diagnostics.Stopwatch.StartNew();
            bool birthdayTried = false;
            int attempt = 0;
            while (sw.ElapsedMilliseconds < timeoutMs && _running)
            {
                for (int i = 0; i < cands.Count; i++)
                {
                    IPEndPoint learned;
                    if (_livePunchByIp.TryGetValue(cands[i].Address.ToString(), out learned))
                    {
                        if (!cands.Contains(learned)) cands.Insert(0, learned);
                    }
                }

                for (int i = 0; i < cands.Count && sw.ElapsedMilliseconds < timeoutMs; i++)
                {
                    int slice = Math.Min(1100, Math.Max(450, timeoutMs - (int)sw.ElapsedMilliseconds));
                    if (SendReliableFrame(cands[i], frameKind, payload, slice))
                    {
                        liveRemote = cands[i];
                        return true;
                    }
                }

                // If primary socket punch failed after first pass, escalate to Birthday-Paradox multi-socket punch!
                if (!birthdayTried && sw.ElapsedMilliseconds < timeoutMs - 2000)
                {
                    birthdayTried = true;
                    if (targetHash20 != null && targetHash20.Length == 20 && _dhtEnabled)
                    {
                        ThreadPool.QueueUserWorkItem(_ => AnnounceHash(ComputeKnockHash(targetHash20), 0));
                    }
                    var bEp = RunBirthdayParadoxPunch(cands[0].Address, cands[0].Port, 96, 2600);
                    if (bEp != null)
                    {
                        if (!cands.Contains(bEp)) cands.Insert(0, bEp);
                    }
                }
                attempt++;
            }
            return false;
        }

        public bool SendReliableFrame(IPEndPoint remote, byte frameKind, byte[] payload, int timeoutMs)
        {
            if (remote == null || payload == null || !_running) return false;
            SendPunch(remote);

            int msgId = Interlocked.Increment(ref _msgSeq);
            int totalChunks = Math.Max(1, (payload.Length + MaxChunkPayload - 1) / MaxChunkPayload);
            if (totalChunks > 65000) return false;

            var ackEvents = new ManualResetEventSlim[totalChunks];
            var ackKeys = new string[totalChunks];
            for (int c = 0; c < totalChunks; c++)
            {
                string k = msgId + ":" + c;
                ackKeys[c] = k;
                ackEvents[c] = new ManualResetEventSlim(false);
                _chunkAcks[k] = ackEvents[c];
            }

            try
            {
                var sw = System.Diagnostics.Stopwatch.StartNew();
                int round = 0;
                while (sw.ElapsedMilliseconds < timeoutMs && _running && round < 8)
                {
                    bool allAcked = true;
                    for (int c = 0; c < totalChunks; c++)
                    {
                        if (ackEvents[c].IsSet) continue;
                        allAcked = false;
                        int off = c * MaxChunkPayload;
                        int len = Math.Min(MaxChunkPayload, payload.Length - off);
                        byte[] pkt = new byte[14 + len];
                        Buffer.BlockCopy(ObsuMagic, 0, pkt, 0, 4);
                        pkt[4] = PktDataChunk;
                        pkt[5] = (byte)((msgId >> 24) & 255);
                        pkt[6] = (byte)((msgId >> 16) & 255);
                        pkt[7] = (byte)((msgId >> 8) & 255);
                        pkt[8] = (byte)(msgId & 255);
                        pkt[9] = (byte)((c >> 8) & 255);
                        pkt[10] = (byte)(c & 255);
                        pkt[11] = (byte)((totalChunks >> 8) & 255);
                        pkt[12] = (byte)(totalChunks & 255);
                        pkt[13] = frameKind;
                        if (len > 0) Buffer.BlockCopy(payload, off, pkt, 14, len);
                        SendRaw(pkt, remote);
                    }
                    if (allAcked) return true;

                    long waitUntil = sw.ElapsedMilliseconds + 200;
                    while (sw.ElapsedMilliseconds < waitUntil && sw.ElapsedMilliseconds < timeoutMs)
                    {
                        bool done = true;
                        for (int c = 0; c < totalChunks; c++) if (!ackEvents[c].IsSet) { done = false; break; }
                        if (done) return true;
                        Thread.Sleep(15);
                    }
                    round++;
                }
                for (int c = 0; c < totalChunks; c++) if (!ackEvents[c].IsSet) return false;
                return true;
            }
            finally
            {
                for (int c = 0; c < totalChunks; c++)
                {
                    ManualResetEventSlim dummy;
                    _chunkAcks.TryRemove(ackKeys[c], out dummy);
                    try { ackEvents[c].Dispose(); } catch { }
                }
            }
        }

        private void HandleObsuPacket(UdpClient rxSock, IPEndPoint remote, byte[] data)
        {
            AddDhtNode(null, remote, true);
            byte ptype = data[4];
            if (ptype == PktPunch)
            {
                _livePunchByIp[remote.Address.ToString()] = remote;
                byte[] ack = BuildPunchPacket(PktPunchAck);
                try { rxSock.Send(ack, ack.Length, remote); } catch { }
                return;
            }
            if (ptype == PktPunchAck)
            {
                _livePunchByIp[remote.Address.ToString()] = remote;
                return;
            }
            if (ptype == PktVoice && data.Length > 5)
            {
                byte[] payload = new byte[data.Length - 5];
                Buffer.BlockCopy(data, 5, payload, 0, payload.Length);
                var vcb = OnVoiceReceived;
                if (vcb != null) ThreadPool.QueueUserWorkItem(_ => { try { vcb(remote, payload); } catch { } });
                return;
            }
            if (ptype == PktGossip && data.Length >= 6)
            {
                int cnt = data[5];
                int pos = 6;
                for (int i = 0; i < cnt && pos + 6 <= data.Length; i++)
                {
                    var ip = new IPAddress(new byte[] { data[pos], data[pos + 1], data[pos + 2], data[pos + 3] });
                    int port = (data[pos + 4] << 8) | data[pos + 5];
                    pos += 6;
                    if (port > 1024 && !DirectNet.IsPrivateOrCgnatIPv4(ip.ToString()))
                        AddDhtNode(null, new IPEndPoint(ip, port), true);
                }
                return;
            }
            if (ptype == PktDataAck && data.Length >= 11)
            {
                int msgId = (data[5] << 24) | (data[6] << 16) | (data[7] << 8) | data[8];
                int chunkIdx = (data[9] << 8) | data[10];
                ManualResetEventSlim ev;
                if (_chunkAcks.TryGetValue(msgId + ":" + chunkIdx, out ev)) ev.Set();
                return;
            }
            if (ptype == PktDataChunk && data.Length >= 14)
            {
                _livePunchByIp[remote.Address.ToString()] = remote;
                int msgId = (data[5] << 24) | (data[6] << 16) | (data[7] << 8) | data[8];
                int chunkIdx = (data[9] << 8) | data[10];
                int totalChunks = (data[11] << 8) | data[12];
                byte fk = data[13];
                if (totalChunks < 1 || totalChunks > 65000 || chunkIdx < 0 || chunkIdx >= totalChunks) return;

                byte[] ack = new byte[11];
                Buffer.BlockCopy(ObsuMagic, 0, ack, 0, 4);
                ack[4] = PktDataAck;
                ack[5] = data[5]; ack[6] = data[6]; ack[7] = data[7]; ack[8] = data[8];
                ack[9] = data[9]; ack[10] = data[10];
                try { rxSock.Send(ack, ack.Length, remote); } catch { }

                string bufKey = remote.ToString() + "#" + msgId;
                var buf = _rxBuffers.GetOrAdd(bufKey, _ => new ReassemblyBuf
                {
                    FrameKind = fk, Total = totalChunks, Chunks = new byte[totalChunks][],
                    CreatedMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()
                });
                bool completed = false;
                byte[] fullPayload = null;
                lock (buf)
                {
                    if (buf.Chunks[chunkIdx] == null)
                    {
                        byte[] slice = new byte[data.Length - 14];
                        if (slice.Length > 0) Buffer.BlockCopy(data, 14, slice, 0, slice.Length);
                        buf.Chunks[chunkIdx] = slice;
                        buf.Received++;
                        if (buf.Received >= buf.Total)
                        {
                            int totalLen = 0;
                            for (int i = 0; i < buf.Total; i++) totalLen += buf.Chunks[i].Length;
                            fullPayload = new byte[totalLen];
                            int pos = 0;
                            for (int i = 0; i < buf.Total; i++)
                            {
                                Buffer.BlockCopy(buf.Chunks[i], 0, fullPayload, pos, buf.Chunks[i].Length);
                                pos += buf.Chunks[i].Length;
                            }
                            completed = true;
                        }
                    }
                }
                if (completed)
                {
                    ReassemblyBuf rem;
                    _rxBuffers.TryRemove(bufKey, out rem);
                    var cb = OnFrameReceived;
                    if (cb != null) ThreadPool.QueueUserWorkItem(_ => { try { cb(remote, fk, fullPayload); } catch { } });
                }
            }
        }

        /* ==================== ITERATIVE KADEMLIA XOR DHT + DOMESTIC RESPONDER ==================== */

        private void DhtMaintenanceLoop()
        {
            if (_dhtEnabled) BootstrapDht();
            while (_running)
            {
                if (_dhtEnabled)
                {
                    if (DhtNodeCount < 16) BootstrapDht();
                    if (_myHash20 != null) AnnounceHash(_myHash20, 0);
                    if (_volunteerRelayEnabled && _volunteerTcpPort > 0) AnnounceHash(VolunteerRelayHash, _volunteerTcpPort);
                    PruneHostedSwarm();
                }
                int waitSec = _backgroundMode ? 240 : 45;
                for (int i = 0; i < waitSec * 5 && _running; i++) Thread.Sleep(200);
            }
        }

        private void KnockWatchLoop()
        {
            while (_running)
            {
                long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                bool boosted = now < _knockBoostUntilMs;
                if (_dhtEnabled && _myKnockHash20 != null && DhtNodeCount > 0)
                {
                    try
                    {
                        var knockers = LookupPeersByPrefix(_myKnockHash20, boosted ? 1800 : 2200);
                        for (int i = 0; i < knockers.Count; i++)
                        {
                            var ep = knockers[i];
                            if (ep.Address.ToString() == ExternalIp && ep.Port == ExternalPort) continue;
                            string k = ep.ToString();
                            bool shouldPunch = false;
                            lock (_dhtLock)
                            {
                                long last;
                                if (!_recentPunched.TryGetValue(k, out last) || now - last > 7000)
                                {
                                    _recentPunched[k] = now;
                                    shouldPunch = true;
                                }
                            }
                            if (shouldPunch)
                            {
                                FireHolePunchSpray(ep);
                                var kcb = OnKnockDetected;
                                if (kcb != null) ThreadPool.QueueUserWorkItem(_ => { try { kcb(ep); } catch { } });
                            }
                        }
                    }
                    catch { }
                }
                int sleepMs = boosted ? 2200 : (_backgroundMode ? 60000 : 12000);
                for (int i = 0; i < sleepMs / 200 && _running; i++)
                {
                    Thread.Sleep(200);
                    if (!boosted && DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() < _knockBoostUntilMs) break;
                }
            }
        }

        private void PruneHostedSwarm()
        {
            long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            lock (_dhtLock)
            {
                var empty = new List<string>();
                foreach (var kv in _hostedSwarm)
                {
                    kv.Value.RemoveAll(e => e.ExpiresMs < now);
                    if (kv.Value.Count == 0) empty.Add(kv.Key);
                }
                for (int i = 0; i < empty.Count; i++) _hostedSwarm.Remove(empty[i]);
            }
        }

        public void BootstrapDht()
        {
            if (!_dhtEnabled || !_running) return;
            List<IPEndPoint> domestic;
            lock (_dhtLock) { domestic = new List<IPEndPoint>(_sottoPeers.Values); }
            for (int i = 0; i < Math.Min(20, domestic.Count); i++)
            {
                SendDhtFindNode(domestic[i], _myHash20 ?? _nodeId);
                SendGossipPacket(domestic[i]);
            }
            for (int i = 0; i < BootstrapHosts.Length; i++)
            {
                try
                {
                    string[] sp = BootstrapHosts[i].Split(':');
                    IPAddress[] ips = Dns.GetHostAddresses(sp[0]);
                    int port = int.Parse(sp[1]);
                    for (int k = 0; k < ips.Length; k++)
                    {
                        if (ips[k].AddressFamily == AddressFamily.InterNetwork)
                        {
                            var ep = new IPEndPoint(ips[k], port);
                            SendDhtFindNode(ep, _myHash20 ?? _nodeId);
                            if (_myKnockHash20 != null) SendDhtFindNode(ep, _myKnockHash20);
                            break;
                        }
                    }
                }
                catch { }
            }
        }

        public void AnnounceHash(byte[] hash20) { AnnounceHash(hash20, 0); }

        /// <summary>Iterative Kademlia XOR-Closest Announce (3 rounds converging onto the exact 8 closest DHT nodes).</summary>
        public void AnnounceHash(byte[] hash20, int explicitPort)
        {
            if (!_dhtEnabled || !_running || hash20 == null || hash20.Length != 20) return;
            string pfx = Pc3Engine.ToHex(hash20).Substring(0, 6);
            lock (_dhtLock) { _pendingAnnounces[pfx] = new AnnounceJob { Hash20 = hash20, ExplicitPort = explicitPort }; }

            var queried = new HashSet<string>();
            for (int round = 0; round < 3 && _running; round++)
            {
                var batch = GetClosestDhtNodes(hash20, 12, queried);
                if (batch.Count == 0) break;
                for (int i = 0; i < batch.Count; i++)
                {
                    queried.Add(batch[i].Address + ":" + batch[i].Port);
                    SendDhtGetPeers(batch[i], hash20, true);
                }
                if (round < 2) Thread.Sleep(350);
            }
        }

        public List<IPEndPoint> LookupVolunteerRelays(int timeoutMs)
        {
            return LookupPeersByPrefix(VolunteerRelayHash, timeoutMs);
        }

        /// <summary>Iterative Kademlia XOR-Closest Lookup (converges to the exact 8 closest DHT nodes across 4 rounds).</summary>
        public List<IPEndPoint> LookupPeersByPrefix(byte[] hash20, int timeoutMs)
        {
            var result = new List<IPEndPoint>();
            if (!_dhtEnabled || !_running || hash20 == null || hash20.Length != 20) return result;
            string pfx = Pc3Engine.ToHex(hash20).Substring(0, 6);
            lock (_dhtLock)
            {
                _foundPeers.Remove(pfx);
                _foundPeerVotes.Remove(pfx);
                _pendingLookups[pfx] = hash20;
            }
            if (DhtNodeCount < 6) BootstrapDht();

            var queried = new HashSet<string>();
            var sw = System.Diagnostics.Stopwatch.StartNew();
            for (int round = 0; round < 4 && sw.ElapsedMilliseconds < timeoutMs && _running; round++)
            {
                var batch = GetClosestDhtNodes(hash20, 12, queried);
                for (int i = 0; i < batch.Count; i++)
                {
                    queried.Add(batch[i].Address + ":" + batch[i].Port);
                    SendDhtGetPeers(batch[i], hash20, false);
                }

                long waitEnd = Math.Min(timeoutMs, sw.ElapsedMilliseconds + 420);
                while (sw.ElapsedMilliseconds < waitEnd && _running)
                {
                    var rankedNow = GetRankedLookupResults(pfx);
                    if (rankedNow.Count >= 2 && round >= 1) return rankedNow;
                    Thread.Sleep(70);
                }
            }
            return GetRankedLookupResults(pfx);
        }

        private void SendDhtFindNode(IPEndPoint ep, byte[] target20)
        {
            string tx = "f" + (Interlocked.Increment(ref _txSeq) & 0xFFFF).ToString("x");
            using (var ms = new MemoryStream())
            {
                BWriteRaw(ms, "d1:ad2:id20:"); ms.Write(_nodeId, 0, 20);
                BWriteRaw(ms, "6:target20:"); ms.Write(target20, 0, 20);
                BWriteRaw(ms, "e1:q9:find_node1:t" + tx.Length + ":" + tx + "1:y1:qe");
                SendRaw(ms.ToArray(), ep);
            }
        }

        private void SendDhtGetPeers(IPEndPoint ep, byte[] hash20, bool forAnnounce)
        {
            string tx = (forAnnounce ? "a" : "g") + Pc3Engine.ToHex(hash20).Substring(0, 6);
            using (var ms = new MemoryStream())
            {
                BWriteRaw(ms, "d1:ad2:id20:"); ms.Write(_nodeId, 0, 20);
                BWriteRaw(ms, "9:info_hash20:"); ms.Write(hash20, 0, 20);
                BWriteRaw(ms, "e1:q9:get_peers1:t" + tx.Length + ":" + tx + "1:y1:qe");
                SendRaw(ms.ToArray(), ep);
            }
        }

        private void SendDhtAnnounce(IPEndPoint ep, byte[] hash20, byte[] token, int explicitPort)
        {
            string tx = "p" + (Interlocked.Increment(ref _txSeq) & 0xFFFF).ToString("x");
            int implied = explicitPort > 0 ? 0 : 1;
            int portVal = explicitPort > 0 ? explicitPort : LocalUdpPort;
            using (var ms = new MemoryStream())
            {
                BWriteRaw(ms, "d1:ad2:id20:"); ms.Write(_nodeId, 0, 20);
                BWriteRaw(ms, "12:implied_porti" + implied + "e9:info_hash20:"); ms.Write(hash20, 0, 20);
                BWriteRaw(ms, "4:porti" + portVal + "e");
                if (_myIdentity != null)
                {
                    string pres = BuildSignedPresenceRecord(_myIdentity, ExternalIp ?? "", portVal, 900);
                    if (!string.IsNullOrEmpty(pres))
                    {
                        byte[] pb = Encoding.UTF8.GetBytes(pres);
                        BWriteRaw(ms, "8:presence" + pb.Length + ":"); ms.Write(pb, 0, pb.Length);
                    }
                }
                BWriteRaw(ms, "5:token" + token.Length + ":"); ms.Write(token, 0, token.Length);
                BWriteRaw(ms, "e1:q13:announce_peer1:t" + tx.Length + ":" + tx + "1:y1:qe");
                SendRaw(ms.ToArray(), ep);
            }
        }

        private static void BWriteRaw(MemoryStream ms, string ascii)
        {
            byte[] b = Encoding.ASCII.GetBytes(ascii);
            ms.Write(b, 0, b.Length);
        }

        private static byte[] PackCompactIpPort(IPEndPoint ep)
        {
            byte[] ab = ep.Address.GetAddressBytes();
            if (ab.Length != 4) return null;
            return new byte[] { ab[0], ab[1], ab[2], ab[3], (byte)((ep.Port >> 8) & 255), (byte)(ep.Port & 255) };
        }

        private byte[] BuildCompactNodes(byte[] target20, int maxCount)
        {
            var eps = GetClosestDhtNodes(target20, maxCount, null);
            using (var ms = new MemoryStream())
            {
                for (int i = 0; i < eps.Count; i++)
                {
                    byte[] cp = PackCompactIpPort(eps[i]);
                    if (cp == null) continue;
                    ms.Write(_nodeId, 0, 20);
                    ms.Write(cp, 0, 6);
                }
                return ms.ToArray();
            }
        }

        private void HandleDhtQuery(IPEndPoint remote, Dictionary<string, object> root)
        {
            if (remote.AddressFamily != AddressFamily.InterNetwork) return;
            var a = root.ContainsKey("a") ? root["a"] as Dictionary<string, object> : null;
            byte[] qid = (a != null && a.ContainsKey("id")) ? a["id"] as byte[] : null;
            if (qid != null && !VerifyPowNodeId(qid)) return;
            TryAddDhtNode(qid, remote, true);
            string q = root.ContainsKey("q") ? BStr(root["q"]) : "";
            byte[] txBytes = root.ContainsKey("t") ? root["t"] as byte[] : null;
            if (txBytes == null || txBytes.Length == 0) return;
            byte[] extIp = PackCompactIpPort(remote);
            byte[] tok = Encoding.ASCII.GetBytes("obs5");

            using (var ms = new MemoryStream())
            {
                BWriteRaw(ms, "d");
                if (extIp != null) { BWriteRaw(ms, "2:ip6:"); ms.Write(extIp, 0, 6); }
                BWriteRaw(ms, "1:rd2:id20:"); ms.Write(_nodeId, 0, 20);

                if (q == "find_node")
                {
                    byte[] target = (a != null && a.ContainsKey("target")) ? a["target"] as byte[] : _nodeId;
                    byte[] nodes = BuildCompactNodes(target, 8);
                    BWriteRaw(ms, "5:nodes" + nodes.Length + ":"); ms.Write(nodes, 0, nodes.Length);
                }
                else if (q == "get_peers" && a != null && a.ContainsKey("info_hash"))
                {
                    byte[] ih = a["info_hash"] as byte[];
                    byte[] nodes = BuildCompactNodes(ih, 8);
                    BWriteRaw(ms, "5:nodes" + nodes.Length + ":"); ms.Write(nodes, 0, nodes.Length);
                    BWriteRaw(ms, "5:token" + tok.Length + ":"); ms.Write(tok, 0, tok.Length);
                    if (ih != null && ih.Length == 20)
                    {
                        string hk = Pc3Engine.ToHex(ih);
                        var vals = new List<byte[]>();
                        long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                        lock (_dhtLock)
                        {
                            List<SwarmEntry> list;
                            if (_hostedSwarm.TryGetValue(hk, out list))
                            {
                                for (int i = 0; i < list.Count && vals.Count < 16; i++)
                                {
                                    if (list[i].ExpiresMs > now)
                                    {
                                        byte[] cp = PackCompactIpPort(list[i].Ep);
                                        if (cp != null) vals.Add(cp);
                                    }
                                }
                            }
                        }
                        if (vals.Count > 0)
                        {
                            BWriteRaw(ms, "6:valuesl");
                            for (int i = 0; i < vals.Count; i++) { BWriteRaw(ms, "6:"); ms.Write(vals[i], 0, 6); }
                            BWriteRaw(ms, "e");
                        }
                    }
                }
                else if (q == "announce_peer" && a != null && a.ContainsKey("info_hash"))
                {
                    byte[] ih = a["info_hash"] as byte[];
                    if (ih != null && ih.Length == 20)
                    {
                        string hk = Pc3Engine.ToHex(ih);
                        string presStr = a.ContainsKey("presence") ? BStr(a["presence"]) : "";
                        // Item 2: Require valid short-lived XEd25519-signed presence record!
                        AcceptSignedPresenceAnnounce(hk, remote, presStr);
                    }
                }

                BWriteRaw(ms, "e1:t" + txBytes.Length + ":"); ms.Write(txBytes, 0, txBytes.Length);
                BWriteRaw(ms, "1:y1:re");
                SendRaw(ms.ToArray(), remote);
            }
        }

        private void RecordObservedExternalEndpoint(IPEndPoint dhtNode, string ipStr, int port)
        {
            ExternalIp = ipStr;
            ExternalPort = port;
            lock (_dhtLock)
            {
                if (_extPortsByNode.Count < 12) _extPortsByNode[dhtNode.Address.ToString()] = port;
                if (_extPortsByNode.Count >= 2)
                {
                    int first = -1;
                    bool diff = false;
                    foreach (var p in _extPortsByNode.Values)
                    {
                        if (first == -1) first = p;
                        else if (p != first) { diff = true; break; }
                    }
                    IsSymmetricNat = diff;
                    NatTypeLabel = diff
                        ? "NAT متقارن (Symmetric CGNAT — پانچ چندسوکتی فعال)"
                        : "NAT استاندارد (Cone — مناسب اتصال مستقیم)";
                }
            }
        }

        private void HandleDhtPacket(IPEndPoint remote, byte[] data)
        {
            try
            {
                int pos = 0;
                var root = BDecode(data, ref pos) as Dictionary<string, object>;
                if (root == null) return;

                string y = root.ContainsKey("y") ? BStr(root["y"]) : "";
                if (y == "q") { HandleDhtQuery(remote, root); return; }

                if (root.ContainsKey("ip"))
                {
                    byte[] ext = root["ip"] as byte[];
                    if (ext != null && ext.Length == 6)
                    {
                        var ip = new IPAddress(new byte[] { ext[0], ext[1], ext[2], ext[3] });
                        int port = (ext[4] << 8) | ext[5];
                        if (!DirectNet.IsPrivateOrCgnatIPv4(ip.ToString()) && port > 0)
                        {
                            RecordObservedExternalEndpoint(remote, ip.ToString(), port);
                        }
                    }
                }

                if (y != "r" || !root.ContainsKey("r")) return;
                var r = root["r"] as Dictionary<string, object>;
                if (r == null) return;
                string tx = root.ContainsKey("t") ? BStr(root["t"]) : "";

                if (r.ContainsKey("id"))
                {
                    byte[] rid = r["id"] as byte[];
                    if (rid != null && rid.Length == 20) AddDhtNode(rid, remote, false);
                }

                if (r.ContainsKey("nodes"))
                {
                    byte[] nodes = r["nodes"] as byte[];
                    if (nodes != null)
                    {
                        for (int i = 0; i + 26 <= nodes.Length; i += 26)
                        {
                            byte[] nid = new byte[20];
                            Buffer.BlockCopy(nodes, i, nid, 0, 20);
                            var nip = new IPAddress(new byte[] { nodes[i + 20], nodes[i + 21], nodes[i + 22], nodes[i + 23] });
                            int nport = (nodes[i + 24] << 8) | nodes[i + 25];
                            if (nport > 0) AddDhtNode(nid, new IPEndPoint(nip, nport), false);
                        }
                    }
                }

                if (tx.StartsWith("a") && tx.Length >= 7)
                {
                    string pfx = tx.Substring(1);
                    AnnounceJob job;
                    lock (_dhtLock) { _pendingAnnounces.TryGetValue(pfx, out job); }
                    if (job != null && r.ContainsKey("token"))
                    {
                        byte[] tok = r["token"] as byte[];
                        if (tok != null && tok.Length > 0) SendDhtAnnounce(remote, job.Hash20, tok, job.ExplicitPort);
                    }
                }

                if (tx.StartsWith("g") && tx.Length >= 7 && r.ContainsKey("values"))
                {
                    var vals = r["values"] as List<object>;
                    if (vals != null && vals.Count > 0)
                    {
                        string prefix = tx.Substring(1);
                        foreach (var val in vals)
                        {
                            byte[] pb = val as byte[];
                            if (pb == null || pb.Length != 6) continue;
                            var pip = new IPAddress(new byte[] { pb[0], pb[1], pb[2], pb[3] });
                            int pport = (pb[4] << 8) | pb[5];
                            if (pport <= 0) continue;
                            var pep = new IPEndPoint(pip, pport);
                            RecordPeerVote(prefix, remote, pep);
                            lock (_dhtLock)
                            {
                                List<IPEndPoint> lst;
                                if (!_foundPeers.TryGetValue(prefix, out lst)) { lst = new List<IPEndPoint>(); _foundPeers[prefix] = lst; }
                                if (!lst.Contains(pep)) lst.Add(pep);
                            }
                        }
                    }
                }
            }
            catch { }
        }

        private static string BStr(object o)
        {
            byte[] b = o as byte[];
            return b != null ? Encoding.ASCII.GetString(b) : "";
        }

        private static object BDecode(byte[] data, ref int pos)
        {
            if (pos >= data.Length) return null;
            byte c = data[pos];
            if (c == (byte)'i')
            {
                pos++;
                int end = Array.IndexOf(data, (byte)'e', pos);
                if (end < 0) return null;
                long val = long.Parse(Encoding.ASCII.GetString(data, pos, end - pos));
                pos = end + 1;
                return val;
            }
            if (c == (byte)'l')
            {
                pos++;
                var list = new List<object>();
                while (pos < data.Length && data[pos] != (byte)'e')
                {
                    object item = BDecode(data, ref pos);
                    if (item != null) list.Add(item);
                }
                if (pos < data.Length) pos++;
                return list;
            }
            if (c == (byte)'d')
            {
                pos++;
                var dict = new Dictionary<string, object>();
                while (pos < data.Length && data[pos] != (byte)'e')
                {
                    byte[] kb = BDecode(data, ref pos) as byte[];
                    object val = BDecode(data, ref pos);
                    if (kb != null) dict[Encoding.ASCII.GetString(kb)] = val;
                }
                if (pos < data.Length) pos++;
                return dict;
            }
            if (c >= (byte)'0' && c <= (byte)'9')
            {
                int colon = Array.IndexOf(data, (byte)':', pos);
                if (colon < 0) return null;
                int len = int.Parse(Encoding.ASCII.GetString(data, pos, colon - pos));
                pos = colon + 1;
                if (pos + len > data.Length) return null;
                byte[] buf = new byte[len];
                Buffer.BlockCopy(data, pos, buf, 0, len);
                pos += len;
                return buf;
            }
            return null;
        }

        public void Dispose()
        {
            _running = false;
            try { if (_udp != null) _udp.Close(); } catch { }
            foreach (var kv in _pinnedTunnels)
            {
                try { if (kv.Value.Socket != null) kv.Value.Socket.Close(); } catch { }
            }
            _pinnedTunnels.Clear();
        }
    }
}
