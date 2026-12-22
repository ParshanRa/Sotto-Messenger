using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using Sotto.Crypto;
using Sotto.Data;

namespace Sotto.Net
{
    public sealed class DiscoveredPeer
    {
        public string PubHex;
        public string Name;
        public string Ip;
        public int Port;
        public long SeenAt;
    }

    public sealed class CallEventArgs
    {
        public string PeerId;
        public string PeerName;
        public string CallId;
        public string Action; // ring, accept, reject, end
    }

    /// <summary>
    /// Dual-stack Direct Peer Node (IPv4 + IPv6 TCP + LAN UDP Auto-Discovery).
    /// Every message/file/control frame travels as pure Persian Ghazal/Prose encrypted with PC3.
    /// Live encrypted voice call PCM frames travel directly over the peer socket with AES-256-GCM.
    /// Zero intermediary servers, zero STUN/TURN.
    /// </summary>
    public sealed class PeerNode : IDisposable
    {
        public const int DiscoveryPort = 48292;
        private const byte FrameKindPersian = 0x00;
        private const byte FrameKindCallAudio = 0x01;
        private const byte FrameKindAutoHandshake = 0x02;
        private const byte FrameKindBlindDrop = 0x03;
        private const byte FrameKindKeepalive = 0x04;
        private const byte FrameBridgeRegister = 0x10;
        private const byte FrameBridgeRoute = 0x11;
        private const byte FrameBridgeAck = 0x12;
        private const byte FrameBridgeChallenge = 0x13;
        private const byte FrameBridgeAuth = 0x14;

        private const int MaxIncomingConns = 64;
        private const int MaxIncomingPerIp = 8;
        private const int MaxPreAuthFrameBytes = 64 * 1024;
        private const int MaxAuthFrameBytes = 40 * 1024 * 1024;
        private const int PreAuthTimeoutMs = 10000;
        private readonly object _dosLock = new object();
        private readonly Dictionary<string, int> _ipConnCounts = new Dictionary<string, int>();
        private int _totalIncomingConns = 0;

        private readonly LocalStore _store;
        private readonly JavaScriptSerializer _json;
        private readonly object _connLock = new object();
        private readonly Dictionary<string, TcpClient> _peers = new Dictionary<string, TcpClient>();
        private readonly Dictionary<string, IPEndPoint> _udpPeers = new Dictionary<string, IPEndPoint>();
        private readonly Dictionary<string, DiscoveredPeer> _nearby = new Dictionary<string, DiscoveredPeer>();
        private readonly object _callLock = new object();

        // Personal Bridge client state (outbound persistent TCP — works through 100% of CGNAT/4G!)
        private readonly object _bridgeLock = new object();
        private TcpClient _bridgeSock;
        private volatile bool _bridgeConnected;
        private string _bridgeStatus = "غیرفعال";
        private volatile bool _bridgeReconnectRequested;

        // Pending async handshake waiter (for Bridge & DHT/UDP ConnectByAddress!)
        private readonly object _hsWaitLock = new object();
        private ManualResetEventSlim _hsWaitEvent;
        private ContactRecord _hsWaitResult;
        private string _hsExpectedPubHex;
        private string _hsExpectedKeyHashHex;

        // Built-in Home Node Bridge server tables (when HomeNodeMode=true on port-forwarded PC!)
        private readonly object _homeBridgeLock = new object();
        private readonly Dictionary<string, TcpClient> _homeBridgeByPub = new Dictionary<string, TcpClient>();
        private readonly Dictionary<string, string> _homeBridgeTagToPub = new Dictionary<string, string>();
        private readonly Dictionary<string, List<Dictionary<string, object>>> _homeBridgeMailbox = new Dictionary<string, List<Dictionary<string, object>>>();

        public readonly DhtP2p Dht = new DhtP2p();
        public readonly BlindRelay Relay = new BlindRelay();
        private readonly Dictionary<string, long> _lastSyncSentMs = new Dictionary<string, long>();
        private readonly Dictionary<string, long> _lastPqSyncSentMs = new Dictionary<string, long>();
        private readonly Dictionary<string, long> _tcpFailUntilMs = new Dictionary<string, long>();
        private readonly Dictionary<string, long> _peerTypingUntilMs = new Dictionary<string, long>();
        private readonly Dictionary<string, long> _lastTypingSentMs = new Dictionary<string, long>();
        private readonly Dictionary<string, long> _peerOnlineUntilMs = new Dictionary<string, long>();
        private readonly HashSet<string> _peerExplicitOffline = new HashSet<string>();
        private readonly Dictionary<string, long> _lastReadSentMs = new Dictionary<string, long>();
        private readonly HashSet<string> _canceledMsgIds = new HashSet<string>();
        private readonly Dictionary<string, ManualResetEventSlim> _ackWaiters = new Dictionary<string, ManualResetEventSlim>();
        private readonly CallReplayGuard _callReplayGuard = new CallReplayGuard();

        public volatile string ActiveChatPeerId;

        public bool IsPeerTyping(string peerId)
        {
            if (string.IsNullOrEmpty(peerId)) return false;
            long until;
            lock (_peerTypingUntilMs) { if (!_peerTypingUntilMs.TryGetValue(peerId, out until)) return false; }
            return DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() < until;
        }

        public void CancelPendingMessage(string peerId, string msgId)
        {
            if (string.IsNullOrEmpty(msgId)) return;
            lock (_canceledMsgIds) { _canceledMsgIds.Add(msgId); }
            _store.RemoveMessage(msgId);
            if (OnMessageUpdated != null) OnMessageUpdated(peerId);
        }

        private bool IsMessageCanceled(string msgId)
        {
            if (string.IsNullOrEmpty(msgId)) return false;
            lock (_canceledMsgIds) { return _canceledMsgIds.Contains(msgId); }
        }

        private TcpListener _listener;
        private readonly List<TcpListener> _stealthListeners = new List<TcpListener>();
        private readonly List<int> _activeStealthPorts = new List<int>();
        private UdpClient _discListener;
        private volatile bool _running;
        private volatile bool _backgroundMode;
        private string _activeCallPeerId;
        private string _activeCallId;
        private byte[] _activeCallPeerPub;
        private byte[] _activeCallKey;
        private byte[] _activeCallFallbackKey;
        private uint _callTxSeq;

        public int ListenPort { get; private set; }
        public List<int> ActiveStealthPorts { get { return new List<int>(_activeStealthPorts); } }
        public NetProbeResult LastProbe { get; private set; }
        public bool IsBridgeConnected { get { return _bridgeConnected; } }
        public string BridgeStatus { get { return _bridgeStatus; } }
        public bool BackgroundMode
        {
            get { return _backgroundMode; }
            set { _backgroundMode = value; Dht.BackgroundMode = value; Relay.BackgroundMode = value; }
        }

        public event Action<MessageRecord> OnMessageReceived;
        public event Action<string> OnMessageUpdated;
        public event Action<ContactRecord> OnContactAdded;
        public event Action<DiscoveredPeer> OnPeerDiscovered;
        public event Action<CallEventArgs> OnCallSignal;
        public event Action<byte[]> OnCallAudioReceived;
        public event Action<string> OnPeerStatusChanged;

        public PeerNode(LocalStore store)
        {
            _store = store;
            _json = new JavaScriptSerializer { MaxJsonLength = 32 * 1024 * 1024 };
            Dht.OnFrameReceived += HandleUdpIncomingFrame;
            Dht.OnVoiceReceived += HandleUdpVoiceFrame;
            Relay.OnBlindContentReceived += HandleBlindRelayIncoming;
            Relay.OnStatusChanged += () => { if (OnPeerStatusChanged != null) OnPeerStatusChanged(""); };
        }

        private string GetMyPqEkB64()
        {
            if (_store.Me == null) return "";
            _store.Me.EnsurePqKeys();
            return Convert.ToBase64String(_store.Me.PqEk);
        }

        private SealedEnvelope SealSmart(byte[] peerPub, byte kind, byte[] plaintext, bool forcePqRekey)
        {
            string pid = Pc3Engine.ToHex(peerPub);
            var st = _store.GetOrCreatePc4State(pid);
            var env = Pc4Engine.SealForPeerSmart(_store.Me, peerPub, st, kind, plaintext, forcePqRekey);
            if (st != null && st.HasPeerPqEk) _store.Save();
            return env;
        }

        private void TryApplyPeerPqEk(ContactRecord c, Dictionary<string, object> obj)
        {
            if (c == null || obj == null || !obj.ContainsKey("pqek")) return;
            try
            {
                string b64 = Convert.ToString(obj["pqek"]);
                if (string.IsNullOrEmpty(b64)) return;
                byte[] ek = Convert.FromBase64String(b64);
                if (c.Pc4 == null) c.Pc4 = new Pc4SessionState();
                bool hadPrevPq = c.Pc4.HasPeerPqEk;
                string prevHex = c.Pc4.PeerPqEkHex;
                if (Pc4Engine.SetPeerPqEk(c.Pc4, ek))
                {
                    if (hadPrevPq && !string.Equals(prevHex, c.Pc4.PeerPqEkHex, StringComparison.OrdinalIgnoreCase))
                    {
                        c.KeyChangedWarning = true;
                        var warn = new MessageRecord
                        {
                            Id = "keychg_" + DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
                            PeerId = c.Id,
                            FromMe = false,
                            Kind = "text",
                            Body = "⚠️ کلید امنیتی این مخاطب تغییر کرده است. لطفاً کلمات ایمنی را در پروفایل مخاطب بررسی کنید.",
                            Timestamp = DateTimeOffset.UtcNow.ToUnixTimeSeconds(),
                            Delivered = true,
                            Acked = true
                        };
                        _store.AddMessage(warn);
                        if (OnMessageReceived != null) OnMessageReceived(warn);
                    }
                    _store.Save();
                    if (OnPeerStatusChanged != null) OnPeerStatusChanged(c.Id);
                }
            }
            catch { }
        }

        private void SendPqSyncAsync(byte[] peerPub, bool replyOnly)
        {
            if (_store.Me == null || peerPub == null || peerPub.Length != 32) return;
            string pid = Pc3Engine.ToHex(peerPub);
            long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            lock (_lastPqSyncSentMs)
            {
                long prev;
                if (_lastPqSyncSentMs.TryGetValue(pid, out prev) && now - prev < 4000) return;
                _lastPqSyncSentMs[pid] = now;
            }
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    var c = _store.FindContact(pid);
                    if (c == null || c.IsSelf) return;
                    var syncObj = new Dictionary<string, object>
                    {
                        { "t", "pq_sync" },
                        { "pqek", GetMyPqEkB64() },
                        { "reply", replyOnly }
                    };
                    byte[] pt = Encoding.UTF8.GetBytes(_json.Serialize(syncObj));
                    // If we know peer's PQ EK, seal with fresh PC4 HAS_PQ_CT epoch so both sides immediately become Post-Quantum Active!
                    var env = (c.Pc4 != null && c.Pc4.HasPeerPqEk)
                        ? SealSmart(peerPub, 1, pt, true)
                        : Pc3Engine.SealForPeer(_store.Me, peerPub, 1, pt);
                    DeliverFrameMultiPath(c, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText), null);
                }
                catch { }
            });
        }

        private bool IsPc3Replay(string wireText)
        {
            try
            {
                using (var sha = System.Security.Cryptography.SHA256.Create())
                {
                    string h = Convert.ToBase64String(sha.ComputeHash(Encoding.UTF8.GetBytes(wireText)));
                    return _store.CheckAndRecordPc3Hash(h);
                }
            }
            catch { }
            return false;
        }

        private bool OpenAndDispatchWire(string opaqueWireText, string remoteIp, IPEndPoint udpRemote, bool viaRelay)
        {
            if (_store.Me == null || string.IsNullOrEmpty(opaqueWireText)) return false;
            var res = Pc4Engine.OpenFromWireSmart(_store.Me, opaqueWireText, pid => _store.GetOrCreatePc4State(pid));
            if (res.IsReplay) return false;
            if (res.NeedPqSync)
            {
                if (res.SenderPub != null && res.SenderPub.Length == 32) SendPqSyncAsync(res.SenderPub, false);
                return false;
            }
            if (!res.Ok) return false;
            if (!res.UsedPc4 && IsPc3Replay(opaqueWireText)) return false;
            string sid = Pc3Engine.ToHex(res.SenderPub);
            // Anti-downgrade: once peer has confirmed PC4 (Post-Quantum), reject legacy PC3 packets!
            var stCheck = _store.FindContact(sid);
            if (!res.UsedPc4 && stCheck != null && stCheck.Pc4 != null && stCheck.Pc4.PeerConfirmedPc4)
            {
                string ptPeek = Encoding.UTF8.GetString(res.Plaintext);
                if (!ptPeek.Contains("\"t\":\"pq_sync\"")) return false;
            }
            if (res.UsedPc4) _store.Save();
            if (udpRemote != null) lock (_connLock) { _udpPeers[sid] = udpRemote; }
            ProcessDecryptedPayload(sid, res.SenderPub, remoteIp, opaqueWireText, Encoding.UTF8.GetString(res.Plaintext), viaRelay);
            return true;
        }

        private void HandleBlindRelayIncoming(string opaqueWireText)
        {
            try { OpenAndDispatchWire(opaqueWireText, "", null, true); } catch { }
        }

        private void HandleUdpVoiceFrame(IPEndPoint remote, byte[] payload)
        {
            HandleExternalFrame("udp", remote, "", FrameKindCallAudio, payload);
        }

        public void Start(int preferredPort, bool enableDiscovery)
        {
            if (_running) return;
            _running = true;

            int port = preferredPort == 0 ? 0 : (preferredPort > 1024 ? preferredPort : 48291);
            _listener = CreateDualStackListener(port);
            if (_listener == null) _listener = CreateDualStackListener(0);
            ListenPort = ((IPEndPoint)_listener.LocalEndpoint).Port;

            // Start Multiplexed UDP socket (Dual-Mode Mainline + Domestic Sotto DHT + Bidirectional UDP Hole Punch)
            Dht.SetIdentity(_store.Me);
            Dht.Start(ListenPort, _store.Me != null ? _store.Me.PubKey : null, enableDiscovery && _store.Prefs.DhtEnabled);
            Dht.SetVolunteerRelay(_store.Prefs.VolunteerRelayMode, ListenPort);
            if (enableDiscovery && _store.Prefs.DhtEnabled)
            {
                SeedDhtFromVault();
            }

            var acceptThread = new Thread(() => AcceptLoopOn(_listener)) { IsBackground = true };
            acceptThread.Start();

            // Optional Stealth Multi-Port TCP Listeners (443 & 53 — always open on restrictive ISPs when available!)
            if (enableDiscovery && (_store.Prefs.HomeNodeMode || _store.Prefs.VolunteerRelayMode))
            {
                int[] stealthPorts = new int[] { 443, 53 };
                for (int si = 0; si < stealthPorts.Length; si++)
                {
                    int sp = stealthPorts[si];
                    if (sp == ListenPort) continue;
                    var sl = CreateDualStackListener(sp);
                    if (sl != null)
                    {
                        _stealthListeners.Add(sl);
                        _activeStealthPorts.Add(sp);
                        TcpListener cap = sl;
                        var st = new Thread(() => AcceptLoopOn(cap)) { IsBackground = true, Name = "obs-stealth-" + sp };
                        st.Start();
                    }
                }
            }

            if (enableDiscovery)
            {
                var discRx = new Thread(DiscoveryListenLoop) { IsBackground = true };
                discRx.Start();
                var discTx = new Thread(DiscoveryBroadcastLoop) { IsBackground = true };
                discTx.Start();
            }

            var probeThread = new Thread(() => { LastProbe = DirectNet.ProbeAll(ListenPort, enableDiscovery, _store.Prefs.AllowPrivateTunnel); }) { IsBackground = true };
            probeThread.Start();

            // Layer 1 Offline Messaging: automatic Outbox sync loop
            var outboxThread = new Thread(OutboxSyncLoop) { IsBackground = true };
            outboxThread.Start();

            // Layer 3 Personal Bridge persistent outbound connection loop (CGNAT / 4G / Roaming)
            var bridgeThread = new Thread(BridgeClientLoop) { IsBackground = true, Name = "obs-bridge-cli" };
            bridgeThread.Start();

            // Layer 5: Zero-Knowledge Decentralized Blind Relays (TCP 443 WSS — zero Big Tech, zero VPS!)
            if (enableDiscovery && _store.Me != null)
            {
                Relay.Start(_store.Me.PubKey, _store.Prefs.BlindRelaysEnabled, _store.Prefs.CustomRelays);
            }

            // 10s TCP Keepalive Heartbeat (prevents 4G carrier NAT from silently dropping idle bidirectional sockets!)
            var kaThread = new Thread(KeepaliveLoop) { IsBackground = true, Name = "obs-keepalive" };
            kaThread.Start();

            // 20s Presence heartbeat & online timeout sweep
            var presThread = new Thread(PresenceLoop) { IsBackground = true, Name = "obs-presence" };
            presThread.Start();
        }

        private void PresenceLoop()
        {
            Thread.Sleep(600);
            if (_running && !_backgroundMode) BroadcastPresence(true, 0);

            int tick = 0;
            while (_running)
            {
                int secs = _backgroundMode ? 60 : 10;
                for (int i = 0; i < secs && _running; i++) Thread.Sleep(1000);
                if (!_running) break;
                tick++;
                if (!_backgroundMode) BroadcastPresence(true, 0);
                long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                bool expired = false;
                lock (_peerOnlineUntilMs)
                {
                    var dead = new List<string>();
                    foreach (var kv in _peerOnlineUntilMs)
                    {
                        if (kv.Value <= now) dead.Add(kv.Key);
                    }
                    for (int i = 0; i < dead.Count; i++) { _peerOnlineUntilMs.Remove(dead[i]); expired = true; }
                }
                if ((expired || (!_backgroundMode && tick % 2 == 0)) && OnPeerStatusChanged != null) OnPeerStatusChanged("");
            }
        }

        public void BroadcastPresence(bool online)
        {
            BroadcastPresence(online, online ? 0 : 350);
        }

        public void BroadcastPresence(bool online, int waitMs)
        {
            if (_store.Me == null) return;
            var list = new List<ContactRecord>(_store.Contacts);
            var done = waitMs > 0 ? new ManualResetEventSlim(false) : null;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    var pObj = new Dictionary<string, object>
                    {
                        { "t", "presence" },
                        { "st", online ? "online" : "offline" },
                        { "ts", DateTimeOffset.UtcNow.ToUnixTimeSeconds() }
                    };
                    byte[] pt = Encoding.UTF8.GetBytes(_json.Serialize(pObj));
                    for (int i = 0; i < list.Count; i++)
                    {
                        var c = list[i];
                        if (c == null || c.IsSelf || (c.ChatType != null && c.ChatType != "dm")) continue;
                        try
                        {
                            byte[] peerPub = Pc3Engine.FromHex(c.PubHex);
                            var env = SealSmart(peerPub, 1, pt, false);
                            DeliverFrameMultiPath(c, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText), null);
                        }
                        catch { }
                    }
                }
                catch { }
                finally { if (done != null) { try { done.Set(); } catch { } } }
            });
            if (done != null)
            {
                try { done.Wait(waitMs); } catch { }
                try { done.Dispose(); } catch { }
            }
        }

        public void SendReadReceiptAsync(string peerId, bool all, List<string> ids)
        {
            if (_store.Me == null || string.IsNullOrEmpty(peerId)) return;
            var c = _store.FindContact(peerId);
            if (c == null || c.IsSelf || (c.ChatType != null && c.ChatType != "dm")) return;
            long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            if (all && (ids == null || ids.Count == 0))
            {
                lock (_lastReadSentMs)
                {
                    long prev;
                    if (_lastReadSentMs.TryGetValue(peerId, out prev) && now - prev < 1200) return;
                    _lastReadSentMs[peerId] = now;
                }
            }
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    var pObj = new Dictionary<string, object>
                    {
                        { "t", "read" },
                        { "all", all },
                        { "ids", ids ?? new List<string>() },
                        { "ts", DateTimeOffset.UtcNow.ToUnixTimeSeconds() }
                    };
                    byte[] peerPub = Pc3Engine.FromHex(c.PubHex);
                    var env = SealSmart(peerPub, 1, Encoding.UTF8.GetBytes(_json.Serialize(pObj)), false);
                    DeliverFrameMultiPath(c, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText), null);
                }
                catch { }
            });
        }

        private void KeepaliveLoop()
        {
            byte[] ping = new byte[] { 1 };
            while (_running)
            {
                for (int i = 0; i < 100 && _running; i++) Thread.Sleep(100);
                if (!_running) break;
                var snapshot = new List<KeyValuePair<string, TcpClient>>();
                lock (_connLock)
                {
                    foreach (var kv in _peers) snapshot.Add(kv);
                }
                for (int i = 0; i < snapshot.Count; i++)
                {
                    var peerId = snapshot[i].Key;
                    var cli = snapshot[i].Value;
                    try
                    {
                        if (cli == null || !cli.Connected) throw new IOException("closed");
                        WriteFrame(cli, FrameKindKeepalive, ping);
                    }
                    catch
                    {
                        lock (_connLock)
                        {
                            TcpClient cur;
                            if (_peers.TryGetValue(peerId, out cur) && ReferenceEquals(cur, cli)) _peers.Remove(peerId);
                        }
                        try { if (cli != null) cli.Close(); } catch { }
                        if (OnPeerStatusChanged != null) OnPeerStatusChanged(peerId);
                    }
                }
            }
        }

        private void SeedDhtFromVault()
        {
            var seeds = new List<string>();
            if (_store.PeerCache != null) seeds.AddRange(_store.PeerCache);
            var cs = _store.Contacts;
            for (int i = 0; i < cs.Count; i++)
            {
                var eps = cs[i].Endpoints;
                if (eps == null) continue;
                for (int j = 0; j < eps.Count; j++)
                {
                    string h; int p;
                    ParseHostPort(eps[j], cs[i].Port > 0 ? cs[i].Port : 48291, out h, out p);
                    if (!string.IsNullOrEmpty(h) && !DirectNet.IsPrivateOrCgnatIPv4(h) && !h.Contains(":"))
                        seeds.Add(h + ":" + p);
                }
            }
            if (seeds.Count > 0) Dht.SeedKnownPeers(seeds);
        }

        public void SaveDhtPeerCache()
        {
            try
            {
                var exported = Dht.ExportPeerCache(64);
                if (exported.Count > 0)
                {
                    _store.PeerCache.Clear();
                    _store.PeerCache.AddRange(exported);
                    _store.Save();
                }
            }
            catch { }
        }

        public void ApplyNetworkPrefs()
        {
            Dht.DhtEnabled = _store.Prefs.DhtEnabled;
            if (_store.Me != null)
            {
                Dht.UpdateIdentity(_store.Me.PubKey);
                Relay.Reconfigure(_store.Me.PubKey, _store.Prefs.BlindRelaysEnabled, _store.Prefs.CustomRelays);
            }
            Dht.SetVolunteerRelay(_store.Prefs.VolunteerRelayMode, ListenPort);
            if (_store.Prefs.DhtEnabled) ThreadPool.QueueUserWorkItem(_ => { SeedDhtFromVault(); Dht.BootstrapDht(); });
            ThreadPool.QueueUserWorkItem(_ => RefreshProbe());
            ReconnectBridge();
        }

        public void ReconnectBridge()
        {
            _bridgeReconnectRequested = true;
            TcpClient old = null;
            lock (_bridgeLock) { old = _bridgeSock; _bridgeSock = null; _bridgeConnected = false; }
            if (old != null) { try { old.Close(); } catch { } }
        }

        private string GetMyBridgeTag()
        {
            if (_store.Me == null) return "00000000";
            return Pc3Engine.ToHex(_store.Me.PubKey).Substring(0, 8);
        }

        public static string ComputeTargetTag(byte[] peerPub)
        {
            byte[] h = AesGcmNative.Sha256(Encoding.UTF8.GetBytes("OBS-DROP"), peerPub);
            var sb = new StringBuilder(32);
            for (int i = 0; i < 16; i++) sb.Append(h[i].ToString("x2"));
            return sb.ToString();
        }

        public string GetMyQuickHost(out string routeLabel)
        {
            var p = LastProbe ?? DirectNet.ProbeAll(ListenPort, false, _store.Prefs.AllowPrivateTunnel);
            if (!string.IsNullOrWhiteSpace(_store.Prefs.ManualPublicAddress))
            {
                routeLabel = "آدرس عمومی دستی / DDNS (اینترنتی)";
                return _store.Prefs.ManualPublicAddress.Trim();
            }
            if (p.UpnpOk && !string.IsNullOrEmpty(p.UpnpExternalIp))
            {
                routeLabel = "آدرس عمومی اینترنتی (UPnP)";
                return p.UpnpExternalIp;
            }
            if (_store.Prefs.AllowPrivateTunnel && p.TunnelIPv4.Count > 0)
            {
                routeLabel = "شبکه خصوصی اینترنتی (Tailscale/WireGuard)";
                return p.TunnelIPv4[0];
            }
            if (p.GlobalIPv6.Count > 0)
            {
                routeLabel = "آدرس IPv6 اینترنتی";
                return "[" + p.GlobalIPv6[0] + "]";
            }
            if (p.LanIPv4.Count > 0)
            {
                routeLabel = "فقط شبکه محلی (LAN Wi-Fi)";
                return p.LanIPv4[0];
            }
            routeLabel = "آدرس محلی";
            return "127.0.0.1";
        }

        public string GetMyRouteLabel()
        {
            return GetMyRouteLabel(false);
        }

        public string GetMyRouteLabel(bool lanOnly)
        {
            if (lanOnly) return "شبکه محلی (Wi-Fi / LAN)";
            if (!string.IsNullOrWhiteSpace(_store.Prefs.BridgeHost))
                return _bridgeConnected ? "اینترنتی پایدار (متصل به گره شخصی)" : "اینترنتی (در حال اتصال به گره شخصی)";
            if (_store.Prefs.BlindRelaysEnabled && Relay.ConnectedCount > 0)
                return "اینترنتی چندمسیره (مستقیم + DHT + " + Relay.ConnectedCount + " رلهٔ کور)";
            string lbl;
            GetMyQuickHost(out lbl);
            if (lbl.Contains("IPv6") && _store.Prefs.DhtEnabled)
                return "اینترنتی دوپشته (IPv6 مستقیم + DHT خودکار)";
            if (lbl.StartsWith("فقط شبکه محلی") && _store.Prefs.DhtEnabled && (Dht.DhtNodeCount > 0 || !string.IsNullOrEmpty(Dht.ExternalIp)))
                return "اینترنتی غیرمتمرکز (DHT + پانچ چندسوکتی)";
            return lbl;
        }

        public bool IsCurrentRouteInternet()
        {
            string lbl = GetMyRouteLabel(false);
            return !lbl.StartsWith("فقط شبکه محلی") && !lbl.StartsWith("آدرس محلی");
        }

        /// <summary>Returns the best compact OBS-... Invite ID (Bridge / Public / Tunnel / DHT / LAN).</summary>
        public string CreateInviteLink(bool oneTime)
        {
            return CreateInviteLink(oneTime, false);
        }

        public string CreateInviteLink(bool oneTime, bool lanOnly)
        {
            // Boost incoming Knock-Box polling to every 2.5s for 60s so bidirectional UDP punch succeeds immediately!
            if (!lanOnly && _store.Prefs.DhtEnabled) Dht.BoostKnockWatch(60);
            // Mandatory 128-bit expiring one-time burn token + identity key binding on all invites!
            string tok = _store.CreateOneTimeToken();
            byte[] myPub = _store.Me != null ? _store.Me.PubKey : null;
            if (lanOnly)
            {
                var pLan = LastProbe ?? DirectNet.ProbeAll(ListenPort, false, false);
                string lanHost = pLan.LanIPv4.Count > 0 ? pLan.LanIPv4[0] : "127.0.0.1";
                return SottoId.Encode(lanHost, ListenPort, tok, myPub) ?? ("sotto://" + lanHost + "?ot=" + tok);
            }

            // 1) Personal Bridge configured -> SOT-... works across 100% of 4G/CGNAT & roaming!
            if (!string.IsNullOrWhiteSpace(_store.Prefs.BridgeHost) && _store.Me != null)
            {
                string bHost; int bPort;
                ParseHostPort(_store.Prefs.BridgeHost.Trim(), SottoId.DefaultBridgePort, out bHost, out bPort);
                string bId = SottoId.EncodeBridge(bHost, bPort, GetMyBridgeTag(), tok, myPub);
                if (!string.IsNullOrEmpty(bId)) return bId;
            }

            // 1.5) Universal Multi-Path Invite (0x0F): embeds 32B pubKey + optional direct IPv6/Public IPv4 -> Direct TCP + DHT + Blind Relays!
            if (_store.Prefs.BlindRelaysEnabled && _store.Me != null && Relay.ConnectedCount > 0)
            {
                string lblU;
                string hostU = GetMyQuickHost(out lblU);
                string directHint = (!lblU.StartsWith("فقط شبکه محلی") && !lblU.StartsWith("آدرس محلی")) ? hostU : null;
                string hOnlyU = directHint; int hPortU = ListenPort;
                if (!string.IsNullOrEmpty(directHint)) ParseHostPort(directHint, ListenPort, out hOnlyU, out hPortU);
                string uId = SottoId.EncodeUniversal(_store.Me.PubKey, hOnlyU, hPortU, tok);
                if (!string.IsNullOrEmpty(uId)) return uId;
            }

            // 2) Manual Public IP/DDNS, UPnP Public IPv4, Private Tunnel (if enabled), or Dual-Stack IPv6+DHT!
            string lbl;
            string host = GetMyQuickHost(out lbl);
            if (!lbl.StartsWith("فقط شبکه محلی") && !lbl.StartsWith("آدرس محلی"))
            {
                string hOnly; int hPort;
                ParseHostPort(host, ListenPort, out hOnly, out hPort);
                // If IPv6 and DHT enabled, emit Dual-Stack 0x0E so IPv6 peers connect directly in 50ms AND IPv4-only peers auto-fallback to DHT!
                if (lbl.Contains("IPv6") && _store.Prefs.DhtEnabled && _store.Me != null)
                {
                    byte[] h20 = DhtP2p.ComputePeerDhtHash(_store.Me.PubKey);
                    ThreadPool.QueueUserWorkItem(_ => Dht.AnnounceHash(h20, 0));
                    string dsId = SottoId.EncodeDualStack(hOnly, hPort, h20, tok);
                    if (!string.IsNullOrEmpty(dsId)) return dsId;
                }
                string sid = SottoId.Encode(hOnly, hPort, tok);
                if (!string.IsNullOrEmpty(sid)) return sid;
                return oneTime ? ("obsidian://" + host + "?ot=" + tok) : ("obsidian://" + host);
            }

            // 3) Zero-Server Mainline DHT + UDP Hole Punching (when online on internet without UPnP/Bridge!)
            if (_store.Prefs.DhtEnabled && _store.Me != null && (Dht.DhtNodeCount > 0 || !string.IsNullOrEmpty(Dht.ExternalIp)))
            {
                byte[] h20 = DhtP2p.ComputePeerDhtHash(_store.Me.PubKey);
                Dht.AnnounceHash(h20);
                string dId = SottoId.EncodeDht(h20, Dht.ExternalIp, Dht.ExternalPort, tok);
                if (!string.IsNullOrEmpty(dId)) return dId;
            }

            // 4) LAN fallback
            string shortId = SottoId.Encode(host, ListenPort, tok);
            if (!string.IsNullOrEmpty(shortId)) return shortId;
            string addr = GetMyQuickAddress();
            return oneTime ? ("obsidian://" + addr + "?ot=" + tok) : ("obsidian://" + addr);
        }

        public void DisconnectPeer(string peerId)
        {
            if (string.IsNullOrEmpty(peerId)) return;
            TcpClient cli = null;
            lock (_connLock)
            {
                if (_peers.TryGetValue(peerId, out cli)) _peers.Remove(peerId);
            }
            if (cli != null) { try { cli.Close(); } catch { } }
            if (OnPeerStatusChanged != null) OnPeerStatusChanged(peerId);
        }

        /// <summary>Sends an async PC3 auto-handshake to a freshly imported offline Ghazal contact so both peers sync if reachable.</summary>
        public void PingContactAsync(ContactRecord c)
        {
            if (c == null || c.IsSelf || _store.Me == null) return;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    var cli = EnsureConnected(c);
                    if (cli != null)
                    {
                        var probe = LastProbe ?? DirectNet.ProbeAll(ListenPort, false);
                        string myCard = Pc3Engine.ExportContactCard(_store.Me, ListenPort, probe.AllDirectEndpoints());
                        WriteFrame(cli, FrameKindAutoHandshake, Encoding.UTF8.GetBytes(myCard));
                    }
                }
                catch { }
            });
        }

        private void OutboxSyncLoop()
        {
            while (_running)
            {
                int ticks = _backgroundMode ? 250 : 60; // 25s in background (low power), 6s active
                for (int i = 0; i < ticks && _running; i++) Thread.Sleep(100);
                if (!_running || _store.Me == null) continue;
                try
                {
                    if (_store.GetPendingOutbox(null).Count > 0) FlushPendingOutbox(null);
                }
                catch { }
            }
        }

        public void FlushPendingOutbox(string specificPeerId)
        {
            var pending = _store.GetPendingOutbox(specificPeerId);
            for (int i = 0; i < pending.Count; i++)
            {
                var m = pending[i];
                var c = _store.FindContact(m.PeerId);
                if (c == null || c.IsSelf || string.IsNullOrEmpty(m.WireText)) continue;
                if (DeliverFrameMultiPath(c, FrameKindPersian, Encoding.UTF8.GetBytes(m.WireText)))
                {
                    _store.MarkDelivered(m.Id);
                    if (OnMessageUpdated != null) OnMessageUpdated(m.PeerId);
                }
            }
        }

        private bool DeliverFrameMultiPath(ContactRecord contact, byte frameKind, byte[] payload)
        {
            return DeliverFrameMultiPath(contact, frameKind, payload, null);
        }

        /// <summary>
        /// Multi-Path Auto-Failover delivery (Verified Direct TCP -> Cached UDP -> Personal Bridge -> Fast Blind Relays TCP 443 -> DHT UDP Knock):
        /// Zero zombie-socket blackholes and zero 8s DHT stalls on Symmetric CGNAT!
        /// </summary>
        public void BroadcastProfileUpdate()
        {
            if (_store.Me == null) return;
            var contactsCopy = new List<ContactRecord>(_store.Contacts);
            ThreadPool.QueueUserWorkItem(_ =>
            {
                for (int i = 0; i < contactsCopy.Count; i++)
                {
                    var c = contactsCopy[i];
                    if (c == null || c.IsSelf) continue;
                    SendProfileToContact(c);
                }
            });
        }

        private void SendProfileToContact(ContactRecord c)
        {
            if (_store.Me == null || c == null || c.IsSelf) return;
            try
            {
                byte[] peerPub = Pc3Engine.FromHex(c.PubHex);
                var pObj = new Dictionary<string, object>
                {
                    { "t", "profile" },
                    { "name", _store.Me.DisplayName ?? "" },
                    { "bio", _store.Prefs.Bio ?? "" },
                    { "avatar", _store.Prefs.AvatarB64 ?? "" }
                };
                var env = SealSmart(peerPub, 1, Encoding.UTF8.GetBytes(_json.Serialize(pObj)), false);
                DeliverFrameMultiPath(c, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText), null);
            }
            catch { }
        }

        private bool DeliverFrameMultiPath(ContactRecord contact, byte frameKind, byte[] payload, string ackMsgId)
        {
            if (contact == null || contact.IsSelf || payload == null) return false;

            // Fast-path check: always check an already-open live TCP socket (0ms),
            // but skip slow TCP re-dial during 45s cooldown when peer is known to be behind VPN/CGNAT!
            bool skipDial = false;
            long nowMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            lock (_tcpFailUntilMs)
            {
                long until;
                if (_tcpFailUntilMs.TryGetValue(contact.Id, out until) && nowMs < until) skipDial = true;
            }

            TcpClient cli = null;
            lock (_connLock)
            {
                TcpClient existing;
                if (_peers.TryGetValue(contact.Id, out existing) && existing != null && existing.Connected) cli = existing;
            }
            if (cli == null && !skipDial)
            {
                cli = EnsureConnected(contact);
                if (cli == null && ((_store.Prefs.BlindRelaysEnabled && Relay.ConnectedCount > 0) || _bridgeConnected))
                {
                    lock (_tcpFailUntilMs) { _tcpFailUntilMs[contact.Id] = nowMs + 45000L; }
                }
            }
            if (cli != null)
            {
                bool tcpWrote = false;
                ManualResetEventSlim ackEv = null;
                bool verifyAck = !string.IsNullOrEmpty(ackMsgId) && frameKind == FrameKindPersian &&
                                 ((_store.Prefs.BlindRelaysEnabled && Relay.ConnectedCount > 0) || _bridgeConnected);
                if (verifyAck)
                {
                    ackEv = new ManualResetEventSlim(false);
                    lock (_ackWaiters) { _ackWaiters[ackMsgId] = ackEv; }
                }
                try
                {
                    WriteFrame(cli, frameKind, payload);
                    tcpWrote = true;
                }
                catch
                {
                    lock (_connLock)
                    {
                        TcpClient cur;
                        if (_peers.TryGetValue(contact.Id, out cur) && ReferenceEquals(cur, cli)) _peers.Remove(contact.Id);
                    }
                    try { cli.Close(); } catch { }
                    if (!skipDial)
                    {
                        TcpClient fresh = EnsureConnected(contact);
                        if (fresh != null) { try { WriteFrame(fresh, frameKind, payload); tcpWrote = true; } catch { } }
                    }
                }

                if (tcpWrote)
                {
                    if (!verifyAck) return true;
                    bool gotAck = ackEv.Wait(750);
                    lock (_ackWaiters) { _ackWaiters.Remove(ackMsgId); }
                    try { ackEv.Dispose(); } catch { }
                    if (gotAck) return true;
                    lock (_tcpFailUntilMs) { _tcpFailUntilMs[contact.Id] = nowMs + 45000L; }
                }
                else if (ackEv != null)
                {
                    lock (_ackWaiters) { _ackWaiters.Remove(ackMsgId); }
                    try { ackEv.Dispose(); } catch { }
                }
            }

            // Tier 2a: Cached live UDP peer (fast path, ~100ms)
            if (_store.Prefs.DhtEnabled)
            {
                IPEndPoint cachedUdp = null;
                lock (_connLock) { _udpPeers.TryGetValue(contact.Id, out cachedUdp); }
                if (cachedUdp != null && Dht.SendReliableFrame(cachedUdp, frameKind, payload, 1200)) return true;
            }

            // Tier 3: Personal Bridge OR Automatic Domestic Volunteer Blind Relay (fast path, ~150ms)
            if (_bridgeConnected && SendViaBridge(contact.Id, frameKind, payload))
            {
                return true;
            }

            // Tier 4: Zero-Knowledge Decentralized Blind Relays (TCP 443 WSS — fast ~350ms, works behind VPN & Symmetric CGNAT!)
            if (frameKind == FrameKindPersian && _store.Prefs.BlindRelaysEnabled)
            {
                try
                {
                    byte[] peerPub = Pc3Engine.FromHex(contact.PubHex);
                    string wireTxt = Encoding.UTF8.GetString(payload);
                    if (Relay.PublishBlindContent(peerPub, wireTxt, 3500)) return true;
                }
                catch { }
            }

            // Tier 2b: Full Decentralized DHT Lookup + Knock-Box UDP Hole Punch (intranet/offline-relay survival fallback!)
            if (_store.Prefs.DhtEnabled)
            {
                try
                {
                    byte[] h20 = DhtP2p.ComputePeerDhtHash(Pc3Engine.FromHex(contact.PubHex));
                    var dhtEps = Dht.LookupPeersByPrefix(h20, 2400);
                    IPEndPoint liveEp;
                    if (dhtEps.Count > 0 && Dht.KnockAndSendReliable(h20, dhtEps, frameKind, payload, 5500, out liveEp))
                    {
                        if (liveEp != null) lock (_connLock) { _udpPeers[contact.Id] = liveEp; }
                        return true;
                    }
                }
                catch { }
            }
            return false;
        }

        /// <summary>Imports a raw encrypted Persian Ghazal message received via SMS or any offline channel.</summary>
        public bool ImportRawGhazalMessage(string rawText, out string status)
        {
            status = "";
            if (_store.Me == null || string.IsNullOrWhiteSpace(rawText)) { status = "متن غزل خالی است"; return false; }
            if (!OpenAndDispatchWire(rawText.Trim(), "", null, false))
            {
                status = "این غزل برای هویت شما رمزنگاری نشده یا ناقص است";
                return false;
            }
            status = "پیام غزل پساکوانتومی با موفقیت رمزگشایی و به گفتگو اضافه شد ✓";
            return true;
        }

        private void DeliverBlindDropsToConnectedPeer(string peerId, TcpClient cli)
        {
            if (cli == null || !cli.Connected) return;
            try
            {
                string tag = ComputeTargetTag(Pc3Engine.FromHex(peerId));
                var drops = _store.TakeBlindDropsForTag(tag);
                for (int i = 0; i < drops.Count; i++)
                {
                    WriteFrame(cli, FrameKindPersian, Encoding.UTF8.GetBytes(drops[i].WireText));
                }
            }
            catch { }
        }

        private bool RelayToOnlineFriendsMesh(string targetPeerId, byte[] targetPub, string msgId, string wireText)
        {
            if (!_store.Prefs.FriendMeshEnabled && !_store.Prefs.HomeNodeMode) return false;
            string tag = ComputeTargetTag(targetPub);
            long exp = DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 48 * 3600;
            var capsule = new Dictionary<string, object>
            {
                { "id", msgId },
                { "tag", tag },
                { "exp", exp },
                { "wire", wireText }
            };
            byte[] payload = Encoding.UTF8.GetBytes(_json.Serialize(capsule));
            int sentCount = 0;
            List<TcpClient> relaySockets = new List<TcpClient>();
            lock (_connLock)
            {
                foreach (var kv in _peers)
                {
                    if (kv.Key == targetPeerId) continue;
                    if (kv.Value != null && kv.Value.Connected) relaySockets.Add(kv.Value);
                }
            }
            for (int i = 0; i < relaySockets.Count && sentCount < 3; i++)
            {
                try { WriteFrame(relaySockets[i], FrameKindBlindDrop, payload); sentCount++; } catch { }
            }
            return sentCount > 0;
        }

        public MessageRecord IntroduceContact(ContactRecord toContact, ContactRecord friendContact)
        {
            byte[] peerPub = Pc3Engine.FromHex(toContact.PubHex);
            string id = Guid.NewGuid().ToString("N");
            long ts = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            string epsJoined = string.Join(",", friendContact.Endpoints.ToArray());
            var payload = new Dictionary<string, object>
            {
                { "t", "intro" },
                { "id", id },
                { "name", _store.Me.DisplayName },
                { "port", ListenPort },
                { "fpub", friendContact.PubHex },
                { "fname", friendContact.Name },
                { "fport", friendContact.Port > 0 ? friendContact.Port : 48291 },
                { "feps", epsJoined },
                { "ts", ts }
            };
            var env = SealSmart(peerPub, 5, Encoding.UTF8.GetBytes(_json.Serialize(payload)), false);
            bool delivered = false;
            if (!toContact.IsSelf) delivered = DeliverFrameMultiPath(toContact, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText), id);
            var rec = new MessageRecord
            {
                Id = id, PeerId = toContact.Id, FromMe = true, Kind = "intro",
                Body = "معرفی مخاطب: " + friendContact.Name,
                IntroPubHex = friendContact.PubHex, IntroName = friendContact.Name,
                IntroPort = friendContact.Port, IntroEndpoints = epsJoined,
                WireText = env.WireText, Timestamp = ts, Delivered = delivered
            };
            _store.AddMessage(rec);
            return rec;
        }

        private static TcpListener CreateDualStackListener(int port)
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
                try
                {
                    var l4 = new TcpListener(IPAddress.Any, port);
                    l4.Start(64);
                    return l4;
                }
                catch { return null; }
            }
        }

        public NetProbeResult RefreshProbe()
        {
            LastProbe = DirectNet.ProbeAll(ListenPort, true, _store.Prefs.AllowPrivateTunnel);
            return LastProbe;
        }

        private List<string> BuildMyEndpoints()
        {
            var probe = LastProbe ?? DirectNet.ProbeAll(ListenPort, false, _store.Prefs.AllowPrivateTunnel);
            var eps = probe.AllDirectEndpoints();
            if (!string.IsNullOrWhiteSpace(_store.Prefs.ManualPublicAddress))
            {
                string m = _store.Prefs.ManualPublicAddress.Trim();
                if (!eps.Contains(m)) eps.Insert(0, m);
            }
            if (!string.IsNullOrEmpty(Dht.ExternalIp) && Dht.ExternalPort > 0)
            {
                string ext = Dht.ExternalIp + ":" + Dht.ExternalPort;
                if (!eps.Contains(ext)) eps.Add(ext);
            }
            return eps;
        }

        /// <summary>Returns a clean 1-line direct address to share with friends.</summary>
        public string GetMyQuickAddress()
        {
            string lbl;
            string host = GetMyQuickHost(out lbl);
            return (host.Contains(":") && !host.EndsWith("]")) || ListenPort == 48291 ? host : (host + ":" + ListenPort);
        }

        /// <summary>
        /// Multi-Path Contact Add:
        /// - Bridge OBS-B-... ID: auto-connects outbound to Bridge (works 100% on 4G/CGNAT!) + exchanges PC3 keys
        /// - DHT OBS-D-... ID: looks up peer on decentralized Mainline DHT + UDP Hole Punching (zero servers!)
        /// - Direct OBS-... / IP / DDNS: tries TCP first, falls back to reliable UDP Hole Punching!
        /// </summary>
        public ContactRecord ConnectByAddress(string rawAddress, out string error)
        {
            error = "";
            if (_store.Me == null) { error = "هویت هنوز ساخته نشده است"; return null; }
            string clean = (rawAddress ?? "").Trim();
            string otToken = "";
            string expectedPubHex = null;
            string expectedKeyHashHex = null;
            int targetDefaultPort = 48291;

            if (SottoId.LooksLike(clean))
            {
                var dec = SottoId.TryDecode(clean);
                if (dec == null)
                {
                    error = "آیدی دعوت معتبر نیست یا اشتباه تایپ شده است.";
                    return null;
                }
                if (!string.IsNullOrEmpty(dec.OneTimeToken)) otToken = dec.OneTimeToken;
                expectedPubHex = dec.PubHex;
                expectedKeyHashHex = dec.KeyHashHex;

                if (dec.Kind == "bridge")
                {
                    return ConnectViaBridgeInvite(dec.Host, dec.Port, dec.PeerTag, otToken, expectedPubHex, expectedKeyHashHex, out error);
                }
                if (dec.Kind == "dht")
                {
                    return ConnectViaDhtInvite(dec.DhtHashHex, dec.Host, dec.Port, otToken, expectedPubHex, expectedKeyHashHex, out error);
                }
                if (dec.Kind == "universal")
                {
                    return ConnectViaUniversalInvite(dec.PubHex, dec.Host, dec.Port, otToken, out error);
                }
                if (dec.Kind == "dual")
                {
                    string v6Err;
                    var v6Res = ConnectDirectEndpoints(new List<string> { dec.Host + ":" + dec.Port }, dec.Port, otToken, expectedPubHex, expectedKeyHashHex, 1800, false, out v6Err);
                    if (v6Res != null) return v6Res;
                    return ConnectViaDhtInvite(dec.DhtHashHex, "", 0, otToken, expectedPubHex, expectedKeyHashHex, out error);
                }
                clean = dec.Port == 48291 ? dec.Host : (dec.Host + ":" + dec.Port);
                targetDefaultPort = dec.Port;
            }
            else
            {
                if (clean.StartsWith("sotto://", StringComparison.OrdinalIgnoreCase))
                    clean = clean.Substring("sotto://".Length).Trim('/');
                else if (clean.StartsWith("obsidian://", StringComparison.OrdinalIgnoreCase))
                    clean = clean.Substring("obsidian://".Length).Trim('/');
                int qIdx = clean.IndexOf('?');
                if (qIdx >= 0)
                {
                    string qs = clean.Substring(qIdx + 1);
                    clean = clean.Substring(0, qIdx).Trim('/');
                    if (qs.StartsWith("ot=")) otToken = qs.Substring(3).Trim();
                }
            }
            if (clean.Length == 0) { error = "لطفاً شناسهٔ دعوت یا نشانی مخاطب را وارد نمایید."; return null; }

            var eps = new List<string>();
            string[] parts = clean.Split(new char[] { ',', ' ' }, StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < parts.Length; i++) eps.Add(parts[i].Trim());
            return ConnectDirectEndpoints(eps, targetDefaultPort, otToken, expectedPubHex, expectedKeyHashHex, 3600, true, out error);
        }

        private ContactRecord ConnectDirectEndpoints(List<string> eps, int targetDefaultPort, string otToken, string expectedPubHex, string expectedKeyHashHex, int timeoutMs, bool tryUdpFallback, out string error)
        {
            error = "";
            string myCard = Pc3Engine.ExportContactCard(_store.Me, ListenPort, BuildMyEndpoints());
            string hsPayload = string.IsNullOrEmpty(otToken) ? myCard : ("OT:" + otToken + "\n" + myCard);

            var expanded = new List<string>(eps);
            if (eps.Count == 1 && !string.IsNullOrEmpty(eps[0]))
            {
                string dh; int dp;
                ParseHostPort(eps[0], targetDefaultPort, out dh, out dp);
                if (!string.IsNullOrEmpty(dh) && !DirectNet.IsPrivateOrCgnatIPv4(dh) && dh != "127.0.0.1")
                {
                    string hFmt = dh.Contains(":") && !dh.StartsWith("[") ? ("[" + dh + "]") : dh;
                    if (dp != 443 && !expanded.Contains(hFmt + ":443")) expanded.Add(hFmt + ":443");
                    if (dp != 53 && !expanded.Contains(hFmt + ":53")) expanded.Add(hFmt + ":53");
                }
            }
            TcpClient cli = DialParallel(expanded, targetDefaultPort, timeoutMs);
            if (cli == null)
            {
                if (tryUdpFallback)
                {
                    string h; int p;
                    ParseHostPort(eps[0], targetDefaultPort, out h, out p);
                    ContactRecord udpRes = TryUdpHandshake(h, p, hsPayload, 4500);
                    if (udpRes != null) return udpRes;
                }
                error = "اتصال مستقیم به «" + eps[0] + "» برقرار نشد. در صورت قرار داشتن پشت NAT محدود، از مسیر اینترنتی دوپشته، همیار شبکه یا کارت غزل آفلاین استفاده نمایید.";
                return null;
            }

            try
            {
                cli.ReceiveTimeout = 4000;
                WriteFrame(cli, FrameKindAutoHandshake, Encoding.UTF8.GetBytes(hsPayload));

                byte fk;
                byte[] reply = ReadFrame(cli.GetStream(), out fk);
                cli.ReceiveTimeout = 0;
                if (reply == null || fk != FrameKindAutoHandshake)
                {
                    cli.Close();
                    error = "پاسخ تبادل کلید PC3 دریافت نشد";
                    return null;
                }

                ContactCard peerCard = Pc3Engine.ImportContactCard(Encoding.UTF8.GetString(reply));
                if (!SottoId.MatchesExpectedKey(peerCard.PubKey, expectedPubHex, expectedKeyHashHex))
                {
                    cli.Close();
                    error = "کلید عمومی مخاطب با دعوت‌نامه مطابقت ندارد — اتصال برای جلوگیری از حمله میانی (MITM) رد شد.";
                    return null;
                }
                string remoteIp = "";
                var rep = cli.Client.RemoteEndPoint as IPEndPoint;
                if (rep != null)
                {
                    IPAddress a = rep.Address;
                    if (a.IsIPv4MappedToIPv6) a = a.MapToIPv4();
                    remoteIp = a.ToString();
                }
                if (!string.IsNullOrEmpty(remoteIp))
                {
                    string epStr = remoteIp.Contains(":") ? "[" + remoteIp + "]" : remoteIp;
                    if (!peerCard.Endpoints.Contains(epStr)) peerCard.Endpoints.Insert(0, epStr);
                }
                var contact = _store.UpsertContact(peerCard.PubKey, peerCard.DisplayName, peerCard.Port, peerCard.Endpoints);
                RegisterPeerSocket(contact.Id, cli);
                var rx = new Thread(() => HandleClient(cli, contact.Id, true)) { IsBackground = true };
                rx.Start();
                return contact;
            }
            catch (Exception ex)
            {
                try { cli.Close(); } catch { }
                error = "خطا در تبادل خودکار کلید PC3: " + ex.Message;
                return null;
            }
        }

        private ContactRecord ConnectViaUniversalInvite(string targetPubHex, string directHost, int directPort, string otToken, out string error)
        {
            error = "";
            byte[] targetPub = Pc3Engine.FromHex(targetPubHex);
            if (targetPub.Length != 32) { error = "شناسهٔ دعوت معتبر نیست."; return null; }

            if (!string.IsNullOrEmpty(directHost))
            {
                string dErr;
                var dRes = ConnectDirectEndpoints(new List<string> { directHost + ":" + directPort }, directPort, otToken, targetPubHex, null, 1600, false, out dErr);
                if (dRes != null) return dRes;
            }

            var hsObj = new Dictionary<string, object>
            {
                { "t", "hs" },
                { "name", _store.Me.DisplayName ?? "کاربر آبسیدین" },
                { "port", ListenPort },
                { "eps", string.Join(",", BuildMyEndpoints().ToArray()) },
                { "ot", otToken ?? "" },
                { "pqek", GetMyPqEkB64() },
                { "reply", false }
            };
            var env = SealSmart(targetPub, 5, Encoding.UTF8.GetBytes(_json.Serialize(hsObj)), false);

            var waiter = new ManualResetEventSlim(false);
            lock (_hsWaitLock) { _hsWaitResult = null; _hsWaitEvent = waiter; _hsExpectedPubHex = targetPubHex; _hsExpectedKeyHashHex = null; }
            try
            {
                bool relayPublished = false;
                if (_store.Prefs.BlindRelaysEnabled)
                {
                    relayPublished = Relay.PublishBlindContent(targetPub, env.WireText, 3500);
                }
                if (_store.Prefs.DhtEnabled)
                {
                    ThreadPool.QueueUserWorkItem(_ =>
                    {
                        try
                        {
                            byte[] h20 = DhtP2p.ComputePeerDhtHash(targetPub);
                            var found = Dht.LookupPeersByPrefix(h20, 2200);
                            if (found.Count > 0)
                            {
                                IPEndPoint liveEp;
                                Dht.KnockAndSendReliable(h20, found, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText), 4500, out liveEp);
                            }
                        }
                        catch { }
                    });
                }

                // Wait 2.0s; if reply not back yet, re-publish once across newly connected relays for 100% 2-way overlap!
                if (waiter.Wait(2000))
                {
                    lock (_hsWaitLock) { return _hsWaitResult; }
                }
                if (_store.Prefs.BlindRelaysEnabled)
                {
                    if (Relay.PublishBlindContent(targetPub, env.WireText, 2500)) relayPublished = true;
                }
                if (waiter.Wait(4500))
                {
                    lock (_hsWaitLock) { return _hsWaitResult; }
                }
                if (relayPublished)
                {
                    var pendingEps = new List<string>();
                    if (!string.IsNullOrEmpty(directHost)) pendingEps.Add(directHost);
                    return _store.UpsertContact(targetPub, "مخاطب " + targetPubHex.Substring(0, 6), directPort, pendingEps);
                }
                error = "اتصال به مخاطب از مسیرهای مستقیم، DHT و رله‌های غیرمتمرکز برقرار نشد. لطفاً اتصال اینترنت خود را بررسی نمایید.";
                return null;
            }
            finally
            {
                lock (_hsWaitLock) { _hsWaitEvent = null; }
                waiter.Dispose();
            }
        }

        private ContactRecord ConnectViaBridgeInvite(string bridgeHost, int bridgePort, string peerTag, string otToken, string expectedPubHex, string expectedKeyHashHex, out string error)
        {
            error = "";
            string bridgeAddr = bridgeHost + ":" + bridgePort;
            // Auto-configure Bridge if user doesn't have one yet so roaming works seamlessly forever!
            if (string.IsNullOrWhiteSpace(_store.Prefs.BridgeHost))
            {
                _store.Prefs.BridgeHost = bridgeAddr;
                _store.Save();
                ReconnectBridge();
            }
            // Wait up to 3.5s for persistent Bridge connection (or connect directly for this invite)
            var sw = System.Diagnostics.Stopwatch.StartNew();
            while (!_bridgeConnected && sw.ElapsedMilliseconds < 3200 && _running) Thread.Sleep(80);
            if (!_bridgeConnected)
            {
                // Force reconnect to the invite's Bridge host
                _store.Prefs.BridgeHost = bridgeAddr;
                _store.Save();
                ReconnectBridge();
                sw.Restart();
                while (!_bridgeConnected && sw.ElapsedMilliseconds < 3500 && _running) Thread.Sleep(80);
            }
            if (!_bridgeConnected)
            {
                error = "اتصال به گره شخصی «" + bridgeAddr + "» برقرار نشد. مطمئن شوید SottoBridge روی سرور/کامپیوتر روشن است.";
                return null;
            }

            string myCard = Pc3Engine.ExportContactCard(_store.Me, ListenPort, BuildMyEndpoints());
            string hsPayload = string.IsNullOrEmpty(otToken) ? myCard : ("OT:" + otToken + "\n" + myCard);

            var waiter = new ManualResetEventSlim(false);
            lock (_hsWaitLock) { _hsWaitResult = null; _hsWaitEvent = waiter; _hsExpectedPubHex = expectedPubHex; _hsExpectedKeyHashHex = expectedKeyHashHex; }
            try
            {
                if (!SendViaBridge(peerTag, FrameKindAutoHandshake, Encoding.UTF8.GetBytes(hsPayload)))
                {
                    error = "ارسال درخواست اتصال از طریق گره شخصی ناموفق بود.";
                    return null;
                }
                if (waiter.Wait(6000))
                {
                    lock (_hsWaitLock) { return _hsWaitResult; }
                }
                error = "پاسخ از مخاطب روی گره شخصی «" + bridgeAddr + "» دریافت نشد. مطمئن شوید آبسیدین روی دستگاه مخاطب باز و متصل به همین گره است.";
                return null;
            }
            finally
            {
                lock (_hsWaitLock) { _hsWaitEvent = null; }
                waiter.Dispose();
            }
        }

        private ContactRecord ConnectViaDhtInvite(string dhtHashHex, string hintHost, int hintPort, string otToken, string expectedPubHex, string expectedKeyHashHex, out string error)
        {
            error = "";
            string myCard = Pc3Engine.ExportContactCard(_store.Me, ListenPort, BuildMyEndpoints());
            string hsPayload = string.IsNullOrEmpty(otToken) ? myCard : ("OT:" + otToken + "\n" + myCard);

            var candidates = new List<IPEndPoint>();
            if (!string.IsNullOrEmpty(hintHost) && hintPort > 0)
            {
                IPAddress hip;
                if (IPAddress.TryParse(hintHost, out hip)) candidates.Add(new IPEndPoint(hip, hintPort));
            }
            byte[] h20 = Pc3Engine.FromHex(dhtHashHex);
            if (h20.Length == 20)
            {
                var found = Dht.LookupPeersByPrefix(h20, 3500);
                for (int i = 0; i < found.Count; i++) if (!candidates.Contains(found[i])) candidates.Add(found[i]);
            }
            if (candidates.Count == 0)
            {
                error = "مخاطب در شبکه غیرمتمرکز DHT پیدا نشد. برای اتصال تضمینی پشت CGNAT از گره شخصی (Personal Bridge) استفاده کنید.";
                return null;
            }

            var waiter = new ManualResetEventSlim(false);
            lock (_hsWaitLock) { _hsWaitResult = null; _hsWaitEvent = waiter; _hsExpectedPubHex = expectedPubHex; _hsExpectedKeyHashHex = expectedKeyHashHex; }
            try
            {
                Dht.BoostKnockWatch(45);
                byte[] hsBytes = Encoding.UTF8.GetBytes(hsPayload);
                ThreadPool.QueueUserWorkItem(_ =>
                {
                    IPEndPoint liveEp;
                    Dht.KnockAndSendReliable(h20, candidates, FrameKindAutoHandshake, hsBytes, 7500, out liveEp);
                });
                if (waiter.Wait(9000))
                {
                    lock (_hsWaitLock) { return _hsWaitResult; }
                }
                error = "مخاطب در شبکه غیرمتمرکز DHT شناسایی شد، اما محدودیت NAT متقارن (Symmetric CGNAT) در شبکهٔ اپراتور مانع برقراری ارتباط مستقیم UDP گردید. لطفاً از همیار شبکه، گره شخصی یا کارت غزل آفلاین استفاده فرمایید.";
                return null;
            }
            finally
            {
                lock (_hsWaitLock) { _hsWaitEvent = null; }
                waiter.Dispose();
            }
        }

        private ContactRecord TryUdpHandshake(string host, int port, string hsPayload, int timeoutMs)
        {
            try
            {
                IPAddress ip;
                if (!IPAddress.TryParse(host, out ip))
                {
                    IPAddress[] ips = Dns.GetHostAddresses(host);
                    ip = ips.Length > 0 ? ips[0] : null;
                }
                if (ip == null || ip.AddressFamily != AddressFamily.InterNetwork) return null;
                var ep = new IPEndPoint(ip, port);
                var waiter = new ManualResetEventSlim(false);
                lock (_hsWaitLock) { _hsWaitResult = null; _hsWaitEvent = waiter; }
                try
                {
                    if (!Dht.SendReliableFrame(ep, FrameKindAutoHandshake, Encoding.UTF8.GetBytes(hsPayload), Math.Min(3000, timeoutMs)))
                        return null;
                    if (waiter.Wait(timeoutMs))
                    {
                        lock (_hsWaitLock) { return _hsWaitResult; }
                    }
                    return null;
                }
                finally
                {
                    lock (_hsWaitLock) { _hsWaitEvent = null; }
                    waiter.Dispose();
                }
            }
            catch { return null; }
        }

        public List<DiscoveredPeer> GetNearbyPeers()
        {
            long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            var list = new List<DiscoveredPeer>();
            lock (_nearby)
            {
                var stale = new List<string>();
                foreach (var kv in _nearby)
                {
                    if (now - kv.Value.SeenAt <= 7) list.Add(kv.Value);
                    else stale.Add(kv.Key);
                }
                for (int i = 0; i < stale.Count; i++) _nearby.Remove(stale[i]);
            }
            return list;
        }

        public bool IsPeerConnected(string peerId)
        {
            if (string.IsNullOrEmpty(peerId)) return false;
            lock (_peerExplicitOffline)
            {
                if (_peerExplicitOffline.Contains(peerId)) return false;
            }
            lock (_peerOnlineUntilMs)
            {
                long until;
                if (_peerOnlineUntilMs.TryGetValue(peerId, out until))
                    return until > DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            }
            return false;
        }

        public void SetActiveCall(string peerId, string callId, byte[] peerPub)
        {
            lock (_callLock)
            {
                _activeCallPeerId = peerId;
                _activeCallId = callId;
                _activeCallPeerPub = peerPub;
                var st = _store.GetOrCreatePc4State(peerId);
                _activeCallKey = (peerPub != null && _store.Me != null) ? Pc4Engine.DeriveCallKeySmart(_store.Me, peerPub, st, callId) : null;
                _activeCallFallbackKey = (peerPub != null && _store.Me != null) ? Pc3Engine.DeriveCallKey(_store.Me, peerPub, callId) : null;
                _callTxSeq = 0;
                _callReplayGuard.Reset();
            }
        }

        public void ClearActiveCall()
        {
            lock (_callLock)
            {
                _activeCallPeerId = null;
                _activeCallId = null;
                _activeCallPeerPub = null;
                _activeCallKey = null;
                _activeCallFallbackKey = null;
                _callTxSeq = 0;
                _callReplayGuard.Reset();
            }
        }

        private byte[] TryOpenActiveCallFrame(byte[] payload, out uint seq)
        {
            seq = 0;
            byte[] callKey, fbKey, pPub;
            string pId, cId;
            lock (_callLock)
            {
                callKey = _activeCallKey;
                fbKey = _activeCallFallbackKey;
                pPub = _activeCallPeerPub;
                pId = _activeCallPeerId;
                cId = _activeCallId;
            }
            if (callKey == null) return null;
            byte[] pcm = Pc3Engine.OpenCallFrame(callKey, payload, out seq);
            if (pcm == null && fbKey != null) pcm = Pc3Engine.OpenCallFrame(fbKey, payload, out seq);
            if (pcm == null && pPub != null && _store.Me != null && !string.IsNullOrEmpty(pId))
            {
                var st = _store.GetOrCreatePc4State(pId);
                byte[] fresh = Pc4Engine.DeriveCallKeySmart(_store.Me, pPub, st, cId);
                if (fresh != null)
                {
                    pcm = Pc3Engine.OpenCallFrame(fresh, payload, out seq);
                    if (pcm != null)
                    {
                        lock (_callLock) { if (_activeCallId == cId) _activeCallKey = fresh; }
                        return pcm;
                    }
                }
                if (st != null && st.RecvChains != null)
                {
                    for (int ri = st.RecvChains.Count - 1; ri >= 0 && pcm == null; ri--)
                    {
                        string pqHex = st.RecvChains[ri].PqSsHex;
                        if (!string.IsNullOrEmpty(pqHex) && pqHex.Length == 64)
                        {
                            var tmpSt = new Pc4SessionState { CallPqSecretHex = pqHex, PqSecretHex = pqHex };
                            byte[] altKey = Pc4Engine.DeriveCallKeySmart(_store.Me, pPub, tmpSt, cId);
                            if (altKey != null) pcm = Pc3Engine.OpenCallFrame(altKey, payload, out seq);
                        }
                    }
                }
                if (pcm == null && st != null && st.MyDhRing != null)
                {
                    for (int mi = st.MyDhRing.Count - 1; mi >= 0 && pcm == null; mi--)
                    {
                        string pqHex = st.MyDhRing[mi].PqSsHex;
                        if (!string.IsNullOrEmpty(pqHex) && pqHex.Length == 64)
                        {
                            var tmpSt = new Pc4SessionState { CallPqSecretHex = pqHex, PqSecretHex = pqHex };
                            byte[] altKey = Pc4Engine.DeriveCallKeySmart(_store.Me, pPub, tmpSt, cId);
                            if (altKey != null) pcm = Pc3Engine.OpenCallFrame(altKey, payload, out seq);
                        }
                    }
                }
            }
            return pcm;
        }

        public void SendCallAudioPcm(byte[] pcm)
        {
            string peerId;
            byte[] key;
            uint seq;
            lock (_callLock)
            {
                if (_activeCallKey == null || string.IsNullOrEmpty(_activeCallPeerId)) return;
                peerId = _activeCallPeerId;
                key = _activeCallKey;
                seq = ++_callTxSeq;
            }
            byte[] enc = Pc3Engine.SealCallFrame(key, seq, pcm);
            TcpClient cli = null;
            IPEndPoint udpEp = null;
            lock (_connLock)
            {
                _peers.TryGetValue(peerId, out cli);
                _udpPeers.TryGetValue(peerId, out udpEp);
            }
            if (cli != null && cli.Connected)
            {
                try { WriteFrame(cli, FrameKindCallAudio, enc); return; } catch { }
            }
            if (udpEp != null)
            {
                Dht.SendVoicePacket(udpEp, enc);
                return;
            }
            if (_bridgeConnected) SendViaBridge(peerId, FrameKindCallAudio, enc);
        }

        /* ==================== PERSONAL BRIDGE + AUTOMATIC VOLUNTEER RELAY CLIENT ==================== */

        private string PickVolunteerRelayEndpoint()
        {
            if (!_store.Prefs.DhtEnabled) return "";
            try
            {
                var vols = Dht.LookupVolunteerRelays(2000);
                for (int i = 0; i < vols.Count; i++)
                {
                    string ip = vols[i].Address.ToString();
                    if (ip == Dht.ExternalIp && vols[i].Port == ListenPort) continue;
                    if (!DirectNet.IsPrivateOrCgnatIPv4(ip)) return ip + ":" + vols[i].Port;
                }
            }
            catch { }
            return "";
        }

        private void BridgeClientLoop()
        {
            int volRetryTick = 0;
            while (_running)
            {
                string hostSpec = (_store.Prefs.BridgeHost ?? "").Trim();
                bool isAutoVolunteer = false;
                if (hostSpec.Length == 0 && _store.Me != null && _store.Prefs.DhtEnabled && !_store.Prefs.VolunteerRelayMode)
                {
                    if (volRetryTick % 4 == 0 && Dht.DhtNodeCount > 0)
                    {
                        hostSpec = PickVolunteerRelayEndpoint();
                        if (hostSpec.Length > 0) isAutoVolunteer = true;
                    }
                    volRetryTick++;
                }
                if (hostSpec.Length == 0 || _store.Me == null)
                {
                    _bridgeConnected = false;
                    _bridgeStatus = _store.Prefs.VolunteerRelayMode ? "این دستگاه همیار شبکه است (آماده کمک کور)" : "غیرفعال (جستجوی خودکار همیار)";
                    for (int i = 0; i < 30 && _running && !_bridgeReconnectRequested; i++) Thread.Sleep(100);
                    _bridgeReconnectRequested = false;
                    continue;
                }
                _bridgeReconnectRequested = false;
                string bHost; int bPort;
                ParseHostPort(hostSpec, SottoId.DefaultBridgePort, out bHost, out bPort);
                _bridgeStatus = "در حال اتصال به " + bHost + " (پورت‌های " + bPort + " / 443 / 53)...";

                TcpClient sock = DialParallel(new List<string> { bHost + ":" + bPort }, bPort, 2200);
                if (sock == null && bHost != "127.0.0.1" && bHost != "localhost")
                {
                    var stealthCands = new List<string>();
                    if (bPort != 443) stealthCands.Add(bHost + ":443");
                    if (bPort != 53) stealthCands.Add(bHost + ":53");
                    if (stealthCands.Count > 0) sock = DialParallel(stealthCands, 443, 2800);
                }
                int connectedPort = bPort;
                if (sock != null)
                {
                    var rep = sock.Client.RemoteEndPoint as IPEndPoint;
                    if (rep != null && rep.Port > 0) connectedPort = rep.Port;
                }

                if (sock == null)
                {
                    _bridgeConnected = false;
                    _bridgeStatus = "عدم دسترسی به " + bHost + " (پورت‌های " + bPort + "/443/53)";
                    int wait = _backgroundMode ? 150 : 40;
                    for (int i = 0; i < wait && _running && !_bridgeReconnectRequested; i++) Thread.Sleep(100);
                    continue;
                }

                try
                {
                    string myPubHex = Pc3Engine.ToHex(_store.Me.PubKey);
                    string myTag = GetMyBridgeTag();
                    var reg = new Dictionary<string, object>
                    {
                        { "pub", myPubHex },
                        { "tag", myTag },
                        { "sec", _store.Prefs.BridgeSecret ?? "" }
                    };
                    WriteFrame(sock, FrameBridgeRegister, Encoding.UTF8.GetBytes(_json.Serialize(reg)));

                    NetworkStream ns = sock.GetStream();
                    while (_running && sock.Connected && !_bridgeReconnectRequested)
                    {
                        byte fk;
                        byte[] payload = ReadFrame(ns, MaxAuthFrameBytes, out fk);
                        if (payload == null) break;
                        if (fk == FrameBridgeChallenge)
                        {
                            try
                            {
                                var ch = _json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(payload));
                                string bpubHex = (ch != null && ch.ContainsKey("bpub")) ? Convert.ToString(ch["bpub"]) : "";
                                string nonceHex = (ch != null && ch.ContainsKey("nonce")) ? Convert.ToString(ch["nonce"]) : "";
                                byte[] bpub = Pc3Engine.FromHex(bpubHex);
                                if (bpub.Length != 32 || string.IsNullOrEmpty(nonceHex)) break;
                                byte[] ss = X25519.SharedSecret(_store.Me.PrivKey, bpub);
                                byte[] proof = AesGcmNative.HmacSha256(ss, Encoding.UTF8.GetBytes("SOTTO-BRIDGE-AUTH-V1|" + nonceHex + "|" + myPubHex));
                                var authObj = new Dictionary<string, object>
                                {
                                    { "pub", myPubHex },
                                    { "tag", myTag },
                                    { "proof", Pc3Engine.ToHex(proof) }
                                };
                                WriteFrame(sock, FrameBridgeAuth, Encoding.UTF8.GetBytes(_json.Serialize(authObj)));
                            }
                            catch { break; }
                        }
                        else if (fk == FrameBridgeAck)
                        {
                            try
                            {
                                var ack = _json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(payload));
                                bool ok = ack != null && ack.ContainsKey("ok") && Convert.ToBoolean(ack["ok"]);
                                if (ok && !_bridgeConnected)
                                {
                                    lock (_bridgeLock) { _bridgeSock = sock; _bridgeConnected = true; }
                                    _bridgeStatus = isAutoVolunteer
                                        ? ("متصل به همیار شبکه خودکار (" + bHost + ":" + connectedPort + ")")
                                        : ("متصل به گره شخصی (" + bHost + ":" + connectedPort + ")");
                                    if (OnPeerStatusChanged != null) OnPeerStatusChanged("");
                                    ThreadPool.QueueUserWorkItem(_ => { try { FlushPendingOutbox(null); } catch { } });
                                }
                                else if (!ok && ack != null && ack.ContainsKey("err"))
                                {
                                    _bridgeStatus = Convert.ToString(ack["err"]);
                                }
                            }
                            catch { }
                        }
                        else if (fk == FrameBridgeRoute)
                        {
                            try
                            {
                                var rt = _json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(payload));
                                if (rt != null && rt.ContainsKey("b64") && rt.ContainsKey("fk"))
                                {
                                    string fromPub = rt.ContainsKey("from") ? Convert.ToString(rt["from"]) : "";
                                    byte innerFk = (byte)Convert.ToInt32(rt["fk"]);
                                    byte[] innerBytes = Convert.FromBase64String(Convert.ToString(rt["b64"]));
                                    HandleExternalFrame("bridge", null, fromPub, innerFk, innerBytes);
                                }
                            }
                            catch { }
                        }
                    }
                }
                catch { }
                finally
                {
                    lock (_bridgeLock)
                    {
                        if (ReferenceEquals(_bridgeSock, sock)) { _bridgeSock = null; _bridgeConnected = false; }
                    }
                    try { sock.Close(); } catch { }
                    if (_running && !_bridgeReconnectRequested)
                    {
                        _bridgeStatus = "در حال اتصال مجدد...";
                        for (int i = 0; i < 30 && _running && !_bridgeReconnectRequested; i++) Thread.Sleep(100);
                    }
                }
            }
        }

        private bool SendViaBridge(string targetPubOrTag, byte innerFrameKind, byte[] innerPayload)
        {
            TcpClient sock;
            lock (_bridgeLock) { sock = _bridgeSock; }
            if (sock == null || !sock.Connected || _store.Me == null) return false;
            try
            {
                var rt = new Dictionary<string, object>
                {
                    { "to", (targetPubOrTag ?? "").ToLowerInvariant() },
                    { "from", Pc3Engine.ToHex(_store.Me.PubKey) },
                    { "fk", (int)innerFrameKind },
                    { "b64", Convert.ToBase64String(innerPayload) }
                };
                WriteFrame(sock, FrameBridgeRoute, Encoding.UTF8.GetBytes(_json.Serialize(rt)));
                return true;
            }
            catch { return false; }
        }

        private void HandleUdpIncomingFrame(IPEndPoint remote, byte frameKind, byte[] payload)
        {
            HandleExternalFrame("udp", remote, "", frameKind, payload);
        }

        private void HandleExternalFrame(string transport, IPEndPoint udpRemote, string bridgeFromPub, byte frameKind, byte[] payload)
        {
            if (_store.Me == null || payload == null) return;
            string remoteIp = udpRemote != null ? udpRemote.Address.ToString() : "";

            if (frameKind == FrameKindBlindDrop)
            {
                if (_store.Prefs.HomeNodeMode || _store.Prefs.FriendMeshEnabled)
                {
                    try
                    {
                        var cap = _json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(payload));
                        if (cap != null && cap.ContainsKey("id") && cap.ContainsKey("tag") && cap.ContainsKey("wire"))
                        {
                            _store.AddBlindDrop(new BlindDropRecord
                            {
                                DropId = Convert.ToString(cap["id"]),
                                TargetTag = Convert.ToString(cap["tag"]),
                                WireText = Convert.ToString(cap["wire"]),
                                ExpiresAt = cap.ContainsKey("exp") ? Convert.ToInt64(cap["exp"]) : (DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 48 * 3600)
                            });
                        }
                    }
                    catch { }
                }
                return;
            }

            if (frameKind == FrameKindAutoHandshake)
            {
                try
                {
                    string rawHs = Encoding.UTF8.GetString(payload);
                    bool isReply = rawHs.StartsWith("REPLY\n");
                    if (isReply) rawHs = rawHs.Substring(6);
                    bool otConsumed = false;
                    if (rawHs.StartsWith("OT:"))
                    {
                        int nl = rawHs.IndexOf('\n');
                        if (nl > 3)
                        {
                            string tok = rawHs.Substring(3, nl - 3).Trim();
                            rawHs = rawHs.Substring(nl + 1);
                            if (!_store.ConsumeOneTimeToken(tok)) return;
                            otConsumed = true;
                        }
                    }
                    ContactCard peerCard = Pc3Engine.ImportContactCard(rawHs);
                    string peerHex = Pc3Engine.ToHex(peerCard.PubKey);
                    bool existedBefore = _store.FindContact(peerHex) != null;

                    // If we are waiting in ConnectViaBridgeInvite / ConnectViaDhtInvite, verify expected key!
                    bool waitingActive = false;
                    string expPub = null, expKh = null;
                    lock (_hsWaitLock)
                    {
                        waitingActive = (_hsWaitEvent != null);
                        expPub = _hsExpectedPubHex;
                        expKh = _hsExpectedKeyHashHex;
                    }
                    if (isReply || waitingActive)
                    {
                        if (!SottoId.MatchesExpectedKey(peerCard.PubKey, expPub, expKh)) return;
                    }
                    else if (!existedBefore && !otConsumed)
                    {
                        // Mandatory 128-bit one-time burn token for unsolicited new contacts!
                        return;
                    }

                    if (udpRemote != null)
                    {
                        string epStr = udpRemote.Address.ToString() + ":" + udpRemote.Port;
                        if (!peerCard.Endpoints.Contains(epStr)) peerCard.Endpoints.Insert(0, epStr);
                    }
                    var c = _store.UpsertContact(peerCard.PubKey, peerCard.DisplayName, peerCard.Port, peerCard.Endpoints);
                    if (udpRemote != null) lock (_connLock) { _udpPeers[c.Id] = udpRemote; }

                    bool wasWaiting = false;
                    lock (_hsWaitLock)
                    {
                        if (_hsWaitEvent != null)
                        {
                            _hsWaitResult = c;
                            _hsWaitEvent.Set();
                            wasWaiting = true;
                        }
                    }

                    // Reply with our own PC3 card if this was an incoming initiation (not a reply)
                    if (!isReply && !wasWaiting)
                    {
                        string myCard = "REPLY\n" + Pc3Engine.ExportContactCard(_store.Me, ListenPort, BuildMyEndpoints());
                        byte[] replyBytes = Encoding.UTF8.GetBytes(myCard);
                        if (transport == "bridge") SendViaBridge(string.IsNullOrEmpty(bridgeFromPub) ? c.Id : bridgeFromPub, FrameKindAutoHandshake, replyBytes);
                        else if (transport == "udp" && udpRemote != null) Dht.SendReliableFrame(udpRemote, FrameKindAutoHandshake, replyBytes, 3000);
                    }

                    if (!existedBefore && OnContactAdded != null) OnContactAdded(c);
                    if (OnPeerStatusChanged != null) OnPeerStatusChanged(c.Id);
                    SendPqSyncAsync(peerCard.PubKey, false);
                }
                catch { }
                return;
            }

            if (frameKind == FrameKindCallAudio)
            {
                uint seq;
                byte[] pcm = TryOpenActiveCallFrame(payload, out seq);
                if (pcm != null && _callReplayGuard.Accept(seq) && OnCallAudioReceived != null) OnCallAudioReceived(pcm);
                return;
            }

            if (frameKind == FrameKindPersian)
            {
                string wireText = Encoding.UTF8.GetString(payload);
                OpenAndDispatchWire(wireText, remoteIp, udpRemote, false);
            }
        }

        private void AcceptLoopOn(TcpListener listener)
        {
            while (_running && listener != null)
            {
                try
                {
                    TcpClient cli = listener.AcceptTcpClient();
                    string ip = "unknown";
                    var rep = cli.Client.RemoteEndPoint as IPEndPoint;
                    if (rep != null)
                    {
                        IPAddress addr = rep.Address;
                        if (addr.IsIPv4MappedToIPv6) addr = addr.MapToIPv4();
                        ip = addr.ToString();
                    }
                    bool allow = false;
                    lock (_dosLock)
                    {
                        int curIp;
                        _ipConnCounts.TryGetValue(ip, out curIp);
                        if (_totalIncomingConns < MaxIncomingConns && curIp < MaxIncomingPerIp)
                        {
                            _totalIncomingConns++;
                            _ipConnCounts[ip] = curIp + 1;
                            allow = true;
                        }
                    }
                    if (!allow) { try { cli.Close(); } catch { } continue; }
                    cli.NoDelay = true;
                    var t = new Thread(() =>
                    {
                        try { HandleClient(cli, null, false); }
                        finally
                        {
                            lock (_dosLock)
                            {
                                _totalIncomingConns = Math.Max(0, _totalIncomingConns - 1);
                                int c;
                                if (_ipConnCounts.TryGetValue(ip, out c))
                                {
                                    if (c <= 1) _ipConnCounts.Remove(ip);
                                    else _ipConnCounts[ip] = c - 1;
                                }
                            }
                        }
                    }) { IsBackground = true };
                    t.Start();
                }
                catch { if (!_running) break; }
            }
        }

        private void HandleClient(TcpClient cli, string expectedPeerId, bool handshakeDone)
        {
            string peerId = expectedPeerId;
            string remoteIp = "";
            byte[] hbChalPriv = null;
            string hbChalNonce = null;
            string hbPendingPub = null;
            string hbPendingTag = null;
            string hbAuthedPub = null;
            long rateWindowSec = 0;
            int framesInSec = 0;
            try
            {
                var rep = cli.Client.RemoteEndPoint as IPEndPoint;
                if (rep != null)
                {
                    IPAddress addr = rep.Address;
                    if (addr.IsIPv4MappedToIPv6) addr = addr.MapToIPv4();
                    remoteIp = addr.ToString();
                }
                if (!handshakeDone) cli.ReceiveTimeout = PreAuthTimeoutMs;
                NetworkStream ns = cli.GetStream();
                while (_running && cli.Connected)
                {
                    bool isAuthed = handshakeDone || !string.IsNullOrEmpty(peerId) || !string.IsNullOrEmpty(hbAuthedPub);
                    int maxLen = isAuthed ? MaxAuthFrameBytes : MaxPreAuthFrameBytes;
                    byte frameKind;
                    byte[] payload = ReadFrame(ns, maxLen, out frameKind);
                    if (payload == null) break;

                    long nowSec = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                    if (nowSec != rateWindowSec) { rateWindowSec = nowSec; framesInSec = 0; }
                    if (++framesInSec > 60) break;

                    if (frameKind == FrameKindKeepalive) continue;

                    if (frameKind == FrameBridgeRegister && (_store.Prefs.HomeNodeMode || _store.Prefs.VolunteerRelayMode))
                    {
                        try
                        {
                            var reg = _json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(payload));
                            string sec = (reg != null && reg.ContainsKey("sec")) ? Convert.ToString(reg["sec"]) : "";
                            if (!string.IsNullOrEmpty(_store.Prefs.BridgeSecret) && sec != _store.Prefs.BridgeSecret)
                            {
                                WriteFrame(cli, FrameBridgeAck, Encoding.UTF8.GetBytes(_json.Serialize(new Dictionary<string, object> { { "ok", false }, { "err", "رمز گره خانگی اشتباه است" } })));
                                break;
                            }
                            string rpub = (reg != null && reg.ContainsKey("pub")) ? Convert.ToString(reg["pub"]).ToLowerInvariant() : "";
                            if (rpub.Length == 64)
                            {
                                string rtag = (reg.ContainsKey("tag") ? Convert.ToString(reg["tag"]) : rpub.Substring(0, 8)).ToLowerInvariant();
                                byte[] bPriv, bPub;
                                X25519.GenerateKeyPair(out bPriv, out bPub);
                                hbChalPriv = bPriv;
                                hbChalNonce = Pc3Engine.ToHex(AesGcmNative.RandomBytes(32));
                                hbPendingPub = rpub;
                                hbPendingTag = rtag;
                                WriteFrame(cli, FrameBridgeChallenge, Encoding.UTF8.GetBytes(_json.Serialize(new Dictionary<string, object>
                                {
                                    { "bpub", Pc3Engine.ToHex(bPub) },
                                    { "nonce", hbChalNonce }
                                })));
                            }
                        }
                        catch { break; }
                        continue;
                    }

                    if (frameKind == FrameBridgeAuth && (_store.Prefs.HomeNodeMode || _store.Prefs.VolunteerRelayMode))
                    {
                        try
                        {
                            if (hbChalPriv == null || string.IsNullOrEmpty(hbChalNonce) || string.IsNullOrEmpty(hbPendingPub)) break;
                            var auth = _json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(payload));
                            string proofHex = (auth != null && auth.ContainsKey("proof")) ? Convert.ToString(auth["proof"]).ToLowerInvariant() : "";
                            byte[] proofBytes = Pc3Engine.FromHex(proofHex);
                            byte[] peerPubBytes = Pc3Engine.FromHex(hbPendingPub);
                            if (proofBytes.Length != 32 || peerPubBytes.Length != 32) break;
                            byte[] ss = X25519.SharedSecret(hbChalPriv, peerPubBytes);
                            byte[] exp = AesGcmNative.HmacSha256(ss, Encoding.UTF8.GetBytes("SOTTO-BRIDGE-AUTH-V1|" + hbChalNonce + "|" + hbPendingPub));
                            hbChalPriv = null;
                            hbChalNonce = null;
                            if (!AesGcmNative.ConstantTimeEquals(proofBytes, exp))
                            {
                                WriteFrame(cli, FrameBridgeAck, Encoding.UTF8.GetBytes(_json.Serialize(new Dictionary<string, object> { { "ok", false }, { "err", "اثبات مالکیت کلید نامعتبر است" } })));
                                break;
                            }
                            cli.ReceiveTimeout = 0;
                            hbAuthedPub = hbPendingPub;
                            string rpub = hbPendingPub;
                            string rtag = hbPendingTag;
                            List<Dictionary<string, object>> queued = null;
                            lock (_homeBridgeLock)
                            {
                                _homeBridgeByPub[rpub] = cli;
                                _homeBridgeTagToPub[rtag] = rpub;
                                if (_homeBridgeMailbox.TryGetValue(rpub, out queued)) _homeBridgeMailbox.Remove(rpub);
                            }
                            WriteFrame(cli, FrameBridgeAck, Encoding.UTF8.GetBytes(_json.Serialize(new Dictionary<string, object> { { "ok", true }, { "online", true }, { "tag", rtag } })));
                            if (queued != null)
                            {
                                for (int qi = 0; qi < queued.Count; qi++)
                                    WriteFrame(cli, FrameBridgeRoute, Encoding.UTF8.GetBytes(_json.Serialize(queued[qi])));
                            }
                        }
                        catch { break; }
                        continue;
                    }

                    if (frameKind == FrameBridgeRoute && (_store.Prefs.HomeNodeMode || _store.Prefs.VolunteerRelayMode))
                    {
                        if (string.IsNullOrEmpty(hbAuthedPub)) break;
                        try
                        {
                            var rt = _json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(payload));
                            if (rt != null && rt.ContainsKey("to"))
                            {
                                string rawTo = Convert.ToString(rt["to"]).ToLowerInvariant();
                                string targetPub = "";
                                TcpClient targetSock = null;
                                lock (_homeBridgeLock)
                                {
                                    if (rawTo.Length == 64) targetPub = rawTo;
                                    else _homeBridgeTagToPub.TryGetValue(rawTo, out targetPub);
                                    if (!string.IsNullOrEmpty(targetPub)) _homeBridgeByPub.TryGetValue(targetPub, out targetSock);
                                }
                                // If destination is THIS Home Node itself, deliver locally!
                                if (_store.Me != null && (targetPub == Pc3Engine.ToHex(_store.Me.PubKey) || rawTo == GetMyBridgeTag()))
                                {
                                    string fromPub = rt.ContainsKey("from") ? Convert.ToString(rt["from"]) : "";
                                    byte innerFk = (byte)Convert.ToInt32(rt["fk"]);
                                    byte[] innerBytes = Convert.FromBase64String(Convert.ToString(rt["b64"]));
                                    HandleExternalFrame("bridge", null, fromPub, innerFk, innerBytes);
                                    WriteFrame(cli, FrameBridgeAck, Encoding.UTF8.GetBytes(_json.Serialize(new Dictionary<string, object> { { "ok", true }, { "online", true }, { "delivered", true } })));
                                }
                                else
                                {
                                    bool sentLive = false;
                                    bool peerAlive = targetSock != null && targetSock.Connected;
                                    if (peerAlive)
                                    {
                                        try { if (targetSock.Client.Poll(0, SelectMode.SelectRead) && targetSock.Client.Available == 0) peerAlive = false; }
                                        catch { peerAlive = false; }
                                    }
                                    if (peerAlive)
                                    {
                                        try
                                        {
                                            WriteFrame(targetSock, FrameBridgeRoute, payload);
                                            sentLive = true;
                                        }
                                        catch
                                        {
                                            peerAlive = false;
                                        }
                                    }
                                    if (!peerAlive && targetSock != null)
                                    {
                                        lock (_homeBridgeLock)
                                        {
                                            TcpClient cur;
                                            if (_homeBridgeByPub.TryGetValue(targetPub, out cur) && ReferenceEquals(cur, targetSock))
                                                _homeBridgeByPub.Remove(targetPub);
                                        }
                                    }
                                    if (sentLive)
                                    {
                                        WriteFrame(cli, FrameBridgeAck, Encoding.UTF8.GetBytes(_json.Serialize(new Dictionary<string, object> { { "ok", true }, { "online", true }, { "delivered", true } })));
                                    }
                                    else if (!string.IsNullOrEmpty(targetPub))
                                    {
                                        lock (_homeBridgeLock)
                                        {
                                            List<Dictionary<string, object>> q;
                                            if (!_homeBridgeMailbox.TryGetValue(targetPub, out q)) { q = new List<Dictionary<string, object>>(); _homeBridgeMailbox[targetPub] = q; }
                                            if (q.Count >= 200) q.RemoveAt(0);
                                            q.Add(rt);
                                        }
                                        WriteFrame(cli, FrameBridgeAck, Encoding.UTF8.GetBytes(_json.Serialize(new Dictionary<string, object> { { "ok", true }, { "online", false }, { "queued", true } })));
                                    }
                                }
                            }
                        }
                        catch { }
                        continue;
                    }

                    if (frameKind == FrameKindBlindDrop)
                    {
                        if (_store.Prefs.HomeNodeMode || _store.Prefs.FriendMeshEnabled)
                        {
                            try
                            {
                                var cap = _json.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(payload));
                                if (cap != null && cap.ContainsKey("id") && cap.ContainsKey("tag") && cap.ContainsKey("wire"))
                                {
                                    var drop = new BlindDropRecord
                                    {
                                        DropId = Convert.ToString(cap["id"]),
                                        TargetTag = Convert.ToString(cap["tag"]),
                                        WireText = Convert.ToString(cap["wire"]),
                                        ExpiresAt = cap.ContainsKey("exp") ? Convert.ToInt64(cap["exp"]) : (DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 48 * 3600)
                                    };
                                    _store.AddBlindDrop(drop);
                                }
                            }
                            catch { }
                        }
                        continue;
                    }

                    if (frameKind == FrameKindAutoHandshake)
                    {
                        if (_store.Me == null) continue;
                        try
                        {
                            string rawHs = Encoding.UTF8.GetString(payload);
                            bool otConsumed = false;
                            if (rawHs.StartsWith("OT:"))
                            {
                                int nl = rawHs.IndexOf('\n');
                                if (nl > 3)
                                {
                                    string tok = rawHs.Substring(3, nl - 3).Trim();
                                    rawHs = rawHs.Substring(nl + 1);
                                    if (!_store.ConsumeOneTimeToken(tok)) { cli.Close(); break; }
                                    otConsumed = true;
                                }
                            }
                            ContactCard peerCard = Pc3Engine.ImportContactCard(rawHs);
                            bool existedBefore = _store.FindContact(Pc3Engine.ToHex(peerCard.PubKey)) != null;
                            if (!existedBefore && !otConsumed)
                            {
                                // Mandatory 128-bit one-time burn token for unsolicited new contacts!
                                cli.Close();
                                break;
                            }
                            cli.ReceiveTimeout = 0;
                            if (!string.IsNullOrEmpty(remoteIp))
                            {
                                string epStr = remoteIp.Contains(":") ? "[" + remoteIp + "]" : remoteIp;
                                if (!peerCard.Endpoints.Contains(epStr)) peerCard.Endpoints.Insert(0, epStr);
                            }
                            var c = _store.UpsertContact(peerCard.PubKey, peerCard.DisplayName, peerCard.Port, peerCard.Endpoints);
                            peerId = c.Id;
                            if (!handshakeDone)
                            {
                                handshakeDone = true;
                                var probe = LastProbe ?? DirectNet.ProbeAll(ListenPort, false);
                                string myCard = Pc3Engine.ExportContactCard(_store.Me, ListenPort, probe.AllDirectEndpoints());
                                WriteFrame(cli, FrameKindAutoHandshake, Encoding.UTF8.GetBytes(myCard));
                            }
                            RegisterPeerSocket(peerId, cli);
                            if (!existedBefore && OnContactAdded != null) OnContactAdded(c);
                            if (OnPeerStatusChanged != null) OnPeerStatusChanged(peerId);
                            SendPqSyncAsync(peerCard.PubKey, false);
                        }
                        catch { }
                        continue;
                    }

                    if (frameKind == FrameKindCallAudio)
                    {
                        uint seq;
                        byte[] pcm = TryOpenActiveCallFrame(payload, out seq);
                        if (pcm != null && _callReplayGuard.Accept(seq) && OnCallAudioReceived != null) OnCallAudioReceived(pcm);
                        continue;
                    }

                    string wireText = Encoding.UTF8.GetString(payload);
                    if (_store.Me == null) continue;

                    var opened = Pc4Engine.OpenFromWireSmart(_store.Me, wireText, pid => _store.GetOrCreatePc4State(pid));
                    if (opened.IsReplay) continue;
                    if (opened.NeedPqSync)
                    {
                        if (opened.SenderPub != null && opened.SenderPub.Length == 32) SendPqSyncAsync(opened.SenderPub, false);
                        continue;
                    }
                    if (!opened.Ok) continue;
                    if (!opened.UsedPc4 && IsPc3Replay(wireText)) continue;
                    string sid = Pc3Engine.ToHex(opened.SenderPub);
                    // Anti-downgrade: once peer has confirmed PC4 (Post-Quantum), reject legacy PC3 packets!
                    var stCheckTcp = _store.FindContact(sid);
                    if (!opened.UsedPc4 && stCheckTcp != null && stCheckTcp.Pc4 != null && stCheckTcp.Pc4.PeerConfirmedPc4)
                    {
                        string ptPeek = Encoding.UTF8.GetString(opened.Plaintext);
                        if (!ptPeek.Contains("\"t\":\"pq_sync\"")) continue;
                    }
                    if (opened.UsedPc4) _store.Save();
                    if (string.IsNullOrEmpty(peerId))
                    {
                        peerId = sid;
                        RegisterPeerSocket(peerId, cli);
                    }
                    ProcessDecryptedPayload(sid, opened.SenderPub, remoteIp, wireText, Encoding.UTF8.GetString(opened.Plaintext), false);
                }
            }
            catch { }
            finally
            {
                lock (_homeBridgeLock)
                {
                    string deadKey = null;
                    foreach (var kv in _homeBridgeByPub)
                        if (ReferenceEquals(kv.Value, cli)) { deadKey = kv.Key; break; }
                    if (deadKey != null) _homeBridgeByPub.Remove(deadKey);
                }
                if (!string.IsNullOrEmpty(peerId))
                {
                    lock (_connLock)
                    {
                        TcpClient cur;
                        if (_peers.TryGetValue(peerId, out cur) && ReferenceEquals(cur, cli))
                            _peers.Remove(peerId);
                    }
                    if (OnPeerStatusChanged != null) OnPeerStatusChanged(peerId);
                }
                try { cli.Close(); } catch { }
            }
        }

        private void RegisterPeerSocket(string peerId, TcpClient cli)
        {
            lock (_connLock)
            {
                TcpClient old;
                if (_peers.TryGetValue(peerId, out old) && old != null && !ReferenceEquals(old, cli))
                {
                    try { old.Close(); } catch { }
                }
                _peers[peerId] = cli;
            }
            // Deliver any waiting blind-mesh drops & pending outbox messages automatically!
            ThreadPool.QueueUserWorkItem(_ =>
            {
                DeliverBlindDropsToConnectedPeer(peerId, cli);
                FlushPendingOutbox(peerId);
                SendSyncHaveAsync(peerId);
            });
            if (OnPeerStatusChanged != null) OnPeerStatusChanged(peerId);
        }

        private void SendSyncHaveAsync(string peerId, bool force = false)
        {
            if (_store.Me == null || string.IsNullOrEmpty(peerId)) return;
            var contact = _store.FindContact(peerId);
            if (contact == null || contact.IsSelf) return;
            long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            lock (_lastSyncSentMs)
            {
                long prev;
                if (!force && _lastSyncSentMs.TryGetValue(peerId, out prev) && now - prev < 15000) return;
                _lastSyncSentMs[peerId] = now;
            }
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    var ids = _store.GetRecentMessageIds(peerId, 80);
                    var obj = new Dictionary<string, object> { { "t", "sync_have" }, { "ids", ids }, { "pqek", GetMyPqEkB64() } };
                    byte[] peerPub = Pc3Engine.FromHex(contact.PubHex);
                    var env = SealSmart(peerPub, 1, Encoding.UTF8.GetBytes(_json.Serialize(obj)), false);
                    DeliverFrameMultiPath(contact, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText), null);
                }
                catch { }
            });
        }

        private void TouchPeerOnline(string peerId)
        {
            lock (_peerExplicitOffline) { _peerExplicitOffline.Remove(peerId); }
            lock (_peerOnlineUntilMs) { _peerOnlineUntilMs[peerId] = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() + 22000L; }
            _store.UpdateContactLastSeen(peerId, DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        }

        private void ProcessDecryptedPayload(string peerId, byte[] senderPub, string remoteIp, string wireText, string jsonStr, bool viaRelay)
        {
            var obj = _json.Deserialize<Dictionary<string, object>>(jsonStr);
            if (obj == null || !obj.ContainsKey("t")) return;
            string type = Convert.ToString(obj["t"]);
            if (type != "presence" && type != "ack") TouchPeerOnline(peerId);

            if (type == "presence")
            {
                string st = obj.ContainsKey("st") ? Convert.ToString(obj["st"]) : "online";
                long ts = obj.ContainsKey("ts") ? Convert.ToInt64(obj["ts"]) : DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                if (st == "offline")
                {
                    lock (_peerOnlineUntilMs) { _peerOnlineUntilMs.Remove(peerId); }
                    lock (_peerExplicitOffline) { _peerExplicitOffline.Add(peerId); }
                    _store.UpdateContactLastSeen(peerId, ts);
                }
                else
                {
                    lock (_peerExplicitOffline) { _peerExplicitOffline.Remove(peerId); }
                    lock (_peerOnlineUntilMs) { _peerOnlineUntilMs[peerId] = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() + 22000L; }
                    _store.UpdateContactLastSeen(peerId, ts);
                }
                if (OnPeerStatusChanged != null) OnPeerStatusChanged(peerId);
                return;
            }

            if (type == "read")
            {
                bool changed = false;
                if (obj.ContainsKey("ids") && obj["ids"] is System.Collections.IEnumerable)
                {
                    foreach (object item in (System.Collections.IEnumerable)obj["ids"])
                    {
                        string id = Convert.ToString(item);
                        if (!string.IsNullOrEmpty(id))
                        {
                            _store.MarkRead(id);
                            changed = true;
                        }
                    }
                }
                if (obj.ContainsKey("all") && obj["all"] is bool && (bool)obj["all"])
                {
                    _store.MarkAllSentReadForPeer(peerId);
                    changed = true;
                }
                if (changed && OnMessageUpdated != null) OnMessageUpdated(peerId);
                return;
            }

            if (type == "typing")
            {
                lock (_peerTypingUntilMs) { _peerTypingUntilMs[peerId] = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() + 4500L; }
                if (OnPeerStatusChanged != null) OnPeerStatusChanged(peerId);
                return;
            }

            if (type == "react")
            {
                string mid = obj.ContainsKey("id") ? Convert.ToString(obj["id"]) : "";
                string em = obj.ContainsKey("em") ? Convert.ToString(obj["em"]) : "";
                if (!string.IsNullOrEmpty(mid))
                {
                    _store.SetMessageReaction(mid, em);
                    if (OnMessageUpdated != null) OnMessageUpdated(peerId);
                }
                return;
            }

            if (type == "edit")
            {
                string mid = obj.ContainsKey("id") ? Convert.ToString(obj["id"]) : "";
                string nb = obj.ContainsKey("body") ? Convert.ToString(obj["body"]) : "";
                if (!string.IsNullOrEmpty(mid))
                {
                    _store.EditMessageBody(mid, nb);
                    if (OnMessageUpdated != null) OnMessageUpdated(peerId);
                }
                return;
            }

            if (type == "del")
            {
                string mid = obj.ContainsKey("id") ? Convert.ToString(obj["id"]) : "";
                if (!string.IsNullOrEmpty(mid))
                {
                    _store.MarkMessageDeletedForEveryone(mid);
                    if (OnMessageUpdated != null) OnMessageUpdated(peerId);
                }
                return;
            }

            if (type == "profile")
            {
                string pName = obj.ContainsKey("name") ? Convert.ToString(obj["name"]) : "";
                string pBio = obj.ContainsKey("bio") ? Convert.ToString(obj["bio"]) : null;
                string pAv = obj.ContainsKey("avatar") ? Convert.ToString(obj["avatar"]) : null;
                _store.UpdateContactProfile(peerId, pName, pBio, pAv);
                if (OnPeerStatusChanged != null) OnPeerStatusChanged(peerId);
                return;
            }

            if (type == "pq_sync")
            {
                var c = _store.FindContact(peerId) ?? _store.UpsertContact(senderPub, "", 48291, null);
                TryApplyPeerPqEk(c, obj);
                bool isReply = obj.ContainsKey("reply") && obj["reply"] is bool && (bool)obj["reply"];
                if (!isReply) SendPqSyncAsync(senderPub, true);
                if (OnPeerStatusChanged != null) OnPeerStatusChanged(peerId);
                return;
            }

            if (type == "hello")
            {
                string name = obj.ContainsKey("name") ? Convert.ToString(obj["name"]) : "";
                int pPort = obj.ContainsKey("port") ? Convert.ToInt32(obj["port"]) : 48291;
                var eps = new List<string>();
                if (!string.IsNullOrEmpty(remoteIp)) eps.Add(remoteIp.Contains(":") ? "[" + remoteIp + "]" : remoteIp);
                var c = _store.UpsertContact(senderPub, name, pPort, eps);
                bool hadPq = c.Pc4 != null && c.Pc4.HasPeerPqEk;
                TryApplyPeerPqEk(c, obj);
                if (!hadPq && c.Pc4 != null && c.Pc4.HasPeerPqEk) SendPqSyncAsync(senderPub, true);
                if (OnPeerStatusChanged != null) OnPeerStatusChanged(peerId);
                return;
            }

            if (type == "hs")
            {
                string ot = obj.ContainsKey("ot") ? Convert.ToString(obj["ot"]) : "";
                bool isReply = obj.ContainsKey("reply") && obj["reply"] is bool && (bool)obj["reply"];
                if (!isReply && !string.IsNullOrEmpty(ot) && !_store.ConsumeOneTimeToken(ot)) return;

                string hName = obj.ContainsKey("name") ? Convert.ToString(obj["name"]) : "";
                int hPort = obj.ContainsKey("port") ? Convert.ToInt32(obj["port"]) : 48291;
                string hEpsStr = obj.ContainsKey("eps") ? Convert.ToString(obj["eps"]) : "";
                var hEps = new List<string>();
                if (!string.IsNullOrEmpty(hEpsStr))
                {
                    string[] sp = hEpsStr.Split(new char[] { ',' }, StringSplitOptions.RemoveEmptyEntries);
                    for (int i = 0; i < sp.Length; i++) hEps.Add(sp[i].Trim());
                }
                if (!string.IsNullOrEmpty(remoteIp))
                {
                    string epStr = remoteIp.Contains(":") ? "[" + remoteIp + "]" : remoteIp;
                    if (!hEps.Contains(epStr)) hEps.Insert(0, epStr);
                }
                bool existed = _store.FindContact(peerId) != null;
                var c = _store.UpsertContact(senderPub, hName, hPort, hEps);
                TryApplyPeerPqEk(c, obj);

                bool wasWaiting = false;
                lock (_hsWaitLock)
                {
                    if (_hsWaitEvent != null) { _hsWaitResult = c; _hsWaitEvent.Set(); wasWaiting = true; }
                }
                if (!isReply && !wasWaiting && _store.Me != null)
                {
                    var repObj = new Dictionary<string, object>
                    {
                        { "t", "hs" }, { "name", _store.Me.DisplayName ?? "کاربر آبسیدین" },
                        { "port", ListenPort }, { "eps", string.Join(",", BuildMyEndpoints().ToArray()) },
                        { "ot", "" }, { "pqek", GetMyPqEkB64() }, { "reply", true }
                    };
                    var repEnv = SealSmart(senderPub, 5, Encoding.UTF8.GetBytes(_json.Serialize(repObj)), true);
                    ThreadPool.QueueUserWorkItem(_ => DeliverFrameMultiPath(c, FrameKindPersian, Encoding.UTF8.GetBytes(repEnv.WireText), null));
                }
                if (!existed && OnContactAdded != null) OnContactAdded(c);
                if (OnPeerStatusChanged != null) OnPeerStatusChanged(c.Id);
                SendSyncHaveAsync(c.Id, true);
                return;
            }

            if (type == "sync_have")
            {
                var remoteIds = new HashSet<string>();
                var rawIds = obj.ContainsKey("ids") ? obj["ids"] as System.Collections.IEnumerable : null;
                if (rawIds != null)
                {
                    foreach (object it in rawIds) { string sidStr = Convert.ToString(it); if (!string.IsNullOrEmpty(sidStr)) remoteIds.Add(sidStr); }
                }
                var c = _store.FindContact(peerId);
                if (c != null && !c.IsSelf)
                {
                    TryApplyPeerPqEk(c, obj);
                    var missing = _store.GetSentMessagesMissingFrom(peerId, remoteIds, 30);
                    if (missing.Count > 0)
                    {
                        byte[] pPub = Pc3Engine.FromHex(c.PubHex);
                        ThreadPool.QueueUserWorkItem(_ =>
                        {
                            for (int i = 0; i < missing.Count; i++)
                            {
                                var mm = missing[i];
                                string w = mm.WireText;
                                if (mm.Kind == "text")
                                {
                                    var pObj = new Dictionary<string, object>
                                    {
                                        { "t", "msg" }, { "id", mm.Id }, { "name", _store.Me.DisplayName },
                                        { "port", ListenPort }, { "body", mm.Body ?? "" }, { "ts", mm.Timestamp }
                                    };
                                    w = SealSmart(pPub, 2, Encoding.UTF8.GetBytes(_json.Serialize(pObj)), false).WireText;
                                }
                                DeliverFrameMultiPath(c, FrameKindPersian, Encoding.UTF8.GetBytes(w), mm.Id);
                            }
                        });
                    }
                    SendSyncHaveAsync(peerId);
                }
                return;
            }

            if (type == "ack")
            {
                string ackId = obj.ContainsKey("id") ? Convert.ToString(obj["id"]) : "";
                if (!string.IsNullOrEmpty(ackId))
                {
                    ManualResetEventSlim wEv = null;
                    lock (_ackWaiters) { _ackWaiters.TryGetValue(ackId, out wEv); }
                    if (wEv != null) { try { wEv.Set(); } catch { } }
                    _store.MarkAcked(ackId);
                    if (OnMessageUpdated != null) OnMessageUpdated(peerId);
                }
                return;
            }

            if (type == "msg")
            {
                string senderName = obj.ContainsKey("name") ? Convert.ToString(obj["name"]) : "";
                int pPort = obj.ContainsKey("port") ? Convert.ToInt32(obj["port"]) : 48291;
                var eps = new List<string>();
                if (!string.IsNullOrEmpty(remoteIp)) eps.Add(remoteIp.Contains(":") ? "[" + remoteIp + "]" : remoteIp);
                bool existed = _store.FindContact(peerId) != null;
                var c = _store.UpsertContact(senderPub, senderName, pPort, eps);
                TryApplyPeerPqEk(c, obj);
                lock (_peerTypingUntilMs) { _peerTypingUntilMs.Remove(peerId); }

                var m = new MessageRecord
                {
                    Id = obj.ContainsKey("id") ? Convert.ToString(obj["id"]) : Guid.NewGuid().ToString("N"),
                    PeerId = peerId,
                    FromMe = false,
                    Kind = "text",
                    Body = obj.ContainsKey("body") ? Convert.ToString(obj["body"]) : "",
                    ReplyToId = obj.ContainsKey("rid") ? Convert.ToString(obj["rid"]) : "",
                    ReplyToSender = obj.ContainsKey("rsnd") ? Convert.ToString(obj["rsnd"]) : "",
                    ReplyToBody = obj.ContainsKey("rbdy") ? Convert.ToString(obj["rbdy"]) : "",
                    WireText = wireText,
                    Timestamp = obj.ContainsKey("ts") ? Convert.ToInt64(obj["ts"]) : DateTimeOffset.UtcNow.ToUnixTimeSeconds(),
                    Delivered = true
                };
                bool isNew = _store.AddMessage(m);
                if (viaRelay)
                {
                    lock (_tcpFailUntilMs) { _tcpFailUntilMs[peerId] = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() + 30000L; }
                }
                if (!existed && OnContactAdded != null) OnContactAdded(c);
                SendDeliveryAckAsync(peerId, senderPub, m.Id, viaRelay);
                if (isNew)
                {
                    if (ActiveChatPeerId == peerId && !_backgroundMode)
                    {
                        _store.MarkRead(m.Id);
                        var ct = _store.FindContact(peerId);
                        if (ct != null && ct.Unread > 0) { ct.Unread = 0; _store.Save(); }
                        SendReadReceiptAsync(peerId, true, new List<string> { m.Id });
                    }
                    else
                        _store.IncrementUnread(peerId);
                    if (OnMessageReceived != null) OnMessageReceived(m);
                }
                SendSyncHaveAsync(peerId, !existed);
                return;
            }

            if (type == "file")
            {
                string senderName = obj.ContainsKey("name") ? Convert.ToString(obj["name"]) : "";
                int pPort = obj.ContainsKey("port") ? Convert.ToInt32(obj["port"]) : 48291;
                var eps = new List<string>();
                if (!string.IsNullOrEmpty(remoteIp)) eps.Add(remoteIp.Contains(":") ? "[" + remoteIp + "]" : remoteIp);
                _store.UpsertContact(senderPub, senderName, pPort, eps);

                string fname = obj.ContainsKey("fname") ? Convert.ToString(obj["fname"]) : "file.bin";
                string mime = obj.ContainsKey("mime") ? Convert.ToString(obj["mime"]) : "application/octet-stream";
                string fkind = obj.ContainsKey("kind") ? Convert.ToString(obj["kind"]) : "file";
                string b64 = obj.ContainsKey("data") ? Convert.ToString(obj["data"]) : "";
                string caption = obj.ContainsKey("body") ? Convert.ToString(obj["body"]) : "";
                int dur = obj.ContainsKey("dur") ? Convert.ToInt32(obj["dur"]) : 0;

                byte[] fileBytes = Convert.FromBase64String(b64);
                string savedPath = _store.SaveMediaFile(fname, fileBytes);

                var m = new MessageRecord
                {
                    Id = obj.ContainsKey("id") ? Convert.ToString(obj["id"]) : Guid.NewGuid().ToString("N"),
                    PeerId = peerId,
                    FromMe = false,
                    Kind = fkind,
                    Body = caption,
                    FileName = fname,
                    Mime = mime,
                    LocalPath = savedPath,
                    FileSize = fileBytes.Length,
                    DurationSec = dur,
                    ReplyToId = obj.ContainsKey("rid") ? Convert.ToString(obj["rid"]) : "",
                    ReplyToSender = obj.ContainsKey("rsnd") ? Convert.ToString(obj["rsnd"]) : "",
                    ReplyToBody = obj.ContainsKey("rbdy") ? Convert.ToString(obj["rbdy"]) : "",
                    WireText = wireText,
                    Timestamp = obj.ContainsKey("ts") ? Convert.ToInt64(obj["ts"]) : DateTimeOffset.UtcNow.ToUnixTimeSeconds(),
                    Delivered = true
                };
                bool isNewFile = _store.AddMessage(m);
                SendDeliveryAckAsync(peerId, senderPub, m.Id, viaRelay);
                if (isNewFile)
                {
                    if (ActiveChatPeerId == peerId && !_backgroundMode)
                    {
                        _store.MarkRead(m.Id);
                        var ct = _store.FindContact(peerId);
                        if (ct != null && ct.Unread > 0) { ct.Unread = 0; _store.Save(); }
                        SendReadReceiptAsync(peerId, true, new List<string> { m.Id });
                    }
                    else
                        _store.IncrementUnread(peerId);
                    if (OnMessageReceived != null) OnMessageReceived(m);
                }
                return;
            }

            if (type == "intro")
            {
                string fpub = obj.ContainsKey("fpub") ? Convert.ToString(obj["fpub"]) : "";
                string fname = obj.ContainsKey("fname") ? Convert.ToString(obj["fname"]) : "مخاطب";
                int fport = obj.ContainsKey("fport") ? Convert.ToInt32(obj["fport"]) : 48291;
                string feps = obj.ContainsKey("feps") ? Convert.ToString(obj["feps"]) : "";
                var m = new MessageRecord
                {
                    Id = obj.ContainsKey("id") ? Convert.ToString(obj["id"]) : Guid.NewGuid().ToString("N"),
                    PeerId = peerId, FromMe = false, Kind = "intro",
                    Body = "معرفی مخاطب: " + fname,
                    IntroPubHex = fpub, IntroName = fname, IntroPort = fport, IntroEndpoints = feps,
                    WireText = wireText,
                    Timestamp = obj.ContainsKey("ts") ? Convert.ToInt64(obj["ts"]) : DateTimeOffset.UtcNow.ToUnixTimeSeconds(),
                    Delivered = true
                };
                bool isNewFile = _store.AddMessage(m);
                SendDeliveryAckAsync(peerId, senderPub, m.Id, viaRelay);
                if (isNewFile)
                {
                    if (ActiveChatPeerId == peerId && !_backgroundMode)
                    {
                        _store.MarkRead(m.Id);
                        var ct = _store.FindContact(peerId);
                        if (ct != null && ct.Unread > 0) { ct.Unread = 0; _store.Save(); }
                        SendReadReceiptAsync(peerId, true, new List<string> { m.Id });
                    }
                    else
                        _store.IncrementUnread(peerId);
                    if (OnMessageReceived != null) OnMessageReceived(m);
                }
                return;
            }

            if (type == "call")
            {
                string act = obj.ContainsKey("act") ? Convert.ToString(obj["act"]) : "";
                string cid = obj.ContainsKey("callId") ? Convert.ToString(obj["callId"]) : "";
                string nm = obj.ContainsKey("name") ? Convert.ToString(obj["name"]) : "";
                ContactRecord c = _store.FindContact(peerId);
                if (string.IsNullOrEmpty(nm) && c != null) nm = c.Name;
                if (OnCallSignal != null)
                {
                    OnCallSignal(new CallEventArgs { PeerId = peerId, PeerName = nm, CallId = cid, Action = act });
                }
            }
        }

        private TcpClient EnsureConnected(ContactRecord contact)
        {
            if (contact == null) return null;
            lock (_connLock)
            {
                TcpClient existing;
                if (_peers.TryGetValue(contact.Id, out existing) && existing != null && existing.Connected)
                    return existing;
            }

            // Build candidate endpoints: nearby LAN discovery + contact saved endpoints
            var candidates = new List<string>();
            lock (_nearby)
            {
                DiscoveredPeer dp;
                if (_nearby.TryGetValue(contact.Id, out dp))
                    candidates.Add(dp.Ip + ":" + dp.Port);
            }
            for (int i = 0; i < contact.Endpoints.Count; i++)
            {
                string ep = contact.Endpoints[i];
                if (!candidates.Contains(ep)) candidates.Add(ep);
            }

            TcpClient winner = DialParallel(candidates, contact.Port > 0 ? contact.Port : 48291, 1500);
            if (winner == null) return null;

            RegisterPeerSocket(contact.Id, winner);
            var rx = new Thread(() => HandleClient(winner, contact.Id, true)) { IsBackground = true };
            rx.Start();

            // Send authenticated hello (carrying our ML-KEM-768 PQ public key!)
            try
            {
                var hello = new Dictionary<string, object>
                {
                    { "t", "hello" },
                    { "name", _store.Me.DisplayName },
                    { "port", ListenPort },
                    { "pqek", GetMyPqEkB64() }
                };
                byte[] peerPub = Pc3Engine.FromHex(contact.PubHex);
                var env = SealSmart(peerPub, 1, Encoding.UTF8.GetBytes(_json.Serialize(hello)), false);
                WriteFrame(winner, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText));
            }
            catch { }

            return winner;
        }

        private static TcpClient DialParallel(List<string> endpoints, int defaultPort, int timeoutMs)
        {
            if (endpoints == null || endpoints.Count == 0) return null;
            TcpClient winner = null;
            var gate = new object();
            var done = new ManualResetEventSlim(false);
            int remaining = endpoints.Count;

            for (int i = 0; i < endpoints.Count; i++)
            {
                string raw = endpoints[i];
                var t = new Thread(() =>
                {
                    TcpClient cli = null;
                    try
                    {
                        string host;
                        int port;
                        ParseHostPort(raw, defaultPort, out host, out port);
                        IPAddress ip;
                        if (!IPAddress.TryParse(host, out ip))
                        {
                            try { IPAddress[] ips = Dns.GetHostAddresses(host); if (ips.Length > 0) ip = ips[0]; } catch { ip = null; }
                        }
                        if (ip != null)
                        {
                            cli = new TcpClient(ip.AddressFamily);
                            cli.NoDelay = true;
                            var ar = cli.BeginConnect(ip, port, null, null);
                            if (ar.AsyncWaitHandle.WaitOne(timeoutMs) && cli.Connected)
                            {
                                cli.EndConnect(ar);
                            }
                            else { cli.Close(); cli = null; }
                        }
                    }
                    catch
                    {
                        if (cli != null) { try { cli.Close(); } catch { } cli = null; }
                    }
                    lock (gate)
                    {
                        if (cli != null)
                        {
                            if (winner == null) { winner = cli; done.Set(); }
                            else { try { cli.Close(); } catch { } }
                        }
                        remaining--;
                        if (remaining <= 0) done.Set();
                    }
                }) { IsBackground = true };
                t.Start();
            }

            done.Wait(timeoutMs + 200);
            return winner;
        }

        private static void ParseHostPort(string raw, int defaultPort, out string host, out int port)
        {
            port = defaultPort;
            host = (raw ?? "").Trim();
            if (host.StartsWith("["))
            {
                int close = host.IndexOf(']');
                if (close > 1)
                {
                    string inside = host.Substring(1, close - 1);
                    if (close + 2 < host.Length && host[close + 1] == ':')
                    {
                        int p;
                        if (int.TryParse(host.Substring(close + 2), out p)) port = p;
                    }
                    host = inside;
                    return;
                }
            }
            int colon = host.LastIndexOf(':');
            if (colon > 0 && host.IndexOf(':') == colon)
            {
                int p;
                if (int.TryParse(host.Substring(colon + 1), out p))
                {
                    port = p;
                    host = host.Substring(0, colon);
                }
            }
        }

        private void SendDeliveryAckAsync(string peerId, byte[] peerPub, string msgId, bool viaRelay)
        {
            if (_store.Me == null || string.IsNullOrEmpty(msgId)) return;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    var ack = new Dictionary<string, object> { { "t", "ack" }, { "id", msgId } };
                    var env = SealSmart(peerPub, 1, Encoding.UTF8.GetBytes(_json.Serialize(ack)), false);
                    byte[] bytes = Encoding.UTF8.GetBytes(env.WireText);
                    if (!viaRelay)
                    {
                        TcpClient cli = null;
                        IPEndPoint uep = null;
                        lock (_connLock) { _peers.TryGetValue(peerId, out cli); _udpPeers.TryGetValue(peerId, out uep); }
                        if (cli != null && cli.Connected) { try { WriteFrame(cli, FrameKindPersian, bytes); return; } catch { } }
                        if (uep != null && Dht.SendReliableFrame(uep, FrameKindPersian, bytes, 1200)) return;
                        if (_bridgeConnected && SendViaBridge(peerId, FrameKindPersian, bytes)) return;
                    }
                    if (_store.Prefs.BlindRelaysEnabled && Relay.ConnectedCount > 0)
                        Relay.PublishBlindContent(peerPub, env.WireText, 2500);
                }
                catch { }
            });
        }

        public void SendTypingPulse(ContactRecord contact)
        {
            if (_store.Me == null || contact == null || contact.IsSelf) return;
            long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            lock (_lastTypingSentMs)
            {
                long prev;
                if (_lastTypingSentMs.TryGetValue(contact.Id, out prev) && now - prev < 3000L) return;
                _lastTypingSentMs[contact.Id] = now;
            }
            byte[] peerPub = Pc3Engine.FromHex(contact.PubHex);
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    var obj = new Dictionary<string, object> { { "t", "typing" } };
                    var env = SealSmart(peerPub, 1, Encoding.UTF8.GetBytes(_json.Serialize(obj)), false);
                    byte[] bytes = Encoding.UTF8.GetBytes(env.WireText);
                    TcpClient cli = null;
                    lock (_connLock) { _peers.TryGetValue(contact.Id, out cli); }
                    if (cli != null && cli.Connected) { try { WriteFrame(cli, FrameKindPersian, bytes); return; } catch { } }
                    if (_bridgeConnected && SendViaBridge(contact.Id, FrameKindPersian, bytes)) return;
                    if (_store.Prefs.BlindRelaysEnabled && Relay.ConnectedCount > 0) Relay.PublishBlindContent(peerPub, env.WireText, 1800);
                }
                catch { }
            });
        }

        public void SendReaction(ContactRecord contact, string msgId, string emoji)
        {
            if (_store.Me == null || contact == null || string.IsNullOrEmpty(msgId)) return;
            _store.SetMessageReaction(msgId, emoji);
            if (OnMessageUpdated != null) OnMessageUpdated(contact.Id);
            if (contact.IsSelf) return;
            byte[] peerPub = Pc3Engine.FromHex(contact.PubHex);
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    var obj = new Dictionary<string, object> { { "t", "react" }, { "id", msgId }, { "em", emoji ?? "" } };
                    var env = SealSmart(peerPub, 1, Encoding.UTF8.GetBytes(_json.Serialize(obj)), false);
                    DeliverFrameMultiPath(contact, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText), null);
                }
                catch { }
            });
        }

        public void EditSentMessage(ContactRecord contact, string msgId, string newBody)
        {
            if (_store.Me == null || contact == null || string.IsNullOrEmpty(msgId) || string.IsNullOrWhiteSpace(newBody)) return;
            _store.EditMessageBody(msgId, newBody.Trim());
            if (OnMessageUpdated != null) OnMessageUpdated(contact.Id);
            if (contact.IsSelf) return;
            byte[] peerPub = Pc3Engine.FromHex(contact.PubHex);
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    var obj = new Dictionary<string, object> { { "t", "edit" }, { "id", msgId }, { "body", newBody.Trim() } };
                    var env = SealSmart(peerPub, 1, Encoding.UTF8.GetBytes(_json.Serialize(obj)), false);
                    DeliverFrameMultiPath(contact, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText), null);
                }
                catch { }
            });
        }

        public void DeleteMessageForEveryone(ContactRecord contact, string msgId)
        {
            if (_store.Me == null || contact == null || string.IsNullOrEmpty(msgId)) return;
            _store.MarkMessageDeletedForEveryone(msgId);
            if (OnMessageUpdated != null) OnMessageUpdated(contact.Id);
            if (contact.IsSelf) return;
            byte[] peerPub = Pc3Engine.FromHex(contact.PubHex);
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    var obj = new Dictionary<string, object> { { "t", "del" }, { "id", msgId } };
                    var env = SealSmart(peerPub, 1, Encoding.UTF8.GetBytes(_json.Serialize(obj)), false);
                    DeliverFrameMultiPath(contact, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText), null);
                }
                catch { }
            });
        }

        /// <summary>Instant 0ms optimistic send for smooth UI: persists immediately and delivers asynchronously with PC4 Post-Quantum encryption.</summary>
        public MessageRecord SendTextFast(ContactRecord contact, string text, MessageRecord replyTo = null)
        {
            if (contact != null && contact.KeyChangedWarning) return null;
            byte[] peerPub = Pc3Engine.FromHex(contact.PubHex);
            string id = Guid.NewGuid().ToString("N");
            long ts = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            var payload = new Dictionary<string, object>
            {
                { "t", "msg" }, { "id", id }, { "name", _store.Me.DisplayName },
                { "port", ListenPort }, { "body", text }, { "ts", ts }
            };
            string rId = "", rSnd = "", rBody = "";
            if (replyTo != null)
            {
                rId = replyTo.Id ?? "";
                rSnd = replyTo.FromMe ? (_store.Me.DisplayName ?? "من") : contact.Name;
                rBody = !string.IsNullOrEmpty(replyTo.Body) ? replyTo.Body : (replyTo.Kind == "image" ? "📷 تصویر" : replyTo.Kind == "voice" ? "🎤 پیام صوتی" : replyTo.FileName ?? "");
                if (rBody.Length > 120) rBody = rBody.Substring(0, 120) + "…";
                payload["rid"] = rId; payload["rsnd"] = rSnd; payload["rbdy"] = rBody;
            }
            if (contact.Pc4 == null || !contact.Pc4.IsPostQuantumActive) payload["pqek"] = GetMyPqEkB64();
            var env = SealSmart(peerPub, 2, Encoding.UTF8.GetBytes(_json.Serialize(payload)), false);
            var rec = new MessageRecord
            {
                Id = id, PeerId = contact.Id, FromMe = true, Kind = "text", Body = text,
                ReplyToId = rId, ReplyToSender = rSnd, ReplyToBody = rBody,
                WireText = env.WireText, Timestamp = ts, Delivered = contact.IsSelf
            };
            _store.AddMessage(rec);
            if (!contact.IsSelf)
            {
                byte[] wireBytes = Encoding.UTF8.GetBytes(env.WireText);
                ThreadPool.QueueUserWorkItem(_ =>
                {
                    if (IsMessageCanceled(id)) return;
                    bool ok = DeliverFrameMultiPath(contact, FrameKindPersian, wireBytes, id);
                    if (IsMessageCanceled(id)) return;
                    if (ok) { _store.MarkDelivered(id); }
                    else { RelayToOnlineFriendsMesh(contact.Id, peerPub, id, env.WireText); }
                    if (OnMessageUpdated != null) OnMessageUpdated(contact.Id);
                });
            }
            return rec;
        }

        public MessageRecord SendText(ContactRecord contact, string text)
        {
            if (contact != null && contact.KeyChangedWarning) return null;
            byte[] peerPub = Pc3Engine.FromHex(contact.PubHex);
            string id = Guid.NewGuid().ToString("N");
            long ts = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            var payload = new Dictionary<string, object>
            {
                { "t", "msg" },
                { "id", id },
                { "name", _store.Me.DisplayName },
                { "port", ListenPort },
                { "body", text },
                { "ts", ts }
            };
            if (contact.Pc4 == null || !contact.Pc4.IsPostQuantumActive) payload["pqek"] = GetMyPqEkB64();
            var env = SealSmart(peerPub, 2, Encoding.UTF8.GetBytes(_json.Serialize(payload)), false);

            bool delivered = contact.IsSelf;
            bool relayed = false;
            if (!contact.IsSelf)
            {
                delivered = DeliverFrameMultiPath(contact, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText), id);
                if (!delivered)
                {
                    relayed = RelayToOnlineFriendsMesh(contact.Id, peerPub, id, env.WireText);
                }
            }

            var rec = new MessageRecord
            {
                Id = id,
                PeerId = contact.Id,
                FromMe = true,
                Kind = "text",
                Body = text,
                WireText = env.WireText,
                Timestamp = ts,
                Delivered = delivered,
                RelayedToMesh = relayed
            };
            _store.AddMessage(rec);
            return rec;
        }

        public static byte[] CompressImageBytes(byte[] raw, int maxDim, int maxBytes)
        {
            try
            {
                using (var msIn = new MemoryStream(raw))
                using (var src = System.Drawing.Image.FromStream(msIn))
                {
                    int w = src.Width, h = src.Height;
                    double scale = Math.Min(1.0, (double)maxDim / Math.Max(1, Math.Max(w, h)));
                    int nw = Math.Max(1, (int)(w * scale));
                    int nh = Math.Max(1, (int)(h * scale));
                    using (var bmp = new System.Drawing.Bitmap(nw, nh))
                    {
                        using (var g = System.Drawing.Graphics.FromImage(bmp))
                        {
                            g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
                            g.DrawImage(src, 0, 0, nw, nh);
                        }
                        System.Drawing.Imaging.ImageCodecInfo jpgCodec = null;
                        var codecs = System.Drawing.Imaging.ImageCodecInfo.GetImageEncoders();
                        for (int i = 0; i < codecs.Length; i++)
                            if (codecs[i].MimeType == "image/jpeg") { jpgCodec = codecs[i]; break; }
                        if (jpgCodec == null) return raw;
                        long q = 78L;
                        byte[] outB = raw;
                        while (q >= 36L)
                        {
                            using (var msOut = new MemoryStream())
                            using (var ep = new System.Drawing.Imaging.EncoderParameters(1))
                            {
                                ep.Param[0] = new System.Drawing.Imaging.EncoderParameter(System.Drawing.Imaging.Encoder.Quality, q);
                                bmp.Save(msOut, jpgCodec, ep);
                                outB = msOut.ToArray();
                            }
                            if (outB.Length <= maxBytes) return outB;
                            q -= 10L;
                        }
                        return outB;
                    }
                }
            }
            catch { return raw; }
        }

        public MessageRecord SendFileFast(ContactRecord contact, string localPath, string kind, string caption, int durSec, MessageRecord replyTo = null)
        {
            if (contact != null && contact.KeyChangedWarning) return null;
            byte[] bytes = _store.ReadMediaBytes(localPath) ?? File.ReadAllBytes(localPath);
            string fname = Path.GetFileName(localPath);
            if (fname.EndsWith(".senc", StringComparison.OrdinalIgnoreCase)) fname = fname.Substring(0, fname.Length - 5);
            string mime = GuessMime(fname, kind);
            if (kind == "image")
            {
                bytes = CompressImageBytes(bytes, 800, 38000);
                mime = "image/jpeg";
            }
            string savedCopy = _store.SaveMediaFile(fname, bytes);
            byte[] peerPub = Pc3Engine.FromHex(contact.PubHex);
            string id = Guid.NewGuid().ToString("N");
            long ts = DateTimeOffset.UtcNow.ToUnixTimeSeconds();

            var payload = new Dictionary<string, object>
            {
                { "t", "file" }, { "id", id }, { "name", _store.Me.DisplayName }, { "port", ListenPort },
                { "fname", fname }, { "mime", mime }, { "kind", kind },
                { "body", caption ?? "" }, { "dur", durSec },
                { "data", Convert.ToBase64String(bytes) }, { "ts", ts }
            };
            string rId = "", rSnd = "", rBody = "";
            if (replyTo != null)
            {
                rId = replyTo.Id ?? "";
                rSnd = replyTo.FromMe ? (_store.Me.DisplayName ?? "من") : contact.Name;
                rBody = !string.IsNullOrEmpty(replyTo.Body) ? replyTo.Body : (replyTo.Kind == "image" ? "📷 تصویر" : replyTo.Kind == "voice" ? "🎤 پیام صوتی" : replyTo.FileName ?? "");
                if (rBody.Length > 120) rBody = rBody.Substring(0, 120) + "…";
                payload["rid"] = rId; payload["rsnd"] = rSnd; payload["rbdy"] = rBody;
            }
            var env = SealSmart(peerPub, 3, Encoding.UTF8.GetBytes(_json.Serialize(payload)), false);

            var rec = new MessageRecord
            {
                Id = id, PeerId = contact.Id, FromMe = true, Kind = kind, Body = caption ?? "",
                FileName = fname, Mime = mime, LocalPath = savedCopy, FileSize = bytes.Length,
                DurationSec = durSec, ReplyToId = rId, ReplyToSender = rSnd, ReplyToBody = rBody,
                WireText = env.WireText, Timestamp = ts, Delivered = contact.IsSelf
            };
            _store.AddMessage(rec);
            if (!contact.IsSelf)
            {
                byte[] wireBytes = Encoding.UTF8.GetBytes(env.WireText);
                ThreadPool.QueueUserWorkItem(_ =>
                {
                    if (IsMessageCanceled(id)) return;
                    bool ok = DeliverFrameMultiPath(contact, FrameKindPersian, wireBytes, id);
                    if (IsMessageCanceled(id)) return;
                    if (ok) _store.MarkDelivered(id);
                    else RelayToOnlineFriendsMesh(contact.Id, peerPub, id, env.WireText);
                    if (OnMessageUpdated != null) OnMessageUpdated(contact.Id);
                });
            }
            return rec;
        }

        public MessageRecord SendFile(ContactRecord contact, string localPath, string kind, string caption, int durSec)
        {
            if (contact != null && contact.KeyChangedWarning) return null;
            byte[] bytes = _store.ReadMediaBytes(localPath) ?? File.ReadAllBytes(localPath);
            string fname = Path.GetFileName(localPath);
            if (fname.EndsWith(".senc", StringComparison.OrdinalIgnoreCase)) fname = fname.Substring(0, fname.Length - 5);
            string mime = GuessMime(fname, kind);
            if (kind == "image")
            {
                bytes = CompressImageBytes(bytes, 800, 38000);
                mime = "image/jpeg";
            }
            string savedCopy = _store.SaveMediaFile(fname, bytes);
            byte[] peerPub = Pc3Engine.FromHex(contact.PubHex);
            string id = Guid.NewGuid().ToString("N");
            long ts = DateTimeOffset.UtcNow.ToUnixTimeSeconds();

            var payload = new Dictionary<string, object>
            {
                { "t", "file" },
                { "id", id },
                { "name", _store.Me.DisplayName },
                { "port", ListenPort },
                { "fname", fname },
                { "mime", mime },
                { "kind", kind },
                { "body", caption ?? "" },
                { "dur", durSec },
                { "data", Convert.ToBase64String(bytes) },
                { "ts", ts }
            };
            var env = SealSmart(peerPub, 3, Encoding.UTF8.GetBytes(_json.Serialize(payload)), false);

            bool delivered = contact.IsSelf;
            if (!contact.IsSelf)
            {
                delivered = DeliverFrameMultiPath(contact, FrameKindPersian, Encoding.UTF8.GetBytes(env.WireText), id);
            }

            var rec = new MessageRecord
            {
                Id = id,
                PeerId = contact.Id,
                FromMe = true,
                Kind = kind,
                Body = caption ?? "",
                FileName = fname,
                Mime = mime,
                LocalPath = savedCopy,
                FileSize = bytes.Length,
                DurationSec = durSec,
                WireText = env.WireText,
                Timestamp = ts,
                Delivered = delivered
            };
            _store.AddMessage(rec);
            return rec;
        }

        public bool SendCallSignal(ContactRecord contact, string action, string callId)
        {
            if (contact == null || contact.IsSelf) return false;
            byte[] peerPub = Pc3Engine.FromHex(contact.PubHex);
            var payload = new Dictionary<string, object>
            {
                { "t", "call" },
                { "act", action },
                { "callId", callId },
                { "name", _store.Me.DisplayName }
            };
            var env = SealSmart(peerPub, 4, Encoding.UTF8.GetBytes(_json.Serialize(payload)), false);
            byte[] wireBytes = Encoding.UTF8.GetBytes(env.WireText);

            if (action == "end" || action == "reject")
            {
                TcpClient existing = null;
                lock (_connLock) { _peers.TryGetValue(contact.Id, out existing); }
                if (existing != null && existing.Connected)
                {
                    try { WriteFrame(existing, FrameKindPersian, wireBytes); return true; } catch { }
                }
                if (_bridgeConnected) return SendViaBridge(contact.Id, FrameKindPersian, wireBytes);
                if (_store.Prefs.BlindRelaysEnabled && Relay.ConnectedCount > 0)
                    return Relay.PublishBlindContent(peerPub, env.WireText, 2500);
                return false;
            }
            return DeliverFrameMultiPath(contact, FrameKindPersian, wireBytes, null);
        }

        private static readonly object _writeLock = new object();

        private static void WriteFrame(TcpClient cli, byte kind, byte[] payload)
        {
            int total = 1 + payload.Length;
            byte[] buf = new byte[4 + total];
            buf[0] = (byte)((total >> 24) & 255);
            buf[1] = (byte)((total >> 16) & 255);
            buf[2] = (byte)((total >> 8) & 255);
            buf[3] = (byte)(total & 255);
            buf[4] = kind;
            Buffer.BlockCopy(payload, 0, buf, 5, payload.Length);
            lock (_writeLock)
            {
                NetworkStream ns = cli.GetStream();
                ns.Write(buf, 0, buf.Length);
                ns.Flush();
            }
        }

        private static byte[] ReadFrame(NetworkStream ns, out byte kind)
        {
            return ReadFrame(ns, MaxAuthFrameBytes, out kind);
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

        // ---- LAN UDP Auto-Discovery (Zero Server! Compact ~130B JSON beacon fits single Wi-Fi MTU!) ----
        public void TriggerDiscoveryBurst()
        {
            ThreadPool.QueueUserWorkItem(_ =>
            {
                for (int i = 0; i < 3; i++)
                {
                    SendDiscoveryBeaconOnce();
                    Thread.Sleep(150);
                }
            });
        }

        private void SendDiscoveryBeaconOnce()
        {
            SendDiscoveryPacket(false);
        }

        public void SendDiscoveryBye()
        {
            SendDiscoveryPacket(true);
        }

        private void SendDiscoveryPacket(bool isBye)
        {
            if (_store.Me == null || ListenPort <= 0) return;
            try
            {
                var targets = DirectNet.GetBroadcastTargets();
                if (targets.Count == 0 && !isBye)
                {
                    bool hadAny = false;
                    lock (_nearby) { hadAny = _nearby.Count > 0; _nearby.Clear(); }
                    if (hadAny && OnPeerStatusChanged != null) OnPeerStatusChanged("");
                    return;
                }
                var obj = new Dictionary<string, object>
                {
                    { "v", 1 },
                    { "pub", Pc3Engine.ToHex(_store.Me.PubKey) },
                    { "name", _store.Me.DisplayName ?? "آبسیدین" },
                    { "port", ListenPort }
                };
                if (isBye) obj["bye"] = 1;
                byte[] bytes = Encoding.UTF8.GetBytes(_json.Serialize(obj));
                if (targets.Count == 0)
                {
                    using (var udp = new UdpClient())
                    {
                        udp.EnableBroadcast = true;
                        udp.Send(bytes, bytes.Length, new IPEndPoint(IPAddress.Broadcast, DiscoveryPort));
                    }
                    return;
                }
                for (int i = 0; i < targets.Count; i++)
                {
                    try
                    {
                        using (var udp = new UdpClient(new IPEndPoint(targets[i].Key, 0)))
                        {
                            udp.EnableBroadcast = true;
                            udp.Send(bytes, bytes.Length, new IPEndPoint(targets[i].Value, DiscoveryPort));
                            if (!targets[i].Value.Equals(IPAddress.Broadcast))
                                udp.Send(bytes, bytes.Length, new IPEndPoint(IPAddress.Broadcast, DiscoveryPort));
                        }
                    }
                    catch { }
                }
            }
            catch { }
        }

        private void DiscoveryListenLoop()
        {
            try
            {
                _discListener = new UdpClient();
                _discListener.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
                _discListener.Client.Bind(new IPEndPoint(IPAddress.Any, DiscoveryPort));
                _discListener.EnableBroadcast = true;
            }
            catch { return; }

            while (_running)
            {
                try
                {
                    var ep = new IPEndPoint(IPAddress.Any, 0);
                    byte[] raw = _discListener.Receive(ref ep);
                    if (_store.Me == null || raw == null || raw.Length < 16) continue;
                    string text = Encoding.UTF8.GetString(raw).Trim();
                    string hex = null, name = null;
                    int port = 48291;

                    if (text.StartsWith("{"))
                    {
                        var d = _json.Deserialize<Dictionary<string, object>>(text);
                        if (d != null && d.ContainsKey("pub"))
                        {
                            hex = Convert.ToString(d["pub"]);
                            if (d.ContainsKey("bye") && Convert.ToInt32(d["bye"]) == 1)
                            {
                                string byeKey = (hex ?? "").ToLowerInvariant();
                                bool removed = false;
                                lock (_nearby) { removed = _nearby.Remove(byeKey); }
                                if (removed && OnPeerStatusChanged != null) OnPeerStatusChanged(byeKey);
                                continue;
                            }
                            name = d.ContainsKey("name") ? Convert.ToString(d["name"]) : "آبسیدین";
                            if (d.ContainsKey("port")) port = Convert.ToInt32(d["port"]);
                        }
                    }
                    else
                    {
                        ContactCard card = Pc3Engine.ImportContactCard(text);
                        hex = Pc3Engine.ToHex(card.PubKey);
                        name = card.DisplayName;
                        port = card.Port > 0 ? card.Port : 48291;
                    }

                    if (string.IsNullOrEmpty(hex) || hex.Length != 64) continue;
                    if (string.Equals(hex, Pc3Engine.ToHex(_store.Me.PubKey), StringComparison.OrdinalIgnoreCase)) continue;

                    var dp = new DiscoveredPeer
                    {
                        PubHex = hex.ToLowerInvariant(),
                        Name = string.IsNullOrWhiteSpace(name) ? ("مخاطب " + hex.Substring(0, 6)) : name,
                        Ip = ep.Address.ToString(),
                        Port = port > 0 ? port : 48291,
                        SeenAt = DateTimeOffset.UtcNow.ToUnixTimeSeconds()
                    };
                    lock (_nearby) { _nearby[dp.PubHex] = dp; }
                    if (OnPeerDiscovered != null) OnPeerDiscovered(dp);
                }
                catch { if (!_running) break; }
            }
        }

        private void DiscoveryBroadcastLoop()
        {
            int cacheTick = 0;
            while (_running)
            {
                SendDiscoveryBeaconOnce();
                if (++cacheTick % 45 == 0) SaveDhtPeerCache();
                int waitTicks = _backgroundMode ? 200 : 20; // 20s background, 2s foreground (fast eviction!)
                for (int i = 0; i < waitTicks && _running; i++) Thread.Sleep(100);
            }
        }

        private static string GuessMime(string fileName, string kind)
        {
            string ext = (Path.GetExtension(fileName ?? "") ?? "").ToLowerInvariant();
            if (ext == ".jpg" || ext == ".jpeg") return "image/jpeg";
            if (ext == ".png") return "image/png";
            if (ext == ".webp") return "image/webp";
            if (ext == ".gif") return "image/gif";
            if (ext == ".wav") return "audio/wav";
            if (ext == ".mp3") return "audio/mpeg";
            if (ext == ".ogg") return "audio/ogg";
            if (ext == ".mp4") return "video/mp4";
            if (ext == ".pdf") return "application/pdf";
            if (kind == "voice") return "audio/wav";
            if (kind == "image") return "image/png";
            return "application/octet-stream";
        }

        public void Dispose()
        {
            SendDiscoveryBye();
            SaveDhtPeerCache();
            _running = false;
            Dht.Dispose();
            Relay.Dispose();
            DirectNet.Cleanup();
            try { if (_listener != null) _listener.Stop(); } catch { }
            for (int i = 0; i < _stealthListeners.Count; i++) { try { _stealthListeners[i].Stop(); } catch { } }
            _stealthListeners.Clear();
            try { if (_discListener != null) _discListener.Close(); } catch { }
            lock (_bridgeLock) { try { if (_bridgeSock != null) _bridgeSock.Close(); } catch { } _bridgeSock = null; }
            lock (_connLock)
            {
                foreach (var kv in _peers) { try { kv.Value.Close(); } catch { } }
                _peers.Clear();
            }
        }
    }
}
