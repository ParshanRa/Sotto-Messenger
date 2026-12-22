package ir.sotto.messenger.net

import android.util.Base64
import ir.sotto.messenger.crypto.AesGcm
import ir.sotto.messenger.crypto.CallReplayGuard
import ir.sotto.messenger.crypto.SottoId
import ir.sotto.messenger.crypto.Pc3Engine
import ir.sotto.messenger.crypto.Pc4Engine
import ir.sotto.messenger.crypto.Pc4SessionState
import ir.sotto.messenger.crypto.X25519
import ir.sotto.messenger.data.BlindDropRecord
import ir.sotto.messenger.data.ContactRecord
import ir.sotto.messenger.data.LocalStore
import ir.sotto.messenger.data.MessageRecord
import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

data class DiscoveredPeer(val pubHex: String, val name: String, val ip: String, val port: Int, val seenAt: Long)
data class CallSignal(val peerId: String, val peerName: String, val callId: String, val action: String)

/**
 * Obsidian 4.0 Multi-Path Auto-Failover PeerNode (100% wire-compatible with Windows PeerNode.cs & SottoBridge):
 * - Tier 1: Direct LAN TCP + compact 130B UDP 48292 Nearby Radar
 * - Tier 2: Zero-Server Mainline DHT (BEP-5) + Reliable UDP Hole Punching (OBSU)
 * - Tier 3: Personal Self-Hosted Bridge (0x10/0x11/0x12) — 100% 4G/CGNAT & Wi-Fi<->4G Roaming + Offline Mailbox
 * - Tier 4: Smart Outbox Queue + Friend-Assisted Blind Mesh (0x03)
 */
class PeerNode(private val store: LocalStore) {
    companion object {
        const val DISCOVERY_PORT = 48292
        private const val FRAME_PERSIAN: Byte = 0x00
        private const val FRAME_CALL_AUDIO: Byte = 0x01
        private const val FRAME_AUTO_HANDSHAKE: Byte = 0x02
        private const val FRAME_BLIND_DROP: Byte = 0x03
        private const val FRAME_KEEPALIVE: Byte = 0x04
        private const val FRAME_BRIDGE_REGISTER: Byte = 0x10
        private const val FRAME_BRIDGE_ROUTE: Byte = 0x11
        private const val FRAME_BRIDGE_ACK: Byte = 0x12
        private const val FRAME_BRIDGE_CHALLENGE: Byte = 0x13
        private const val FRAME_BRIDGE_AUTH: Byte = 0x14
        private const val MAX_INCOMING_CONNS = 64
        private const val MAX_INCOMING_PER_IP = 8
        private const val MAX_PREAUTH_FRAME = 64 * 1024
        private const val MAX_AUTH_FRAME = 40 * 1024 * 1024
        private const val PREAUTH_TIMEOUT_MS = 10000

        fun computeTargetTag(peerPub: ByteArray): String {
            val h = AesGcm.sha256("OBS-DROP".toByteArray(Charsets.UTF_8), peerPub)
            val sb = StringBuilder(32)
            for (i in 0 until 16) sb.append(String.format("%02x", h[i]))
            return sb.toString()
        }
    }

    val dht = DhtP2p()
    val relay = BlindRelay()
    private val lastSyncSentMs = ConcurrentHashMap<String, Long>()
    private val lastPqSyncSentMs = ConcurrentHashMap<String, Long>()
    private val tcpFailUntilMs = ConcurrentHashMap<String, Long>()
    private val peerTypingUntilMs = ConcurrentHashMap<String, Long>()
    private val lastTypingSentMs = ConcurrentHashMap<String, Long>()
    private val canceledMsgIds = ConcurrentHashMap<String, Boolean>()
    private val ackWaiters = ConcurrentHashMap<String, CountDownLatch>()
    private val callReplayGuard = CallReplayGuard()

    fun isPeerTyping(peerId: String): Boolean =
        (peerTypingUntilMs[peerId] ?: 0L) > System.currentTimeMillis()

    fun cancelPendingMessage(peerId: String, msgId: String) {
        if (msgId.isEmpty()) return
        canceledMsgIds[msgId] = true
        store.removeMessage(msgId)
        onMessageUpdated?.invoke(peerId)
    }

    private val running = AtomicBoolean(false)
    private var serverSock: ServerSocket? = null
    private var discSock: DatagramSocket? = null
    private val peers = ConcurrentHashMap<String, Socket>()
    private val udpPeers = ConcurrentHashMap<String, InetSocketAddress>()
    private val writeLocks = ConcurrentHashMap<Socket, Any>()
    private val nearby = ConcurrentHashMap<String, DiscoveredPeer>()

    // Personal Bridge persistent outbound TCP state
    private val bridgeLock = Any()
    @Volatile private var bridgeSock: Socket? = null
    @Volatile var isBridgeConnected: Boolean = false; private set
    @Volatile var bridgeStatus: String = "غیرفعال"; private set
    @Volatile private var bridgeReconnectReq: Boolean = false

    // Pending async handshake waiter (for Bridge & DHT/UDP ConnectByAddress!)
    private val hsWaitLock = Any()
    private var hsWaitLatch: CountDownLatch? = null
    private var hsWaitResult: ContactRecord? = null
    private var hsExpectedPubHex: String? = null
    private var hsExpectedKeyHashHex: String? = null
    private val dosLock = Any()
    private val ipConnCounts = HashMap<String, Int>()
    private var totalIncomingConns = 0

    @Volatile var activeChatPeerId: String? = null
    private val peerOnlineUntilMs = ConcurrentHashMap<String, Long>()
    private val peerExplicitOffline = java.util.Collections.newSetFromMap(ConcurrentHashMap<String, Boolean>())
    private val lastReadSentMs = ConcurrentHashMap<String, Long>()

    @Volatile var listenPort: Int = 48291; private set
    @Volatile var lastProbe: NetProbeResult = NetProbeResult(); private set
    @Volatile var backgroundMode: Boolean = false
        set(value) {
            field = value
            dht.backgroundMode = value
            relay.backgroundMode = value
        }

    private val callLock = Any()
    private var activeCallPeerId: String? = null
    private var activeCallId: String? = null
    private var activeCallPeerPub: ByteArray? = null
    private var activeCallKey: ByteArray? = null
    private var activeCallFallbackKey: ByteArray? = null
    private val callSeq = AtomicInteger(0)

    var onMessageReceived: ((MessageRecord) -> Unit)? = null
    var onMessageUpdated: ((String) -> Unit)? = null
    var onContactAdded: ((ContactRecord) -> Unit)? = null
    var onPeerDiscovered: ((DiscoveredPeer) -> Unit)? = null
    var onPeerStatusChanged: ((String) -> Unit)? = null
    var onCallSignal: ((CallSignal) -> Unit)? = null
    var onCallAudioReceived: ((ByteArray) -> Unit)? = null

    // Built-in Volunteer / HomeNode Blind Relay state (so Android on Home Wi-Fi can also help!)
    private val homeBridgeLock = Any()
    private val homeBridgeByPub = HashMap<String, Socket>()
    private val homeBridgeTagToPub = HashMap<String, String>()
    private val homeBridgeMailbox = HashMap<String, MutableList<JSONObject>>()

    init {
        dht.onFrameReceived = { remote, fk, payload ->
            handleExternalFrame("udp", remote, "", fk, payload)
        }
        dht.onVoiceReceived = { remote, payload ->
            handleExternalFrame("udp", remote, "", FRAME_CALL_AUDIO, payload)
        }
        relay.onBlindContentReceived = { opaqueWire ->
            handleBlindRelayIncoming(opaqueWire)
        }
        relay.onStatusChanged = { onPeerStatusChanged?.invoke("") }
    }

    private fun getMyPqEkB64(): String {
        val me = store.me ?: return ""
        me.ensurePqKeys()
        return Base64.encodeToString(me.pqEk, Base64.NO_WRAP)
    }

    private fun sealSmart(peerPub: ByteArray, kind: Byte, plaintext: ByteArray, forcePqRekey: Boolean = false): String {
        val me = store.me!!
        val pid = Pc3Engine.toHex(peerPub)
        val st = store.getOrCreatePc4State(pid)
        val wire = Pc4Engine.sealForPeerSmart(me, peerPub, st, kind, plaintext, forcePqRekey)
        if (st != null && st.hasPeerPqEk) store.save()
        return wire
    }

    private fun tryApplyPeerPqEk(c: ContactRecord?, obj: JSONObject) {
        if (c == null) return
        val b64 = obj.optString("pqek", "")
        if (b64.isEmpty()) return
        try {
            val ek = Base64.decode(b64, Base64.DEFAULT)
            val hadPrevPq = c.pc4.hasPeerPqEk
            val prevHex = c.pc4.peerPqEkHex
            if (Pc4Engine.setPeerPqEk(c.pc4, ek)) {
                if (hadPrevPq && !prevHex.equals(c.pc4.peerPqEkHex, ignoreCase = true)) {
                    c.keyChangedWarning = true
                    val warn = MessageRecord(
                        id = "keychg_${System.currentTimeMillis()}",
                        peerId = c.id,
                        fromMe = false,
                        kind = "text",
                        body = "⚠️ کلید امنیتی این مخاطب تغییر کرده است. لطفاً کلمات ایمنی را در پروفایل مخاطب بررسی کنید.",
                        timestamp = System.currentTimeMillis() / 1000L,
                        delivered = true,
                        acked = true
                    )
                    store.addMessage(warn)
                    onMessageReceived?.invoke(warn)
                }
                store.save()
                onPeerStatusChanged?.invoke(c.id)
            }
        } catch (_: Exception) {}
    }

    private fun sendPqSyncAsync(peerPub: ByteArray, replyOnly: Boolean) {
        val me = store.me ?: return
        if (peerPub.size != 32) return
        val pid = Pc3Engine.toHex(peerPub)
        val now = System.currentTimeMillis()
        val prev = lastPqSyncSentMs[pid] ?: 0L
        if (now - prev < 4000L) return
        lastPqSyncSentMs[pid] = now
        Thread({
            try {
                val c = store.findContact(pid) ?: return@Thread
                if (c.isSelf) return@Thread
                val pt = JSONObject().put("t", "pq_sync").put("pqek", getMyPqEkB64()).put("reply", replyOnly).toString().toByteArray(Charsets.UTF_8)
                val wire = if (c.pc4.hasPeerPqEk) sealSmart(peerPub, 1, pt, true) else Pc3Engine.sealForPeer(me, peerPub, 1, pt)
                deliverFrameMultiPath(c, FRAME_PERSIAN, wire.toByteArray(Charsets.UTF_8))
            } catch (_: Exception) {}
        }, "obs-pq-sync").apply { isDaemon = true; start() }
    }

    private fun isPc3Replay(wireText: String): Boolean {
        return try {
            val h = java.security.MessageDigest.getInstance("SHA-256")
                .digest(wireText.toByteArray(Charsets.UTF_8))
                .joinToString("") { "%02x".format(it) }
            store.checkAndRecordPc3Hash(h)
        } catch (_: Exception) { false }
    }

    private fun openAndDispatchWire(opaqueWireText: String, remoteIp: String, udpRemote: InetSocketAddress?, viaRelay: Boolean): Boolean {
        val me = store.me ?: return false
        if (opaqueWireText.isEmpty()) return false
        val res = Pc4Engine.openFromWireSmart(me, opaqueWireText) { pid -> store.getOrCreatePc4State(pid) }
        if (res.isReplay) return false
        if (res.needPqSync) {
            if (res.senderPub.size == 32) sendPqSyncAsync(res.senderPub, false)
            return false
        }
        if (!res.ok) return false
        if (!res.usedPc4 && isPc3Replay(opaqueWireText)) return false
        val sid = Pc3Engine.toHex(res.senderPub)
        // Anti-downgrade: once peer has confirmed PC4 (Post-Quantum), reject legacy PC3 packets!
        val stCheck = store.findContact(sid)
        if (!res.usedPc4 && stCheck != null && stCheck.pc4.peerConfirmedPc4) {
            val ptPeek = String(res.plaintext, Charsets.UTF_8)
            if (!ptPeek.contains("\"t\":\"pq_sync\"")) return false
        }
        if (res.usedPc4) store.save()
        if (udpRemote != null) udpPeers[sid] = udpRemote
        processDecrypted(sid, res.senderPub, remoteIp, opaqueWireText, String(res.plaintext, Charsets.UTF_8), viaRelay)
        return true
    }

    private fun handleBlindRelayIncoming(opaqueWireText: String) {
        try { openAndDispatchWire(opaqueWireText, "", null, true) } catch (_: Exception) {}
    }

    /** Called immediately on VPN toggle or Wi-Fi <-> 4G switch so zombie TCP/Relay sockets never swallow messages! */
    fun broadcastProfileUpdate() {
        val me = store.me ?: return
        val list = ArrayList(store.contacts)
        Thread({
            for (c in list) {
                if (c.isSelf) continue
                try {
                    val peerPub = Pc3Engine.fromHex(c.pubHex)
                    val pObj = JSONObject()
                        .put("t", "profile")
                        .put("name", me.displayName)
                        .put("bio", store.prefs.bio)
                        .put("avatar", store.prefs.avatarB64)
                    val wire = sealSmart(peerPub, 1, pObj.toString().toByteArray(Charsets.UTF_8), false)
                    deliverFrameMultiPath(c, FRAME_PERSIAN, wire.toByteArray(Charsets.UTF_8))
                } catch (_: Exception) {}
            }
        }, "obs-prof-tx").apply { isDaemon = true; start() }
    }

    fun onNetworkChanged() {
        tcpFailUntilMs.clear()
        for ((pid, sock) in ArrayList(peers.entries)) {
            peers.remove(pid)
            writeLocks.remove(sock)
            try { sock.close() } catch (_: Exception) {}
        }
        store.me?.let {
            relay.reconfigure(it.pubKey, store.prefs.blindRelaysEnabled, store.prefs.customRelays)
        }
        reconnectBridge()
        refreshProbe()
        triggerDiscoveryBurst()
        if (store.prefs.dhtEnabled) dht.bootstrapDht()
        flushPendingOutbox(null)
        onPeerStatusChanged?.invoke("")
    }

    fun start(preferredPort: Int = 48291) {
        if (!running.compareAndSet(false, true)) return
        val ss = try { ServerSocket(preferredPort) } catch (_: Exception) { ServerSocket(0) }
        serverSock = ss
        listenPort = ss.localPort

        dht.setIdentity(store.me)
        dht.start(listenPort, store.me?.pubKey, store.prefs.dhtEnabled)
        dht.setVolunteerRelay(store.prefs.volunteerRelayMode, listenPort)
        if (store.prefs.dhtEnabled) Thread({ seedDhtFromVault() }, "obs-dht-seed").apply { isDaemon = true; start() }

        Thread({ acceptLoop(ss) }, "obs-accept").apply { isDaemon = true; start() }
        Thread({ discoveryListenLoop() }, "obs-disc-rx").apply { isDaemon = true; start() }
        Thread({ discoveryBroadcastLoop() }, "obs-disc-tx").apply { isDaemon = true; start() }
        Thread({ lastProbe = DirectNet.probeAll(listenPort, store.prefs.allowPrivateTunnel) }, "obs-probe").apply { isDaemon = true; start() }
        Thread({ outboxSyncLoop() }, "obs-outbox").apply { isDaemon = true; start() }
        Thread({ bridgeClientLoop() }, "obs-bridge-cli").apply { isDaemon = true; start() }
        Thread({ keepaliveLoop() }, "obs-keepalive").apply { isDaemon = true; start() }
        Thread({ presenceLoop() }, "obs-presence").apply { isDaemon = true; start() }
        store.me?.let { relay.start(it.pubKey, store.prefs.blindRelaysEnabled, store.prefs.customRelays) }
    }

    private fun presenceLoop() {
        // Immediately announce online on startup if in foreground
        try { Thread.sleep(600) } catch (_: Exception) { return }
        if (running.get() && !backgroundMode) broadcastPresence(true, 0L)

        var tick = 0
        while (running.get()) {
            val secs = if (backgroundMode) 60 else 10
            for (i in 0 until secs) {
                if (!running.get()) return
                try { Thread.sleep(1000) } catch (_: Exception) { return }
            }
            tick++
            if (!backgroundMode) {
                broadcastPresence(true, 0L)
            }
            // Expire stale online statuses promptly so UI shows exact آخرین بازدید
            val now = System.currentTimeMillis()
            var expired = false
            val it = peerOnlineUntilMs.entries.iterator()
            while (it.hasNext()) {
                val e = it.next()
                if (e.value <= now) {
                    it.remove()
                    expired = true
                }
            }
            if (expired || (!backgroundMode && tick % 2 == 0)) onPeerStatusChanged?.invoke("")
        }
    }

    fun broadcastPresence(online: Boolean, waitMs: Long = 0L) {
        val me = store.me ?: return
        val list = ArrayList(store.contacts)
        val t = Thread({
            val st = if (online) "online" else "offline"
            val pObj = JSONObject().put("t", "presence").put("st", st).put("ts", System.currentTimeMillis() / 1000L)
            val pt = pObj.toString().toByteArray(Charsets.UTF_8)
            for (c in list) {
                if (c.isSelf || c.chatType != "dm") continue
                try {
                    val peerPub = Pc3Engine.fromHex(c.pubHex)
                    val wire = sealSmart(peerPub, 1, pt, false)
                    deliverFrameMultiPath(c, FRAME_PERSIAN, wire.toByteArray(Charsets.UTF_8))
                } catch (_: Exception) {}
            }
        }, "obs-pres-tx").apply { isDaemon = true; start() }
        if (waitMs > 0L) {
            try { t.join(waitMs) } catch (_: Exception) {}
        }
    }

    fun sendReadReceiptAsync(peerId: String, all: Boolean = true, ids: List<String> = emptyList()) {
        val c = store.findContact(peerId) ?: return
        if (c.isSelf || c.chatType != "dm") return
        val now = System.currentTimeMillis()
        if (all && ids.isEmpty()) {
            val prev = lastReadSentMs[peerId] ?: 0L
            if (now - prev < 1200L) return
            lastReadSentMs[peerId] = now
        }
        Thread({
            try {
                val arr = org.json.JSONArray()
                ids.forEach { arr.put(it) }
                val pObj = JSONObject().put("t", "read").put("all", all).put("ids", arr).put("ts", System.currentTimeMillis() / 1000L)
                val wire = sealSmart(Pc3Engine.fromHex(c.pubHex), 1, pObj.toString().toByteArray(Charsets.UTF_8), false)
                deliverFrameMultiPath(c, FRAME_PERSIAN, wire.toByteArray(Charsets.UTF_8))
            } catch (_: Exception) {}
        }, "obs-read-tx").apply { isDaemon = true; start() }
    }

    private fun keepaliveLoop() {
        val ping = byteArrayOf(1)
        while (running.get()) {
            val ticks = if (backgroundMode) 450 else 100
            for (i in 0 until ticks) {
                if (!running.get()) return
                try { Thread.sleep(100) } catch (_: Exception) { return }
            }
            for ((peerId, sock) in ArrayList(peers.entries)) {
                try {
                    if (sock.isClosed || !sock.isConnected) throw java.io.IOException("closed")
                    writeFrame(sock, FRAME_KEEPALIVE, ping)
                } catch (_: Exception) {
                    if (peers[peerId] === sock) peers.remove(peerId)
                    writeLocks.remove(sock)
                    try { sock.close() } catch (_: Exception) {}
                    onPeerStatusChanged?.invoke(peerId)
                }
            }
        }
    }

    private fun seedDhtFromVault() {
        val seeds = ArrayList<String>()
        seeds.addAll(store.peerCache)
        for (c in store.contacts) {
            for (ep in c.endpoints) {
                val (h, p) = parseHostPort(ep, if (c.port > 0) c.port else 48291)
                if (h.isNotEmpty() && !DirectNet.isPrivateOrCgnat(h) && !h.contains(":")) seeds.add("$h:$p")
            }
        }
        if (seeds.isNotEmpty()) dht.seedKnownPeers(seeds)
    }

    fun saveDhtPeerCache() {
        try {
            val exported = dht.exportPeerCache(64)
            if (exported.isNotEmpty()) {
                store.peerCache.clear()
                store.peerCache.addAll(exported)
                store.save()
            }
        } catch (_: Exception) {}
    }

    fun applyNetworkPrefs() {
        dht.dhtEnabled = store.prefs.dhtEnabled
        store.me?.let {
            dht.updateIdentity(it.pubKey)
            relay.reconfigure(it.pubKey, store.prefs.blindRelaysEnabled, store.prefs.customRelays)
        }
        dht.setVolunteerRelay(store.prefs.volunteerRelayMode, listenPort)
        if (store.prefs.dhtEnabled) Thread({ seedDhtFromVault(); dht.bootstrapDht() }, "obs-dht-boot").apply { isDaemon = true; start() }
        Thread({ refreshProbe() }, "obs-reprobe").apply { isDaemon = true; start() }
        reconnectBridge()
    }

    fun reconnectBridge() {
        bridgeReconnectReq = true
        val old = synchronized(bridgeLock) {
            val s = bridgeSock
            bridgeSock = null
            isBridgeConnected = false
            s
        }
        try { old?.close() } catch (_: Exception) {}
    }

    private fun getMyBridgeTag(): String =
        store.me?.let { Pc3Engine.toHex(it.pubKey).take(8) } ?: "00000000"

    fun refreshProbe(): NetProbeResult {
        lastProbe = DirectNet.probeAll(listenPort, store.prefs.allowPrivateTunnel)
        return lastProbe
    }

    private fun buildMyEndpoints(): List<String> {
        val eps = ArrayList(lastProbe.allDirectEndpoints())
        val manual = store.prefs.manualPublicAddress.trim()
        if (manual.isNotEmpty() && !eps.contains(manual)) eps.add(0, manual)
        if (dht.externalIp.isNotEmpty() && dht.externalPort > 0) {
            val ext = "${dht.externalIp}:${dht.externalPort}"
            if (!eps.contains(ext)) eps.add(ext)
        }
        return eps
    }

    /** Sends an immediate UDP broadcast burst on every active LAN interface (compact ~130B JSON beacon). */
    fun triggerDiscoveryBurst() {
        Thread({
            repeat(3) {
                sendDiscoveryBeaconOnce()
                try { Thread.sleep(150) } catch (_: Exception) {}
            }
        }, "obs-burst").apply { isDaemon = true; start() }
    }

    private fun sendDiscoveryBeaconOnce() {
        sendDiscoveryPacket(false)
    }

    fun sendDiscoveryBye() {
        sendDiscoveryPacket(true)
    }

    private fun sendDiscoveryPacket(isBye: Boolean) {
        val me = store.me ?: return
        if (listenPort <= 0) return
        try {
            val targets = DirectNet.getBroadcastTargets()
            if (targets.isEmpty() && !isBye) {
                val hadAny = nearby.isNotEmpty()
                nearby.clear()
                if (hadAny) onPeerStatusChanged?.invoke("")
                return
            }
            val obj = JSONObject()
                .put("v", 1)
                .put("pub", Pc3Engine.toHex(me.pubKey))
                .put("name", me.displayName.ifBlank { "آبسیدین" })
                .put("port", listenPort)
            if (isBye) obj.put("bye", 1)
            val pktBytes = obj.toString().toByteArray(Charsets.UTF_8)

            if (targets.isEmpty()) {
                DatagramSocket().use { s ->
                    s.broadcast = true
                    s.send(DatagramPacket(pktBytes, pktBytes.size, InetAddress.getByName("255.255.255.255"), DISCOVERY_PORT))
                }
                return
            }
            val globalBcast = InetAddress.getByName("255.255.255.255")
            for ((localIp, subnetBcast) in targets) {
                try {
                    DatagramSocket(0, localIp).use { s ->
                        s.broadcast = true
                        s.send(DatagramPacket(pktBytes, pktBytes.size, subnetBcast, DISCOVERY_PORT))
                        if (subnetBcast != globalBcast) {
                            s.send(DatagramPacket(pktBytes, pktBytes.size, globalBcast, DISCOVERY_PORT))
                        }
                    }
                } catch (_: Exception) {}
            }
        } catch (_: Exception) {}
    }

    /** 100% UI-thread-safe (never performs blocking network I/O on Android main thread!). */
    fun getMyQuickHostAndLabel(): Pair<String, String> {
        val manual = store.prefs.manualPublicAddress.trim()
        if (manual.isNotEmpty()) return Pair(manual, "آدرس عمومی دستی / DDNS (اینترنتی)")
        val p = lastProbe
        if (p.upnpOk && p.upnpExternalIp.isNotEmpty()) return Pair(p.upnpExternalIp, "آدرس عمومی اینترنتی (UPnP)")
        if (store.prefs.allowPrivateTunnel) {
            val tuns = if (p.tunnelIPv4.isNotEmpty()) p.tunnelIPv4 else DirectNet.getFastPrivateTunnelIPv4()
            if (tuns.isNotEmpty()) return Pair(tuns.first(), "شبکه خصوصی اینترنتی (Tailscale/WireGuard)")
        }
        if (p.globalIPv6.isNotEmpty()) return Pair("[${p.globalIPv6.first()}]", "آدرس IPv6 اینترنتی")
        if (p.lanIPv4.isNotEmpty()) return Pair(p.lanIPv4.first(), "فقط شبکه محلی (LAN Wi-Fi)")
        val fast = DirectNet.getFastLocalLanIPv4()
        if (fast.isNotEmpty()) return Pair(fast.first(), "فقط شبکه محلی (LAN Wi-Fi)")
        return Pair("127.0.0.1", "آدرس محلی (وای‌فای متصل نیست)")
    }

    fun getMyRouteLabel(lanOnly: Boolean = false): String {
        if (lanOnly) return "شبکه محلی (Wi-Fi / LAN)"
        if (store.prefs.bridgeHost.isNotBlank()) {
            return if (isBridgeConnected) "اینترنتی پایدار (متصل به گره شخصی)" else "اینترنتی (در حال اتصال به گره شخصی)"
        }
        if (store.prefs.blindRelaysEnabled && relay.connectedCount > 0) {
            return "اینترنتی چندمسیره (مستقیم + DHT + ${relay.connectedCount} رلهٔ کور)"
        }
        val lbl = getMyQuickHostAndLabel().second
        if (lbl.contains("IPv6") && store.prefs.dhtEnabled) {
            return "اینترنتی دوپشته (IPv6 مستقیم + DHT خودکار)"
        }
        if (lbl.startsWith("فقط شبکه محلی") && store.prefs.dhtEnabled && (dht.dhtNodeCount > 0 || dht.externalIp.isNotEmpty())) {
            return "اینترنتی غیرمتمرکز (DHT + پانچ چندسوکتی)"
        }
        return lbl
    }

    fun isCurrentRouteInternet(): Boolean {
        val lbl = getMyRouteLabel(false)
        return !lbl.startsWith("فقط شبکه محلی") && !lbl.startsWith("آدرس محلی")
    }

    fun getMyQuickAddress(): String {
        val host = getMyQuickHostAndLabel().first
        return if ((host.contains(":") && !host.endsWith("]")) || listenPort == 48291) host else "$host:$listenPort"
    }

    /** 100% UI-thread-safe compact multi-path OBS-... Invite ID (Bridge / Public / Tunnel / DHT / LAN). */
    fun createInviteLink(oneTime: Boolean, lanOnly: Boolean = false): String {
        if (!lanOnly && store.prefs.dhtEnabled) dht.boostKnockWatch(60)
        // Mandatory 128-bit expiring one-time burn token + identity key binding on all invites!
        val tok = store.createOneTimeToken()
        val myPub = store.me?.pubKey
        if (lanOnly) {
            val lanHost = lastProbe.lanIPv4.firstOrNull() ?: DirectNet.getFastLocalLanIPv4().firstOrNull() ?: "127.0.0.1"
            return SottoId.encode(lanHost, listenPort, tok, myPub) ?: "sotto://$lanHost?ot=$tok"
        }

        // 1) Personal Bridge -> SOT-... (works across 100% of 4G/CGNAT & roaming!)
        val bSpec = store.prefs.bridgeHost.trim()
        if (bSpec.isNotEmpty() && store.me != null) {
            val (bHost, bPort) = parseHostPort(bSpec, SottoId.DEFAULT_BRIDGE_PORT)
            SottoId.encodeBridge(bHost, bPort, getMyBridgeTag(), tok, myPub)?.let { return it }
        }

        // 1.5) Universal Multi-Path Invite (0x0F): embeds 32B pubKey + optional direct IPv6/Public IPv4
        val meNow = store.me
        if (store.prefs.blindRelaysEnabled && meNow != null && relay.connectedCount > 0) {
            val (hostU, lblU) = getMyQuickHostAndLabel()
            val directHint = if (!lblU.startsWith("فقط شبکه محلی") && !lblU.startsWith("آدرس محلی")) hostU else null
            val (hOnlyU, hPortU) = if (directHint != null) parseHostPort(directHint, listenPort) else Pair(null, listenPort)
            SottoId.encodeUniversal(meNow.pubKey, hOnlyU, hPortU, tok)?.let { return it }
        }

        // 2) Manual Public / UPnP / Private Tunnel / Dual-Stack IPv6+DHT!
        val (host, lbl) = getMyQuickHostAndLabel()
        if (!lbl.startsWith("فقط شبکه محلی") && !lbl.startsWith("آدرس محلی")) {
            val (hOnly, hPort) = parseHostPort(host, listenPort)
            val me = store.me
            if (lbl.contains("IPv6") && store.prefs.dhtEnabled && me != null) {
                val h20 = DhtP2p.computePeerDhtHash(me.pubKey)
                Thread({ dht.announceHash(h20) }, "obs-dht-ds").apply { isDaemon = true; start() }
                SottoId.encodeDualStack(hOnly, hPort, h20, tok, myPub)?.let { return it }
            }
            SottoId.encode(hOnly, hPort, tok, myPub)?.let { return it }
            return "sotto://$host?ot=$tok"
        }

        // 3) Zero-Server Mainline DHT + UDP Hole Punching
        val me = store.me
        if (store.prefs.dhtEnabled && me != null && (dht.dhtNodeCount > 0 || dht.externalIp.isNotEmpty())) {
            val h20 = DhtP2p.computePeerDhtHash(me.pubKey)
            Thread({ dht.announceHash(h20) }, "obs-dht-ann").apply { isDaemon = true; start() }
            SottoId.encodeDht(h20, dht.externalIp, dht.externalPort, tok, myPub)?.let { return it }
        }

        // 4) LAN fallback
        return SottoId.encode(host, listenPort, tok, myPub)
            ?: "sotto://${getMyQuickAddress()}?ot=$tok"
    }

    fun disconnectPeer(peerId: String) {
        val sock = peers.remove(peerId)
        udpPeers.remove(peerId)
        if (sock != null) try { sock.close() } catch (_: Exception) {}
        onPeerStatusChanged?.invoke(peerId)
    }

    /** Sends an async PC3 auto-handshake to a freshly imported contact via multi-path so both peers sync if reachable. */
    fun pingContactAsync(c: ContactRecord) {
        if (c.isSelf) return
        val me = store.me ?: return
        Thread({
            try {
                val myCard = Pc3Engine.exportContactCard(me, listenPort, buildMyEndpoints()).toByteArray(Charsets.UTF_8)
                deliverFrameMultiPath(c, FRAME_AUTO_HANDSHAKE, myCard)
            } catch (_: Exception) {}
        }, "obs-ping").apply { isDaemon = true; start() }
    }

    /** Multi-path contact connect: supports OBS-B (Bridge 4G/CGNAT), OBS-D (DHT+UDP), OBS-direct, obsidian://, and raw IP/DDNS. */
    fun connectByAddress(rawAddress: String): Result<ContactRecord> {
        val me = store.me ?: return Result.failure(IllegalStateException("هویت هنوز ساخته نشده است"))
        var clean = rawAddress.trim()
        var oneTimeToken: String? = null
        var expectedPubHex: String? = null
        var expectedKeyHashHex: String? = null
        var targetDefaultPort = 48291

        if (SottoId.looksLike(clean)) {
            val dec = SottoId.tryDecode(clean)
                ?: return Result.failure(IllegalArgumentException("آیدی دعوت معتبر نیست یا اشتباه تایپ شده است"))
            oneTimeToken = dec.oneTimeToken
            expectedPubHex = dec.pubHex
            expectedKeyHashHex = dec.keyHashHex
            if (dec.kind == "bridge") {
                return connectViaBridgeInvite(dec.host, dec.port, dec.peerTag ?: "", oneTimeToken, expectedPubHex, expectedKeyHashHex)
            }
            if (dec.kind == "dht") {
                return connectViaDhtInvite(dec.dhtHashHex ?: "", dec.host, dec.port, oneTimeToken, expectedPubHex, expectedKeyHashHex)
            }
            if (dec.kind == "universal") {
                return connectViaUniversalInvite(dec.pubHex ?: "", dec.host, dec.port, oneTimeToken)
            }
            if (dec.kind == "dual") {
                val v6Try = connectDirectEndpoints(listOf("${dec.host}:${dec.port}"), dec.port, oneTimeToken, expectedPubHex, expectedKeyHashHex, 1800, false)
                if (v6Try.isSuccess) return v6Try
                return connectViaDhtInvite(dec.dhtHashHex ?: "", "", 0, oneTimeToken, expectedPubHex, expectedKeyHashHex)
            }
            clean = if (dec.port == 48291) dec.host else "${dec.host}:${dec.port}"
            targetDefaultPort = dec.port
        } else {
            if (clean.startsWith("sotto://", ignoreCase = true)) clean = clean.substring(8)
            else if (clean.startsWith("obsidian://", ignoreCase = true)) clean = clean.substring(11)
            val qIdx = clean.indexOf('?')
            if (qIdx >= 0) {
                val qs = clean.substring(qIdx + 1)
                clean = clean.substring(0, qIdx)
                for (part in qs.split('&')) {
                    if (part.startsWith("ot=", ignoreCase = true)) oneTimeToken = part.substring(3).trim()
                }
            }
            clean = clean.trim('/')
        }
        if (clean.isEmpty()) return Result.failure(IllegalArgumentException("لطفاً شناسهٔ دعوت یا نشانی مخاطب را وارد نمایید."))
        val eps = clean.split(Regex("[,\\s]+")).map { it.trim() }.filter { it.isNotEmpty() }
        return connectDirectEndpoints(eps, targetDefaultPort, oneTimeToken, expectedPubHex, expectedKeyHashHex, 3600, true)
    }

    private fun connectDirectEndpoints(
        eps: List<String>, targetDefaultPort: Int, oneTimeToken: String?, expectedPubHex: String?, expectedKeyHashHex: String?, timeoutMs: Int, tryUdpFallback: Boolean
    ): Result<ContactRecord> {
        val me = store.me ?: return Result.failure(IllegalStateException("هویت هنوز ایجاد نشده است."))
        val myCard = Pc3Engine.exportContactCard(me, listenPort, buildMyEndpoints())
        val hsPayload = if (!oneTimeToken.isNullOrEmpty()) "OT:$oneTimeToken\n$myCard" else myCard

        val expanded = ArrayList(eps)
        if (eps.size == 1 && eps[0].isNotEmpty()) {
            val (dh, dp) = parseHostPort(eps[0], targetDefaultPort)
            if (dh.isNotEmpty() && !DirectNet.isPrivateOrCgnat(dh) && dh != "127.0.0.1") {
                val hFmt = if (dh.contains(":") && !dh.startsWith("[")) "[$dh]" else dh
                if (dp != 443 && !expanded.contains("$hFmt:443")) expanded.add("$hFmt:443")
                if (dp != 53 && !expanded.contains("$hFmt:53")) expanded.add("$hFmt:53")
            }
        }
        val sock = dialParallel(expanded, targetDefaultPort, timeoutMs)
        if (sock == null) {
            if (tryUdpFallback) {
                val (h, p) = parseHostPort(eps[0], targetDefaultPort)
                tryUdpHandshake(h, p, hsPayload, 4500)?.let { return Result.success(it) }
            }
            return Result.failure(RuntimeException("اتصال مستقیم به «${eps[0]}» برقرار نشد. در صورت قرار داشتن پشت NAT محدود، از مسیر اینترنتی دوپشته، همیار شبکه یا کارت غزل آفلاین استفاده فرمایید."))
        }

        return try {
            sock.soTimeout = 4000
            writeFrame(sock, FRAME_AUTO_HANDSHAKE, hsPayload.toByteArray(Charsets.UTF_8))

            val din = DataInputStream(sock.getInputStream())
            val total = din.readInt()
            if (total < 2 || total > 1024 * 1024) throw RuntimeException("پاسخ نامعتبر یا کد یک‌بارمصرف قبلاً استفاده شده است")
            val fk = din.readByte()
            val reply = ByteArray(total - 1)
            din.readFully(reply)
            sock.soTimeout = 0
            if (fk != FRAME_AUTO_HANDSHAKE) throw RuntimeException("پاسخ تبادل کلید PC3 دریافت نشد")

            val peerCard = Pc3Engine.importContactCard(String(reply, Charsets.UTF_8))
            if (!SottoId.matchesExpectedKey(peerCard.pubKey, expectedPubHex, expectedKeyHashHex)) {
                throw SecurityException("کلید عمومی مخاطب با دعوت‌نامه مطابقت ندارد — احتمال حمله میانی (MITM)")
            }
            val remoteIp = sock.inetAddress?.hostAddress?.substringBefore('%') ?: ""
            if (remoteIp.isNotEmpty()) {
                val epStr = if (remoteIp.contains(":")) "[$remoteIp]" else remoteIp
                if (!peerCard.endpoints.contains(epStr)) peerCard.endpoints.add(0, epStr)
            }
            val contact = store.upsertContact(peerCard.pubKey, peerCard.displayName, peerCard.port, peerCard.endpoints)
            registerSocket(contact.id, sock)
            Thread({ handleClient(sock, contact.id, true) }, "obs-rx").apply { isDaemon = true; start() }
            Result.success(contact)
        } catch (e: Exception) {
            try { sock.close() } catch (_: Exception) {}
            Result.failure(e)
        }
    }

    private fun connectViaUniversalInvite(targetPubHex: String, directHost: String, directPort: Int, otToken: String?): Result<ContactRecord> {
        val me = store.me ?: return Result.failure(IllegalStateException("هویت هنوز ایجاد نشده است."))
        val targetPub = Pc3Engine.fromHex(targetPubHex)
        if (targetPub.size != 32) return Result.failure(IllegalArgumentException("شناسهٔ دعوت معتبر نیست."))

        // 1) Try fast Direct TCP first if direct IPv6/IPv4 hint is embedded (50ms on LAN/IPv6!)
        if (directHost.isNotEmpty()) {
            val dRes = connectDirectEndpoints(listOf("$directHost:$directPort"), directPort, otToken, targetPubHex, null, 1600, false)
            if (dRes.isSuccess) return dRes
        }

        // 2) Send 100% PC3-encrypted Persian Ghazal Handshake over Blind Relays (ZERO leak on relay!) + parallel DHT!
        val hsJson = JSONObject()
            .put("t", "hs")
            .put("name", me.displayName)
            .put("port", listenPort)
            .put("eps", buildMyEndpoints().joinToString(","))
            .put("ot", otToken ?: "")
            .put("pqek", getMyPqEkB64())
            .put("reply", false)
            .toString()
        val wire = sealSmart(targetPub, 5, hsJson.toByteArray(Charsets.UTF_8), false)

        val latch = CountDownLatch(1)
        synchronized(hsWaitLock) { hsWaitResult = null; hsWaitLatch = latch; hsExpectedPubHex = targetPubHex; hsExpectedKeyHashHex = null }
        return try {
            var relayPublished = if (store.prefs.blindRelaysEnabled) {
                relay.publishBlindContent(targetPub, wire, 3500)
            } else false

            if (store.prefs.dhtEnabled) {
                Thread({
                    try {
                        val h20 = DhtP2p.computePeerDhtHash(targetPub)
                        val found = dht.lookupPeersByPrefix(h20, 2200)
                        if (found.isNotEmpty()) {
                            dht.knockAndSendReliable(h20, found, FRAME_PERSIAN, wire.toByteArray(Charsets.UTF_8), 4500)
                        }
                    } catch (_: Exception) {}
                }, "obs-u-dht").apply { isDaemon = true; start() }
            }

            if (latch.await(2000, TimeUnit.MILLISECONDS)) {
                val res = synchronized(hsWaitLock) { hsWaitResult }
                if (res != null) return Result.success(res)
            }
            // Retry publish once across all relays so both devices overlap 100%!
            if (store.prefs.blindRelaysEnabled) {
                if (relay.publishBlindContent(targetPub, wire, 2500)) relayPublished = true
            }
            if (latch.await(4500, TimeUnit.MILLISECONDS)) {
                val res = synchronized(hsWaitLock) { hsWaitResult }
                if (res != null) return Result.success(res)
            }
            if (relayPublished) {
                val eps = if (directHost.isNotEmpty()) listOf(directHost) else emptyList()
                val c = store.upsertContact(targetPub, "مخاطب ${targetPubHex.take(6)}", directPort, eps)
                return Result.success(c)
            }
            Result.failure(RuntimeException("اتصال به مخاطب از مسیرهای مستقیم، DHT و رله‌های غیرمتمرکز برقرار نشد. لطفاً اتصال اینترنت خود را بررسی نمایید."))
        } finally {
            synchronized(hsWaitLock) { hsWaitLatch = null }
        }
    }

    private fun connectViaBridgeInvite(bridgeHost: String, bridgePort: Int, peerTag: String, otToken: String?, expectedPubHex: String?, expectedKeyHashHex: String?): Result<ContactRecord> {
        val me = store.me ?: return Result.failure(IllegalStateException("هویت هنوز ساخته نشده است"))
        val bridgeAddr = "$bridgeHost:$bridgePort"
        if (store.prefs.bridgeHost.isBlank()) {
            store.prefs.bridgeHost = bridgeAddr
            store.save()
            reconnectBridge()
        }
        var deadline = System.currentTimeMillis() + 3200L
        while (!isBridgeConnected && System.currentTimeMillis() < deadline && running.get()) {
            try { Thread.sleep(80) } catch (_: Exception) { break }
        }
        if (!isBridgeConnected) {
            store.prefs.bridgeHost = bridgeAddr
            store.save()
            reconnectBridge()
            deadline = System.currentTimeMillis() + 3500L
            while (!isBridgeConnected && System.currentTimeMillis() < deadline && running.get()) {
                try { Thread.sleep(80) } catch (_: Exception) { break }
            }
        }
        if (!isBridgeConnected) {
            return Result.failure(RuntimeException("اتصال به گره شخصی «$bridgeAddr» برقرار نشد. مطمئن شوید SottoBridge روشن است."))
        }

        val myCard = Pc3Engine.exportContactCard(me, listenPort, buildMyEndpoints())
        val hsPayload = if (!otToken.isNullOrEmpty()) "OT:$otToken\n$myCard" else myCard

        val latch = CountDownLatch(1)
        synchronized(hsWaitLock) { hsWaitResult = null; hsWaitLatch = latch; hsExpectedPubHex = expectedPubHex; hsExpectedKeyHashHex = expectedKeyHashHex }
        return try {
            if (!sendViaBridge(peerTag, FRAME_AUTO_HANDSHAKE, hsPayload.toByteArray(Charsets.UTF_8))) {
                Result.failure(RuntimeException("ارسال درخواست اتصال از طریق گره شخصی ناموفق بود"))
            } else if (latch.await(6000, TimeUnit.MILLISECONDS)) {
                val res = synchronized(hsWaitLock) { hsWaitResult }
                if (res != null) Result.success(res) else Result.failure(RuntimeException("پاسخ تبادل کلید دریافت نشد"))
            } else {
                Result.failure(RuntimeException("پاسخ از مخاطب روی گره شخصی «$bridgeAddr» دریافت نشد. مطمئن شوید آبسیدین روی دستگاه مخاطب باز است."))
            }
        } finally {
            synchronized(hsWaitLock) { hsWaitLatch = null }
        }
    }

    private fun connectViaDhtInvite(dhtHashHex: String, hintHost: String, hintPort: Int, otToken: String?, expectedPubHex: String?, expectedKeyHashHex: String?): Result<ContactRecord> {
        val me = store.me ?: return Result.failure(IllegalStateException("هویت هنوز ساخته نشده است"))
        val myCard = Pc3Engine.exportContactCard(me, listenPort, buildMyEndpoints())
        val hsPayload = if (!otToken.isNullOrEmpty()) "OT:$otToken\n$myCard" else myCard

        val candidates = ArrayList<InetSocketAddress>()
        if (hintHost.isNotEmpty() && hintPort > 0) {
            try { candidates.add(InetSocketAddress(InetAddress.getByName(hintHost), hintPort)) } catch (_: Exception) {}
        }
        val h20 = Pc3Engine.fromHex(dhtHashHex)
        if (h20.size == 20) {
            for (ep in dht.lookupPeersByPrefix(h20, 3500)) {
                if (!candidates.contains(ep)) candidates.add(ep)
            }
        }
        if (candidates.isEmpty()) {
            return Result.failure(RuntimeException("مخاطب در شبکه غیرمتمرکز DHT پیدا نشد. برای اتصال تضمینی پشت CGNAT از گره شخصی (Personal Bridge) استفاده کنید."))
        }

        val latch = CountDownLatch(1)
        synchronized(hsWaitLock) { hsWaitResult = null; hsWaitLatch = latch }
        return try {
            dht.boostKnockWatch(45)
            val hsBytes = hsPayload.toByteArray(Charsets.UTF_8)
            Thread({ dht.knockAndSendReliable(h20, candidates, FRAME_AUTO_HANDSHAKE, hsBytes, 7500) }, "obs-dht-hs").apply { isDaemon = true; start() }
            if (latch.await(9000, TimeUnit.MILLISECONDS)) {
                val res = synchronized(hsWaitLock) { hsWaitResult }
                if (res != null) Result.success(res) else Result.failure(RuntimeException("پاسخی از مخاطب دریافت نشد."))
            } else {
                Result.failure(RuntimeException("مخاطب در شبکه غیرمتمرکز DHT شناسایی شد، اما محدودیت NAT متقارن (Symmetric CGNAT) در شبکهٔ اپراتور مانع برقراری ارتباط مستقیم UDP گردید. لطفاً از همیار شبکه، گره شخصی یا کارت غزل آفلاین استفاده فرمایید."))
            }
        } finally {
            synchronized(hsWaitLock) { hsWaitLatch = null }
        }
    }

    private fun tryUdpHandshake(host: String, port: Int, hsPayload: String, timeoutMs: Int): ContactRecord? {
        return try {
            val addr = InetAddress.getAllByName(host).firstOrNull { it is Inet4Address } ?: return null
            val ep = InetSocketAddress(addr, port)
            val latch = CountDownLatch(1)
            synchronized(hsWaitLock) { hsWaitResult = null; hsWaitLatch = latch }
            try {
                if (!dht.sendReliableFrame(ep, FRAME_AUTO_HANDSHAKE, hsPayload.toByteArray(Charsets.UTF_8), minOf(3000, timeoutMs))) return null
                if (latch.await(timeoutMs.toLong(), TimeUnit.MILLISECONDS)) synchronized(hsWaitLock) { hsWaitResult } else null
            } finally {
                synchronized(hsWaitLock) { hsWaitLatch = null }
            }
        } catch (_: Exception) { null }
    }

    /* ==================== 4-TIER MULTI-PATH AUTO-FAILOVER ==================== */

    private fun deliverFrameMultiPath(contact: ContactRecord, frameKind: Byte, payload: ByteArray, ackMsgId: String? = null): Boolean {
        if (contact.isSelf) return false
        val nowMs = System.currentTimeMillis()
        val skipDial = (tcpFailUntilMs[contact.id] ?: 0L) > nowMs

        // Tier 1: Already-open live TCP socket (0ms!) OR fast LAN dial (skipped during 45s cooldown when behind VPN/CGNAT!)
        var liveSock = peers[contact.id]?.takeIf { it.isConnected && !it.isClosed }
        if (liveSock == null && !skipDial) {
            liveSock = ensureConnected(contact)
            if (liveSock == null && ((store.prefs.blindRelaysEnabled && relay.connectedCount > 0) || isBridgeConnected)) {
                tcpFailUntilMs[contact.id] = nowMs + 45000L
            }
        }
        liveSock?.let { sock ->
            var tcpWrote = false
            val verifyAck = !ackMsgId.isNullOrEmpty() && frameKind == FRAME_PERSIAN &&
                ((store.prefs.blindRelaysEnabled && relay.connectedCount > 0) || isBridgeConnected)
            val ackLatch = if (verifyAck) CountDownLatch(1).also { ackWaiters[ackMsgId!!] = it } else null
            try {
                writeFrame(sock, frameKind, payload)
                tcpWrote = true
            } catch (_: Exception) {
                if (peers[contact.id] === sock) peers.remove(contact.id)
                writeLocks.remove(sock)
                try { sock.close() } catch (_: Exception) {}
                if (!skipDial) {
                    ensureConnected(contact)?.let { fresh ->
                        try { writeFrame(fresh, frameKind, payload); tcpWrote = true } catch (_: Exception) {}
                    }
                }
            }
            if (tcpWrote) {
                if (!verifyAck || ackLatch == null) return true
                val gotAck = try { ackLatch.await(750, TimeUnit.MILLISECONDS) } catch (_: Exception) { false }
                ackWaiters.remove(ackMsgId)
                if (gotAck) return true
                tcpFailUntilMs[contact.id] = nowMs + 45000L
            } else if (ackLatch != null) {
                ackWaiters.remove(ackMsgId)
            }
        }
        // Tier 2a: Cached live UDP peer (fast path)
        if (store.prefs.dhtEnabled) {
            val cached = udpPeers[contact.id]
            if (cached != null && dht.sendReliableFrame(cached, frameKind, payload, 1200)) return true
        }
        // Tier 3: Personal Bridge OR Automatic Domestic Volunteer Blind Relay
        if (isBridgeConnected && sendViaBridge(contact.id, frameKind, payload)) {
            return true
        }
        // Tier 4: Zero-Knowledge Decentralized Blind Relays (TCP 443 WSS — fast ~350ms, zero 8s DHT stall!)
        if (frameKind == FRAME_PERSIAN && store.prefs.blindRelaysEnabled) {
            try {
                val peerPub = Pc3Engine.fromHex(contact.pubHex)
                val wireTxt = String(payload, Charsets.UTF_8)
                if (relay.publishBlindContent(peerPub, wireTxt, 3500)) return true
            } catch (_: Exception) {}
        }
        // Tier 2b: Full Decentralized DHT Lookup + Knock-Box (domestic intranet survival fallback!)
        if (store.prefs.dhtEnabled) {
            try {
                val h20 = DhtP2p.computePeerDhtHash(Pc3Engine.fromHex(contact.pubHex))
                val cands = ArrayList(dht.lookupPeersByPrefix(h20, 2400))
                val live = if (cands.isNotEmpty()) dht.knockAndSendReliable(h20, cands, frameKind, payload, 5500) else null
                if (live != null) {
                    udpPeers[contact.id] = live
                    return true
                }
            } catch (_: Exception) {}
        }
        return false
    }

    /** Imports a raw encrypted Persian Ghazal message received via SMS or Bluetooth/offline channel. */
    fun importRawGhazalMessage(rawText: String): Result<String> {
        if (store.me == null) return Result.failure(IllegalStateException("هویت وجود ندارد"))
        if (!openAndDispatchWire(rawText.trim(), "", null, false))
            return Result.failure(IllegalArgumentException("این غزل برای هویت شما رمزنگاری نشده یا ناقص است"))
        return Result.success("پیام غزل پساکوانتومی رمزگشایی و به گفتگو اضافه شد ✓")
    }

    private fun pickVolunteerRelayEndpoint(): String {
        if (!store.prefs.dhtEnabled) return ""
        return try {
            for (ep in dht.lookupVolunteerRelays(2000)) {
                val ip = ep.address.hostAddress ?: continue
                if (ip == dht.externalIp && ep.port == listenPort) continue
                if (!DirectNet.isPrivateOrCgnat(ip)) return "$ip:${ep.port}"
            }
            ""
        } catch (_: Exception) { "" }
    }

    /* ==================== PERSONAL BRIDGE CLIENT + SHARED UDP/BRIDGE HANDLER ==================== */

    private fun bridgeClientLoop() {
        var volRetry = 0
        while (running.get()) {
            var hostSpec = store.prefs.bridgeHost.trim()
            val me = store.me
            if (hostSpec.isEmpty() && me != null && store.prefs.dhtEnabled && !store.prefs.volunteerRelayMode) {
                if (volRetry % 4 == 0 && dht.dhtNodeCount > 0) {
                    hostSpec = pickVolunteerRelayEndpoint()
                }
                volRetry++
            }
            if (hostSpec.isEmpty() || me == null) {
                isBridgeConnected = false
                bridgeStatus = if (store.prefs.volunteerRelayMode) "این دستگاه همیار شبکه است (آماده کمک کور)" else "غیرفعال (جستجوی خودکار همیار)"
                for (i in 0 until 30) {
                    if (!running.get() || bridgeReconnectReq) break
                    try { Thread.sleep(100) } catch (_: Exception) {}
                }
                bridgeReconnectReq = false
                continue
            }
            bridgeReconnectReq = false
            val (bHost, bPort) = parseHostPort(hostSpec, SottoId.DEFAULT_BRIDGE_PORT)
            bridgeStatus = "در حال اتصال به $bHost (پورت‌های $bPort / 443 / 53)..."

            var sock = dialParallel(listOf("$bHost:$bPort"), bPort, 2200)
            if (sock == null && bHost != "127.0.0.1" && bHost != "localhost") {
                val stealthCands = ArrayList<String>().apply {
                    if (bPort != 443) add("$bHost:443")
                    if (bPort != 53) add("$bHost:53")
                }
                if (stealthCands.isNotEmpty()) sock = dialParallel(stealthCands, 443, 2800)
            }
            val connectedPort = sock?.port?.takeIf { it > 0 } ?: bPort

            if (sock == null) {
                isBridgeConnected = false
                bridgeStatus = "عدم دسترسی به $bHost (پورت‌های $bPort/443/53)"
                val wait = if (backgroundMode) 150 else 40
                for (i in 0 until wait) {
                    if (!running.get() || bridgeReconnectReq) break
                    try { Thread.sleep(100) } catch (_: Exception) {}
                }
                continue
            }

            try {
                val myPubHex = Pc3Engine.toHex(me.pubKey)
                val myTag = getMyBridgeTag()
                val reg = JSONObject()
                    .put("pub", myPubHex)
                    .put("tag", myTag)
                    .put("sec", store.prefs.bridgeSecret)
                    .toString()
                    .toByteArray(Charsets.UTF_8)
                writeFrame(sock, FRAME_BRIDGE_REGISTER, reg)

                val din = DataInputStream(sock.getInputStream())
                while (running.get() && !sock.isClosed && !bridgeReconnectReq) {
                    val total = din.readInt()
                    if (total < 1 || total > MAX_AUTH_FRAME) break
                    val fk = din.readByte()
                    val payload = ByteArray(total - 1)
                    din.readFully(payload)
                    if (fk == FRAME_BRIDGE_CHALLENGE) {
                        try {
                            val ch = JSONObject(String(payload, Charsets.UTF_8))
                            val bpub = Pc3Engine.fromHex(ch.optString("bpub", ""))
                            val nonceHex = ch.optString("nonce", "")
                            if (bpub.size != 32 || nonceHex.isEmpty()) break
                            val ss = X25519.sharedSecret(me.privKey, bpub)
                            val proof = AesGcm.hmacSha256(ss, "SOTTO-BRIDGE-AUTH-V1|$nonceHex|$myPubHex".toByteArray(Charsets.UTF_8))
                            val authObj = JSONObject()
                                .put("pub", myPubHex)
                                .put("tag", myTag)
                                .put("proof", Pc3Engine.toHex(proof))
                                .toString()
                                .toByteArray(Charsets.UTF_8)
                            writeFrame(sock, FRAME_BRIDGE_AUTH, authObj)
                        } catch (_: Exception) { break }
                    } else if (fk == FRAME_BRIDGE_ACK) {
                        try {
                            val ack = JSONObject(String(payload, Charsets.UTF_8))
                            val ok = ack.optBoolean("ok", false)
                            if (ok && !isBridgeConnected) {
                                synchronized(bridgeLock) { bridgeSock = sock; isBridgeConnected = true }
                                bridgeStatus = "متصل به گره شخصی ($bHost:$connectedPort)"
                                onPeerStatusChanged?.invoke("")
                                Thread({ try { flushPendingOutbox(null) } catch (_: Exception) {} }, "obs-br-flush").apply { isDaemon = true; start() }
                            } else if (!ok && ack.optString("err", "").isNotEmpty()) {
                                bridgeStatus = ack.optString("err")
                            }
                        } catch (_: Exception) {}
                    } else if (fk == FRAME_BRIDGE_ROUTE) {
                        try {
                            val rt = JSONObject(String(payload, Charsets.UTF_8))
                            val fromPub = rt.optString("from", "")
                            val innerFk = rt.optInt("fk", 0).toByte()
                            val innerBytes = Base64.decode(rt.optString("b64", ""), Base64.DEFAULT)
                            handleExternalFrame("bridge", null, fromPub, innerFk, innerBytes)
                        } catch (_: Exception) {}
                    }
                }
            } catch (_: Exception) {
            } finally {
                synchronized(bridgeLock) {
                    if (bridgeSock === sock) { bridgeSock = null; isBridgeConnected = false }
                }
                writeLocks.remove(sock)
                try { sock.close() } catch (_: Exception) {}
                if (running.get() && !bridgeReconnectReq) {
                    bridgeStatus = "در حال اتصال مجدد..."
                    for (i in 0 until 30) {
                        if (!running.get() || bridgeReconnectReq) break
                        try { Thread.sleep(100) } catch (_: Exception) {}
                    }
                }
            }
        }
    }

    private fun sendViaBridge(targetPubOrTag: String, innerFrameKind: Byte, innerPayload: ByteArray): Boolean {
        val sock = synchronized(bridgeLock) { bridgeSock } ?: return false
        val me = store.me ?: return false
        if (sock.isClosed || !sock.isConnected) return false
        return try {
            val rt = JSONObject()
                .put("to", targetPubOrTag.lowercase())
                .put("from", Pc3Engine.toHex(me.pubKey))
                .put("fk", innerFrameKind.toInt() and 0xFF)
                .put("b64", Base64.encodeToString(innerPayload, Base64.NO_WRAP))
                .toString()
                .toByteArray(Charsets.UTF_8)
            writeFrame(sock, FRAME_BRIDGE_ROUTE, rt)
            true
        } catch (_: Exception) { false }
    }

    private fun handleExternalFrame(transport: String, udpRemote: InetSocketAddress?, bridgeFromPub: String, frameKind: Byte, payload: ByteArray) {
        val me = store.me ?: return
        val remoteIp = udpRemote?.address?.hostAddress?.substringBefore('%') ?: ""

        if (frameKind == FRAME_BLIND_DROP) {
            if (store.prefs.homeNodeMode || store.prefs.friendMeshEnabled) {
                try {
                    val o = JSONObject(String(payload, Charsets.UTF_8))
                    val id = o.optString("id", "")
                    val tag = o.optString("tag", "")
                    val wire = o.optString("wire", "")
                    val exp = o.optLong("exp", System.currentTimeMillis() / 1000L + 48L * 3600L)
                    if (id.isNotEmpty() && tag.isNotEmpty() && wire.isNotEmpty()) {
                        store.addBlindDrop(BlindDropRecord(id, tag, wire, exp))
                    }
                } catch (_: Exception) {}
            }
            return
        }

        if (frameKind == FRAME_AUTO_HANDSHAKE) {
            try {
                var rawHs = String(payload, Charsets.UTF_8)
                val isReply = rawHs.startsWith("REPLY\n")
                if (isReply) rawHs = rawHs.substring(6)
                var otConsumed = false
                if (rawHs.startsWith("OT:")) {
                    val nl = rawHs.indexOf('\n')
                    if (nl > 3) {
                        val tok = rawHs.substring(3, nl).trim()
                        rawHs = rawHs.substring(nl + 1)
                        if (!store.consumeOneTimeToken(tok)) return
                        otConsumed = true
                    }
                }
                val peerCard = Pc3Engine.importContactCard(rawHs)
                val peerHex = Pc3Engine.toHex(peerCard.pubKey)
                val existed = store.findContact(peerHex) != null

                var waitingActive = false
                var expPub: String? = null
                var expKh: String? = null
                synchronized(hsWaitLock) {
                    waitingActive = hsWaitLatch != null
                    expPub = hsExpectedPubHex
                    expKh = hsExpectedKeyHashHex
                }
                if (isReply || waitingActive) {
                    if (!SottoId.matchesExpectedKey(peerCard.pubKey, expPub, expKh)) return
                } else if (!existed && !otConsumed) {
                    return
                }

                if (udpRemote != null && remoteIp.isNotEmpty()) {
                    val epStr = "$remoteIp:${udpRemote.port}"
                    if (!peerCard.endpoints.contains(epStr)) peerCard.endpoints.add(0, epStr)
                }
                val c = store.upsertContact(peerCard.pubKey, peerCard.displayName, peerCard.port, peerCard.endpoints)
                if (udpRemote != null) udpPeers[c.id] = udpRemote

                var wasWaiting = false
                synchronized(hsWaitLock) {
                    val l = hsWaitLatch
                    if (l != null) {
                        hsWaitResult = c
                        l.countDown()
                        wasWaiting = true
                    }
                }

                if (!isReply && !wasWaiting) {
                    val myCard = "REPLY\n" + Pc3Engine.exportContactCard(me, listenPort, buildMyEndpoints())
                    val replyBytes = myCard.toByteArray(Charsets.UTF_8)
                    if (transport == "bridge") sendViaBridge(bridgeFromPub.ifEmpty { c.id }, FRAME_AUTO_HANDSHAKE, replyBytes)
                    else if (transport == "udp" && udpRemote != null) dht.sendReliableFrame(udpRemote, FRAME_AUTO_HANDSHAKE, replyBytes, 3000)
                }

                if (!existed) onContactAdded?.invoke(c)
                onPeerStatusChanged?.invoke(c.id)
                sendPqSyncAsync(peerCard.pubKey, false)
            } catch (_: Exception) {}
            return
        }

        if (frameKind == FRAME_CALL_AUDIO) {
            if (payload.size >= 28) {
                val seq = ((payload[8].toInt() and 0xFF) shl 24) or ((payload[9].toInt() and 0xFF) shl 16) or
                    ((payload[10].toInt() and 0xFF) shl 8) or (payload[11].toInt() and 0xFF)
                val pcm = tryOpenActiveCallFrame(payload)
                if (pcm != null && callReplayGuard.accept(seq)) onCallAudioReceived?.invoke(pcm)
            }
            return
        }

        if (frameKind == FRAME_PERSIAN) {
            val wireText = String(payload, Charsets.UTF_8)
            openAndDispatchWire(wireText, remoteIp, udpRemote, false)
        }
    }

    private fun outboxSyncLoop() {
        while (running.get()) {
            val ticks = if (backgroundMode) 600 else 60
            for (i in 0 until ticks) {
                if (!running.get()) return
                try { Thread.sleep(100) } catch (_: Exception) { return }
            }
            if (!running.get() || store.me == null) continue
            try {
                if (store.getPendingOutbox().isNotEmpty()) flushPendingOutbox(null)
            } catch (_: Exception) {}
        }
    }

    fun flushPendingOutbox(specificPeerId: String?) {
        val pending = store.getPendingOutbox(specificPeerId)
        for (m in pending) {
            val c = store.findContact(m.peerId) ?: continue
            if (c.isSelf || m.wireText.isEmpty()) continue
            if (deliverFrameMultiPath(c, FRAME_PERSIAN, m.wireText.toByteArray(Charsets.UTF_8))) {
                store.markDelivered(m.id)
                onMessageUpdated?.invoke(m.peerId)
            }
        }
    }

    private fun deliverBlindDropsToConnectedPeer(peerId: String, sock: Socket) {
        if (sock.isClosed) return
        try {
            val tag = computeTargetTag(Pc3Engine.fromHex(peerId))
            val drops = store.takeBlindDropsForTag(tag)
            for (d in drops) writeFrame(sock, FRAME_PERSIAN, d.wireText.toByteArray(Charsets.UTF_8))
        } catch (_: Exception) {}
    }

    private fun relayToOnlineFriendsMesh(targetContact: ContactRecord, msgId: String, wireText: String): Boolean {
        if (!store.prefs.friendMeshEnabled) return false
        val targetTag = computeTargetTag(Pc3Engine.fromHex(targetContact.pubHex))
        val cap = JSONObject()
            .put("id", msgId).put("tag", targetTag)
            .put("exp", System.currentTimeMillis() / 1000L + 48L * 3600L)
            .put("wire", wireText).toString().toByteArray(Charsets.UTF_8)

        var relayed = false
        for ((pid, sock) in peers.entries) {
            if (pid == targetContact.id || sock.isClosed || !sock.isConnected) continue
            try { writeFrame(sock, FRAME_BLIND_DROP, cap); relayed = true } catch (_: Exception) {}
        }
        if (relayed) {
            store.markRelayed(msgId)
            onMessageUpdated?.invoke(targetContact.id)
        }
        return relayed
    }

    fun getNearbyPeers(): List<DiscoveredPeer> {
        val now = System.currentTimeMillis() / 1000L
        val out = ArrayList<DiscoveredPeer>()
        val it = nearby.entries.iterator()
        while (it.hasNext()) {
            val e = it.next()
            if (now - e.value.seenAt <= 7L) out.add(e.value)
            else it.remove()
        }
        return out
    }

    fun isPeerConnected(peerId: String): Boolean {
        if (peerExplicitOffline.contains(peerId)) return false
        return (peerOnlineUntilMs[peerId] ?: 0L) > System.currentTimeMillis()
    }

    fun setActiveCall(peerId: String, callId: String, peerPub: ByteArray) {
        val me = store.me ?: return
        synchronized(callLock) {
            activeCallPeerId = peerId
            activeCallId = callId
            activeCallPeerPub = peerPub
            val st = store.getOrCreatePc4State(peerId)
            activeCallKey = Pc4Engine.deriveCallKeySmart(me, peerPub, st, callId)
            activeCallFallbackKey = Pc3Engine.deriveCallKey(me, peerPub, callId)
            callSeq.set(0)
            callReplayGuard.reset()
        }
    }

    fun clearActiveCall() {
        synchronized(callLock) {
            activeCallPeerId = null
            activeCallId = null
            activeCallPeerPub = null
            activeCallKey = null
            activeCallFallbackKey = null
            callSeq.set(0)
            callReplayGuard.reset()
        }
    }

    private fun tryOpenActiveCallFrame(payload: ByteArray): ByteArray? {
        val me = store.me ?: return null
        val ck: ByteArray?
        val fb: ByteArray?
        val pid: String?
        val cid: String?
        val ppub: ByteArray?
        synchronized(callLock) {
            ck = activeCallKey
            fb = activeCallFallbackKey
            pid = activeCallPeerId
            cid = activeCallId
            ppub = activeCallPeerPub
        }
        if (ck == null) return null
        var pcm = Pc3Engine.openCallFrame(ck, payload)
        if (pcm == null && fb != null) pcm = Pc3Engine.openCallFrame(fb, payload)
        if (pcm == null && pid != null && cid != null && ppub != null) {
            val fresh = Pc4Engine.deriveCallKeySmart(me, ppub, store.getOrCreatePc4State(pid), cid)
            pcm = Pc3Engine.openCallFrame(fresh, payload)
            if (pcm != null) {
                synchronized(callLock) {
                    if (activeCallId == cid) activeCallKey = fresh
                }
            }
        }
        return pcm
    }

    fun sendCallAudioPcm(pcm: ByteArray) {
        val (pid, key) = synchronized(callLock) { Pair(activeCallPeerId, activeCallKey) }
        if (pid == null || key == null) return
        val enc = Pc3Engine.sealCallFrame(key, callSeq.incrementAndGet(), pcm)
        val sock = peers[pid]
        if (sock != null && !sock.isClosed) {
            try { writeFrame(sock, FRAME_CALL_AUDIO, enc); return } catch (_: Exception) {}
        }
        udpPeers[pid]?.let { ep ->
            dht.sendVoicePacket(ep, enc)
            return
        }
        if (isBridgeConnected) sendViaBridge(pid, FRAME_CALL_AUDIO, enc)
    }

    private fun acceptLoop(ss: ServerSocket) {
        while (running.get()) {
            try {
                val sock = ss.accept().apply { tcpNoDelay = true }
                val rip = sock.inetAddress?.hostAddress?.substringBefore('%') ?: "unknown"
                val allow = synchronized(dosLock) {
                    val cur = ipConnCounts[rip] ?: 0
                    if (totalIncomingConns < MAX_INCOMING_CONNS && cur < MAX_INCOMING_PER_IP) {
                        totalIncomingConns++
                        ipConnCounts[rip] = cur + 1
                        true
                    } else false
                }
                if (!allow) { try { sock.close() } catch (_: Exception) {}; continue }
                Thread({
                    try { handleClient(sock, null, false) }
                    finally {
                        synchronized(dosLock) {
                            totalIncomingConns = maxOf(0, totalIncomingConns - 1)
                            val c = ipConnCounts[rip] ?: 0
                            if (c <= 1) ipConnCounts.remove(rip) else ipConnCounts[rip] = c - 1
                        }
                    }
                }, "obs-cli").apply { isDaemon = true; start() }
            } catch (_: Exception) {
                if (!running.get()) break
            }
        }
    }

    private fun handleClient(sock: Socket, initialPeerId: String?, initialHandshakeDone: Boolean) {
        var peerId = initialPeerId
        var handshakeDone = initialHandshakeDone
        val remoteIp = sock.inetAddress?.hostAddress?.substringBefore('%') ?: ""
        var hbChalPriv: ByteArray? = null
        var hbChalNonce: String? = null
        var hbPendingPub: String? = null
        var hbPendingTag: String? = null
        var hbAuthedPub: String? = null
        var rateWindowSec = 0L
        var framesInSec = 0
        try {
            if (!handshakeDone) sock.soTimeout = PREAUTH_TIMEOUT_MS
            val din = DataInputStream(sock.getInputStream())
            while (running.get() && !sock.isClosed) {
                val isAuthed = handshakeDone || !peerId.isNullOrEmpty() || !hbAuthedPub.isNullOrEmpty()
                val maxLen = if (isAuthed) MAX_AUTH_FRAME else MAX_PREAUTH_FRAME
                val total = din.readInt()
                if (total < 1 || total > maxLen) break
                val kind = din.readByte()
                val payload = ByteArray(total - 1)
                din.readFully(payload)

                val nowSec = System.currentTimeMillis() / 1000L
                if (nowSec != rateWindowSec) { rateWindowSec = nowSec; framesInSec = 0 }
                if (++framesInSec > 60) break

                if (kind == FRAME_KEEPALIVE) continue

                if (kind == FRAME_BRIDGE_REGISTER && (store.prefs.homeNodeMode || store.prefs.volunteerRelayMode)) {
                    try {
                        val reg = JSONObject(String(payload, Charsets.UTF_8))
                        val sec = reg.optString("sec", "")
                        if (store.prefs.bridgeSecret.isNotEmpty() && sec != store.prefs.bridgeSecret) {
                            writeFrame(sock, FRAME_BRIDGE_ACK, JSONObject().put("ok", false).put("err", "رمز اشتباه است").toString().toByteArray(Charsets.UTF_8))
                            break
                        }
                        val rpub = reg.optString("pub", "").lowercase()
                        if (rpub.length == 64) {
                            val rtag = reg.optString("tag", rpub.take(8)).lowercase()
                            val (bPriv, bPub) = X25519.generateKeyPair()
                            hbChalPriv = bPriv
                            hbChalNonce = Pc3Engine.toHex(AesGcm.randomBytes(32))
                            hbPendingPub = rpub
                            hbPendingTag = rtag
                            writeFrame(sock, FRAME_BRIDGE_CHALLENGE, JSONObject().put("bpub", Pc3Engine.toHex(bPub)).put("nonce", hbChalNonce).toString().toByteArray(Charsets.UTF_8))
                        }
                    } catch (_: Exception) { break }
                    continue
                }

                if (kind == FRAME_BRIDGE_AUTH && (store.prefs.homeNodeMode || store.prefs.volunteerRelayMode)) {
                    try {
                        val cPriv = hbChalPriv ?: break
                        val cNonce = hbChalNonce ?: break
                        val pPub = hbPendingPub ?: break
                        val pTag = hbPendingTag ?: pPub.take(8)
                        val auth = JSONObject(String(payload, Charsets.UTF_8))
                        val proofBytes = Pc3Engine.fromHex(auth.optString("proof", "").lowercase())
                        val peerPubBytes = Pc3Engine.fromHex(pPub)
                        if (proofBytes.size != 32 || peerPubBytes.size != 32) break
                        val ss = X25519.sharedSecret(cPriv, peerPubBytes)
                        val exp = AesGcm.hmacSha256(ss, "SOTTO-BRIDGE-AUTH-V1|$cNonce|$pPub".toByteArray(Charsets.UTF_8))
                        hbChalPriv = null
                        hbChalNonce = null
                        if (!AesGcm.constantTimeEquals(proofBytes, exp)) {
                            writeFrame(sock, FRAME_BRIDGE_ACK, JSONObject().put("ok", false).put("err", "اثبات مالکیت کلید نامعتبر است").toString().toByteArray(Charsets.UTF_8))
                            break
                        }
                        sock.soTimeout = 0
                        hbAuthedPub = pPub
                        val queued = synchronized(homeBridgeLock) {
                            homeBridgeByPub[pPub] = sock
                            homeBridgeTagToPub[pTag] = pPub
                            homeBridgeMailbox.remove(pPub)
                        }
                        writeFrame(sock, FRAME_BRIDGE_ACK, JSONObject().put("ok", true).put("online", true).put("tag", pTag).toString().toByteArray(Charsets.UTF_8))
                        queued?.forEach { q -> writeFrame(sock, FRAME_BRIDGE_ROUTE, q.toString().toByteArray(Charsets.UTF_8)) }
                    } catch (_: Exception) { break }
                    continue
                }

                if (kind == FRAME_BRIDGE_ROUTE && (store.prefs.homeNodeMode || store.prefs.volunteerRelayMode)) {
                    if (hbAuthedPub.isNullOrEmpty()) break
                    try {
                        val rt = JSONObject(String(payload, Charsets.UTF_8))
                        val rawTo = rt.optString("to", "").lowercase()
                        var targetPub = ""
                        var targetSock: Socket? = null
                        synchronized(homeBridgeLock) {
                            targetPub = if (rawTo.length == 64) rawTo else (homeBridgeTagToPub[rawTo] ?: "")
                            if (targetPub.isNotEmpty()) targetSock = homeBridgeByPub[targetPub]
                        }
                        val me = store.me
                        if (me != null && (targetPub == Pc3Engine.toHex(me.pubKey) || rawTo == getMyBridgeTag())) {
                            val fromPub = rt.optString("from", "")
                            val innerFk = rt.optInt("fk", 0).toByte()
                            val innerBytes = Base64.decode(rt.optString("b64", ""), Base64.DEFAULT)
                            handleExternalFrame("bridge", null, fromPub, innerFk, innerBytes)
                            writeFrame(sock, FRAME_BRIDGE_ACK, JSONObject().put("ok", true).put("online", true).toString().toByteArray(Charsets.UTF_8))
                        } else if (targetSock != null && !targetSock!!.isClosed && targetSock!!.isConnected) {
                            writeFrame(targetSock!!, FRAME_BRIDGE_ROUTE, payload)
                            writeFrame(sock, FRAME_BRIDGE_ACK, JSONObject().put("ok", true).put("online", true).toString().toByteArray(Charsets.UTF_8))
                        } else if (targetPub.isNotEmpty()) {
                            synchronized(homeBridgeLock) {
                                val q = homeBridgeMailbox.getOrPut(targetPub) { ArrayList() }
                                if (q.size >= 200) q.removeAt(0)
                                q.add(rt)
                            }
                            writeFrame(sock, FRAME_BRIDGE_ACK, JSONObject().put("ok", true).put("online", false).toString().toByteArray(Charsets.UTF_8))
                        }
                    } catch (_: Exception) {}
                    continue
                }

                if (kind == FRAME_BLIND_DROP) {
                    handleExternalFrame("tcp", null, "", kind, payload)
                    continue
                }

                if (kind == FRAME_AUTO_HANDSHAKE) {
                    val me = store.me ?: continue
                    try {
                        var rawHs = String(payload, Charsets.UTF_8)
                        var otConsumed = false
                        if (rawHs.startsWith("OT:")) {
                            val nl = rawHs.indexOf('\n')
                            if (nl > 3) {
                                val tok = rawHs.substring(3, nl).trim()
                                rawHs = rawHs.substring(nl + 1)
                                if (!store.consumeOneTimeToken(tok)) { sock.close(); break }
                                otConsumed = true
                            }
                        }
                        val peerCard = Pc3Engine.importContactCard(rawHs)
                        val existed = store.findContact(Pc3Engine.toHex(peerCard.pubKey)) != null
                        if (!existed && !otConsumed) { sock.close(); break }
                        sock.soTimeout = 0
                        if (remoteIp.isNotEmpty()) {
                            val epStr = if (remoteIp.contains(":")) "[$remoteIp]" else remoteIp
                            if (!peerCard.endpoints.contains(epStr)) peerCard.endpoints.add(0, epStr)
                        }
                        val c = store.upsertContact(peerCard.pubKey, peerCard.displayName, peerCard.port, peerCard.endpoints)
                        peerId = c.id
                        if (!handshakeDone) {
                            handshakeDone = true
                            val myCard = Pc3Engine.exportContactCard(me, listenPort, buildMyEndpoints())
                            writeFrame(sock, FRAME_AUTO_HANDSHAKE, myCard.toByteArray(Charsets.UTF_8))
                        }
                        registerSocket(c.id, sock)
                        if (!existed) onContactAdded?.invoke(c)
                        onPeerStatusChanged?.invoke(c.id)
                        sendPqSyncAsync(peerCard.pubKey, false)
                    } catch (_: Exception) {}
                    continue
                }

                if (kind == FRAME_CALL_AUDIO) {
                    handleExternalFrame("tcp", null, "", kind, payload)
                    continue
                }

                val me = store.me ?: continue
                val wireText = String(payload, Charsets.UTF_8)
                val opened = Pc4Engine.openFromWireSmart(me, wireText) { pid -> store.getOrCreatePc4State(pid) }
                if (opened.isReplay) continue
                if (opened.needPqSync) {
                    if (opened.senderPub.size == 32) sendPqSyncAsync(opened.senderPub, false)
                    continue
                }
                if (!opened.ok) continue
                if (!opened.usedPc4 && isPc3Replay(wireText)) continue
                val sid = Pc3Engine.toHex(opened.senderPub)
                // Anti-downgrade: once peer has confirmed PC4 (Post-Quantum), reject legacy PC3 packets!
                val stCheckTcp = store.findContact(sid)
                if (!opened.usedPc4 && stCheckTcp != null && stCheckTcp.pc4.peerConfirmedPc4) {
                    val ptPeek = String(opened.plaintext, Charsets.UTF_8)
                    if (!ptPeek.contains("\"t\":\"pq_sync\"")) continue
                }
                if (opened.usedPc4) store.save()
                if (peerId == null) {
                    peerId = sid
                    registerSocket(sid, sock)
                }
                processDecrypted(sid, opened.senderPub, remoteIp, wireText, String(opened.plaintext, Charsets.UTF_8), false)
            }
        } catch (_: Exception) {
        } finally {
            peerId?.let { id ->
                if (peers[id] === sock) peers.remove(id)
                onPeerStatusChanged?.invoke(id)
            }
            writeLocks.remove(sock)
            try { sock.close() } catch (_: Exception) {}
        }
    }

    private fun registerSocket(peerId: String, sock: Socket) {
        val old = peers.put(peerId, sock)
        if (old != null && old !== sock) try { old.close() } catch (_: Exception) {}
        onPeerStatusChanged?.invoke(peerId)
        Thread({
            deliverBlindDropsToConnectedPeer(peerId, sock)
            flushPendingOutbox(peerId)
            sendSyncHaveAsync(peerId)
        }, "obs-flush").apply { isDaemon = true; start() }
    }

    private fun sendSyncHaveAsync(peerId: String, force: Boolean = false) {
        val me = store.me ?: return
        val c = store.findContact(peerId) ?: return
        if (c.isSelf) return
        val now = System.currentTimeMillis()
        val prev = lastSyncSentMs[peerId] ?: 0L
        if (!force && now - prev < 15000L) return
        lastSyncSentMs[peerId] = now
        Thread({
            try {
                val ids = store.getRecentMessageIds(peerId, 80)
                val arr = org.json.JSONArray()
                ids.forEach { arr.put(it) }
                val obj = JSONObject().put("t", "sync_have").put("ids", arr).put("pqek", getMyPqEkB64())
                val wire = sealSmart(Pc3Engine.fromHex(c.pubHex), 1, obj.toString().toByteArray(Charsets.UTF_8), false)
                deliverFrameMultiPath(c, FRAME_PERSIAN, wire.toByteArray(Charsets.UTF_8))
            } catch (_: Exception) {}
        }, "obs-sync").apply { isDaemon = true; start() }
    }

    private fun touchPeerOnline(peerId: String) {
        peerExplicitOffline.remove(peerId)
        peerOnlineUntilMs[peerId] = System.currentTimeMillis() + 22_000L
        store.updateContactLastSeen(peerId, System.currentTimeMillis() / 1000L)
    }

    private fun processDecrypted(peerId: String, senderPub: ByteArray, remoteIp: String, wireText: String, jsonStr: String, viaRelay: Boolean) {
        val obj = JSONObject(jsonStr)
        val t = obj.optString("t")
        if (t != "presence" && t != "ack") touchPeerOnline(peerId)
        when (t) {
            "presence" -> {
                val st = obj.optString("st", "online")
                val ts = obj.optLong("ts", System.currentTimeMillis() / 1000L)
                if (st == "offline") {
                    peerOnlineUntilMs.remove(peerId)
                    peerExplicitOffline.add(peerId)
                    store.updateContactLastSeen(peerId, ts)
                } else {
                    peerExplicitOffline.remove(peerId)
                    peerOnlineUntilMs[peerId] = System.currentTimeMillis() + 22_000L
                    store.updateContactLastSeen(peerId, ts)
                }
                onPeerStatusChanged?.invoke(peerId)
            }
            "read" -> {
                var changed = false
                obj.optJSONArray("ids")?.let { arr ->
                    for (i in 0 until arr.length()) {
                        val id = arr.optString(i, "")
                        if (id.isNotEmpty()) {
                            store.markRead(id)
                            changed = true
                        }
                    }
                }
                if (obj.optBoolean("all", false)) {
                    store.markAllSentReadForPeer(peerId)
                    changed = true
                }
                if (changed) onMessageUpdated?.invoke(peerId)
            }
            "typing" -> {
                peerTypingUntilMs[peerId] = System.currentTimeMillis() + 4500L
                onPeerStatusChanged?.invoke(peerId)
            }
            "react" -> {
                val mid = obj.optString("id", "")
                if (mid.isNotEmpty()) {
                    store.setMessageReaction(mid, obj.optString("em", ""))
                    onMessageUpdated?.invoke(peerId)
                }
            }
            "edit" -> {
                val mid = obj.optString("id", "")
                if (mid.isNotEmpty()) {
                    store.editMessageBody(mid, obj.optString("body", ""))
                    onMessageUpdated?.invoke(peerId)
                }
            }
            "del" -> {
                val mid = obj.optString("id", "")
                if (mid.isNotEmpty()) {
                    store.markMessageDeletedForEveryone(mid)
                    onMessageUpdated?.invoke(peerId)
                }
            }
            "profile" -> {
                val pName = obj.optString("name", "")
                val pBio = if (obj.has("bio")) obj.optString("bio", "") else null
                val pAv = obj.optString("avatar", "").ifEmpty { null }
                store.updateContactProfile(peerId, pName, pBio, pAv)
                onPeerStatusChanged?.invoke(peerId)
            }
            "pq_sync" -> {
                val c = store.findContact(peerId) ?: store.upsertContact(senderPub, "", 48291, emptyList())
                tryApplyPeerPqEk(c, obj)
                if (!obj.optBoolean("reply", false)) sendPqSyncAsync(senderPub, true)
                onPeerStatusChanged?.invoke(peerId)
            }
            "hello" -> {
                val eps = if (remoteIp.isNotEmpty()) listOf(if (remoteIp.contains(":")) "[$remoteIp]" else remoteIp) else emptyList()
                val c = store.upsertContact(senderPub, obj.optString("name", ""), obj.optInt("port", 48291), eps)
                val hadPq = c.pc4.hasPeerPqEk
                tryApplyPeerPqEk(c, obj)
                if (!hadPq && c.pc4.hasPeerPqEk) sendPqSyncAsync(senderPub, true)
                onPeerStatusChanged?.invoke(peerId)
            }
            "hs" -> {
                val ot = obj.optString("ot", "")
                val isReply = obj.optBoolean("reply", false)
                if (!isReply && ot.isNotEmpty() && !store.consumeOneTimeToken(ot)) return
                val hName = obj.optString("name", "")
                val hPort = obj.optInt("port", 48291)
                val hEps = ArrayList<String>()
                obj.optString("eps", "").split(',').map { it.trim() }.filter { it.isNotEmpty() }.forEach { hEps.add(it) }
                if (remoteIp.isNotEmpty()) {
                    val epStr = if (remoteIp.contains(":")) "[$remoteIp]" else remoteIp
                    if (!hEps.contains(epStr)) hEps.add(0, epStr)
                }
                val existed = store.findContact(peerId) != null
                val c = store.upsertContact(senderPub, hName, hPort, hEps)
                tryApplyPeerPqEk(c, obj)
                var wasWaiting = false
                synchronized(hsWaitLock) {
                    hsWaitLatch?.let { hsWaitResult = c; it.countDown(); wasWaiting = true }
                }
                val me = store.me
                if (!isReply && !wasWaiting && me != null) {
                    val repJson = JSONObject()
                        .put("t", "hs").put("name", me.displayName).put("port", listenPort)
                        .put("eps", buildMyEndpoints().joinToString(",")).put("ot", "")
                        .put("pqek", getMyPqEkB64()).put("reply", true).toString()
                    val repWire = sealSmart(senderPub, 5, repJson.toByteArray(Charsets.UTF_8), true)
                    Thread({ deliverFrameMultiPath(c, FRAME_PERSIAN, repWire.toByteArray(Charsets.UTF_8)) }, "obs-hs-rep").apply { isDaemon = true; start() }
                }
                if (!existed) onContactAdded?.invoke(c)
                onPeerStatusChanged?.invoke(c.id)
                sendSyncHaveAsync(c.id, true)
            }
            "sync_have" -> {
                val remoteIds = HashSet<String>()
                obj.optJSONArray("ids")?.let { arr ->
                    for (i in 0 until arr.length()) {
                        val s = arr.optString(i, "")
                        if (s.isNotEmpty()) remoteIds.add(s)
                    }
                }
                val c = store.findContact(peerId)
                if (c != null && !c.isSelf) {
                    tryApplyPeerPqEk(c, obj)
                    val missing = store.getSentMessagesMissingFrom(peerId, remoteIds, 30)
                    val me = store.me
                    if (missing.isNotEmpty() && me != null) {
                        val pPub = Pc3Engine.fromHex(c.pubHex)
                        Thread({
                            for (m in missing) {
                                val w = if (m.kind == "text") {
                                    val pObj = JSONObject().put("t", "msg").put("id", m.id).put("name", me.displayName)
                                        .put("port", listenPort).put("body", m.body).put("ts", m.timestamp)
                                    sealSmart(pPub, 2, pObj.toString().toByteArray(Charsets.UTF_8), false)
                                } else m.wireText
                                deliverFrameMultiPath(c, FRAME_PERSIAN, w.toByteArray(Charsets.UTF_8), m.id)
                            }
                        }, "obs-sync-tx").apply { isDaemon = true; start() }
                    }
                    sendSyncHaveAsync(peerId)
                }
            }
            "ack" -> {
                val ackId = obj.optString("id", "")
                if (ackId.isNotEmpty()) {
                    ackWaiters[ackId]?.countDown()
                    store.markAcked(ackId)
                    onMessageUpdated?.invoke(peerId)
                }
            }
            "msg" -> {
                val eps = if (remoteIp.isNotEmpty()) listOf(if (remoteIp.contains(":")) "[$remoteIp]" else remoteIp) else emptyList()
                val existed = store.findContact(peerId) != null
                val c = store.upsertContact(senderPub, obj.optString("name", ""), obj.optInt("port", 48291), eps)
                tryApplyPeerPqEk(c, obj)
                peerTypingUntilMs.remove(peerId)
                if (viaRelay) tcpFailUntilMs[peerId] = System.currentTimeMillis() + 30000L
                val m = MessageRecord(
                    id = obj.optString("id", UUID.randomUUID().toString()),
                    peerId = peerId, fromMe = false, kind = "text",
                    body = obj.optString("body", ""),
                    replyToId = obj.optString("rid", ""),
                    replyToSender = obj.optString("rsnd", ""),
                    replyToBody = obj.optString("rbdy", ""),
                    wireText = wireText,
                    timestamp = obj.optLong("ts", System.currentTimeMillis() / 1000L), delivered = true
                )
                val isNew = store.addMessage(m)
                if (!existed) onContactAdded?.invoke(c)
                sendDeliveryAckAsync(peerId, senderPub, m.id, viaRelay)
                if (isNew) {
                    if (activeChatPeerId == peerId && !backgroundMode) {
                        store.markRead(m.id)
                        store.findContact(peerId)?.let { if (it.unread > 0) { it.unread = 0; store.save() } }
                        sendReadReceiptAsync(peerId, true, listOf(m.id))
                    } else {
                        store.incrementUnread(peerId)
                    }
                    onMessageReceived?.invoke(m)
                }
                sendSyncHaveAsync(peerId, !existed)
            }
            "file" -> {
                val eps = if (remoteIp.isNotEmpty()) listOf(if (remoteIp.contains(":")) "[$remoteIp]" else remoteIp) else emptyList()
                store.upsertContact(senderPub, obj.optString("name", ""), obj.optInt("port", 48291), eps)
                val fname = obj.optString("fname", "file.bin")
                val bytes = Base64.decode(obj.optString("data", ""), Base64.DEFAULT)
                val saved = store.saveMediaFile(fname, bytes)
                val m = MessageRecord(
                    id = obj.optString("id", UUID.randomUUID().toString()),
                    peerId = peerId, fromMe = false, kind = obj.optString("kind", "file"),
                    body = obj.optString("body", ""), fileName = fname,
                    mime = obj.optString("mime", "application/octet-stream"),
                    localPath = saved, fileSize = bytes.size.toLong(),
                    durationSec = obj.optInt("dur", 0),
                    replyToId = obj.optString("rid", ""), replyToSender = obj.optString("rsnd", ""), replyToBody = obj.optString("rbdy", ""),
                    wireText = wireText,
                    timestamp = obj.optLong("ts", System.currentTimeMillis() / 1000L), delivered = true
                )
                val isNew = store.addMessage(m)
                sendDeliveryAckAsync(peerId, senderPub, m.id, viaRelay)
                if (isNew) {
                    if (activeChatPeerId == peerId && !backgroundMode) {
                        store.markRead(m.id)
                        store.findContact(peerId)?.let { if (it.unread > 0) { it.unread = 0; store.save() } }
                        sendReadReceiptAsync(peerId, true, listOf(m.id))
                    } else {
                        store.incrementUnread(peerId)
                    }
                    onMessageReceived?.invoke(m)
                }
            }
            "intro" -> {
                val fpub = obj.optString("fpub", "")
                val fname = obj.optString("fname", "مخاطب")
                val fport = obj.optInt("fport", 48291)
                val feps = obj.optString("feps", "")
                val m = MessageRecord(
                    id = obj.optString("id", UUID.randomUUID().toString()),
                    peerId = peerId, fromMe = false, kind = "intro",
                    body = "معرفی مخاطب: $fname",
                    introPubHex = fpub, introName = fname, introPort = fport, introEndpoints = feps,
                    wireText = wireText,
                    timestamp = obj.optLong("ts", System.currentTimeMillis() / 1000L), delivered = true
                )
                val isNew = store.addMessage(m)
                sendDeliveryAckAsync(peerId, senderPub, m.id, viaRelay)
                if (isNew) {
                    if (activeChatPeerId == peerId && !backgroundMode) {
                        store.markRead(m.id)
                        store.findContact(peerId)?.let { if (it.unread > 0) { it.unread = 0; store.save() } }
                        sendReadReceiptAsync(peerId, true, listOf(m.id))
                    } else {
                        store.incrementUnread(peerId)
                    }
                    onMessageReceived?.invoke(m)
                }
            }
            "call" -> {
                val c = store.findContact(peerId)
                val nm = obj.optString("name", "").ifEmpty { c?.name ?: "مخاطب" }
                onCallSignal?.invoke(CallSignal(peerId, nm, obj.optString("callId", ""), obj.optString("act", "")))
            }
        }
    }

    private fun ensureConnected(contact: ContactRecord): Socket? {
        peers[contact.id]?.let { if (it.isConnected && !it.isClosed) return it }
        val candidates = ArrayList<String>()
        nearby[contact.id]?.let { candidates.add("${it.ip}:${it.port}") }
        for (ep in contact.endpoints) if (!candidates.contains(ep)) candidates.add(ep)
        val winner = dialParallel(candidates, if (contact.port > 0) contact.port else 48291, 1500) ?: return null
        registerSocket(contact.id, winner)
        Thread({ handleClient(winner, contact.id, true) }, "obs-rx").apply { isDaemon = true; start() }
        store.me?.let { me ->
            try {
                val hello = JSONObject().put("t", "hello").put("name", me.displayName).put("port", listenPort).put("pqek", getMyPqEkB64())
                val wire = sealSmart(Pc3Engine.fromHex(contact.pubHex), 1, hello.toString().toByteArray(Charsets.UTF_8), false)
                writeFrame(winner, FRAME_PERSIAN, wire.toByteArray(Charsets.UTF_8))
            } catch (_: Exception) {}
        }
        return winner
    }

    private fun dialParallel(endpoints: List<String>, defaultPort: Int, timeoutMs: Int): Socket? {
        if (endpoints.isEmpty()) return null
        var winner: Socket? = null
        val gate = Any()
        val latch = CountDownLatch(1)
        val rem = AtomicInteger(endpoints.size)
        for (raw in endpoints) {
            Thread {
                var s: Socket? = null
                try {
                    val (host, port) = parseHostPort(raw, defaultPort)
                    s = Socket().apply { tcpNoDelay = true }
                    s.connect(InetSocketAddress(host, port), timeoutMs)
                } catch (_: Exception) {
                    try { s?.close() } catch (_: Exception) {}
                    s = null
                }
                synchronized(gate) {
                    if (s != null) {
                        if (winner == null) { winner = s; latch.countDown() }
                        else try { s.close() } catch (_: Exception) {}
                    }
                    if (rem.decrementAndGet() <= 0) latch.countDown()
                }
            }.apply { isDaemon = true; start() }
        }
        latch.await((timeoutMs + 200).toLong(), TimeUnit.MILLISECONDS)
        return winner
    }

    private fun parseHostPort(raw: String, defPort: Int): Pair<String, Int> {
        val t = raw.trim()
        if (t.startsWith("[")) {
            val end = t.indexOf(']')
            if (end > 1) {
                val host = t.substring(1, end)
                val port = if (end + 2 < t.length && t[end + 1] == ':') t.substring(end + 2).toIntOrNull() ?: defPort else defPort
                return Pair(host, port)
            }
        }
        val colon = t.lastIndexOf(':')
        if (colon > 0 && t.indexOf(':') == colon) {
            val p = t.substring(colon + 1).toIntOrNull()
            if (p != null) return Pair(t.substring(0, colon), p)
        }
        return Pair(t, defPort)
    }

    private fun sendDeliveryAckAsync(peerId: String, peerPub: ByteArray, msgId: String, viaRelay: Boolean) {
        if (store.me == null || msgId.isEmpty()) return
        Thread({
            try {
                val ack = JSONObject().put("t", "ack").put("id", msgId)
                val wireStr = sealSmart(peerPub, 1, ack.toString().toByteArray(Charsets.UTF_8), false)
                val wire = wireStr.toByteArray(Charsets.UTF_8)
                if (!viaRelay) {
                    val sock = peers[peerId]?.takeIf { it.isConnected && !it.isClosed }
                    if (sock != null) {
                        try { writeFrame(sock, FRAME_PERSIAN, wire); return@Thread } catch (_: Exception) {}
                    }
                    udpPeers[peerId]?.let { ep -> if (dht.sendReliableFrame(ep, FRAME_PERSIAN, wire, 1200)) return@Thread }
                    if (isBridgeConnected && sendViaBridge(peerId, FRAME_PERSIAN, wire)) return@Thread
                }
                if (store.prefs.blindRelaysEnabled && relay.connectedCount > 0) {
                    relay.publishBlindContent(peerPub, wireStr, 2500)
                }
            } catch (_: Exception) {}
        }, "obs-ack").apply { isDaemon = true; start() }
    }

    fun sendTypingPulse(contact: ContactRecord) {
        if (store.me == null || contact.isSelf) return
        val now = System.currentTimeMillis()
        val prev = lastTypingSentMs[contact.id] ?: 0L
        if (now - prev < 3000L) return
        lastTypingSentMs[contact.id] = now
        val peerPub = Pc3Engine.fromHex(contact.pubHex)
        Thread({
            try {
                val wire = sealSmart(peerPub, 1, JSONObject().put("t", "typing").toString().toByteArray(Charsets.UTF_8), false)
                val bytes = wire.toByteArray(Charsets.UTF_8)
                peers[contact.id]?.takeIf { it.isConnected && !it.isClosed }?.let { sock ->
                    try { writeFrame(sock, FRAME_PERSIAN, bytes); return@Thread } catch (_: Exception) {}
                }
                if (isBridgeConnected && sendViaBridge(contact.id, FRAME_PERSIAN, bytes)) return@Thread
                if (store.prefs.blindRelaysEnabled && relay.connectedCount > 0) relay.publishBlindContent(peerPub, wire, 1800)
            } catch (_: Exception) {}
        }, "obs-typ").apply { isDaemon = true; start() }
    }

    fun sendReaction(contact: ContactRecord, msgId: String, emoji: String) {
        if (store.me == null || msgId.isEmpty()) return
        store.setMessageReaction(msgId, emoji)
        onMessageUpdated?.invoke(contact.id)
        if (contact.isSelf) return
        val peerPub = Pc3Engine.fromHex(contact.pubHex)
        Thread({
            try {
                val wire = sealSmart(peerPub, 1, JSONObject().put("t", "react").put("id", msgId).put("em", emoji).toString().toByteArray(Charsets.UTF_8), false)
                deliverFrameMultiPath(contact, FRAME_PERSIAN, wire.toByteArray(Charsets.UTF_8))
            } catch (_: Exception) {}
        }, "obs-react").apply { isDaemon = true; start() }
    }

    fun editSentMessage(contact: ContactRecord, msgId: String, newBody: String) {
        if (store.me == null || msgId.isEmpty() || newBody.isBlank()) return
        val clean = newBody.trim()
        store.editMessageBody(msgId, clean)
        onMessageUpdated?.invoke(contact.id)
        if (contact.isSelf) return
        val peerPub = Pc3Engine.fromHex(contact.pubHex)
        Thread({
            try {
                val wire = sealSmart(peerPub, 1, JSONObject().put("t", "edit").put("id", msgId).put("body", clean).toString().toByteArray(Charsets.UTF_8), false)
                deliverFrameMultiPath(contact, FRAME_PERSIAN, wire.toByteArray(Charsets.UTF_8))
            } catch (_: Exception) {}
        }, "obs-edit").apply { isDaemon = true; start() }
    }

    fun deleteMessageForEveryone(contact: ContactRecord, msgId: String) {
        if (store.me == null || msgId.isEmpty()) return
        store.markMessageDeletedForEveryone(msgId)
        onMessageUpdated?.invoke(contact.id)
        if (contact.isSelf) return
        val peerPub = Pc3Engine.fromHex(contact.pubHex)
        Thread({
            try {
                val wire = sealSmart(peerPub, 1, JSONObject().put("t", "del").put("id", msgId).toString().toByteArray(Charsets.UTF_8), false)
                deliverFrameMultiPath(contact, FRAME_PERSIAN, wire.toByteArray(Charsets.UTF_8))
            } catch (_: Exception) {}
        }, "obs-del").apply { isDaemon = true; start() }
    }

    /** Instant 0ms optimistic send: renders message immediately and delivers asynchronously with PC4 Post-Quantum encryption! */
    fun sendTextFast(contact: ContactRecord, text: String, replyTo: MessageRecord? = null): MessageRecord? {
        if (contact.keyChangedWarning) return null
        val me = store.me!!
        val id = UUID.randomUUID().toString()
        val ts = System.currentTimeMillis() / 1000L
        val payload = JSONObject().put("t", "msg").put("id", id).put("name", me.displayName)
            .put("port", listenPort).put("body", text).put("ts", ts)
        var rId = ""; var rSnd = ""; var rBody = ""
        if (replyTo != null) {
            rId = replyTo.id
            rSnd = if (replyTo.fromMe) me.displayName else contact.name
            rBody = replyTo.body.ifBlank {
                when (replyTo.kind) {
                    "image" -> "📷 تصویر"
                    "voice" -> "🎤 پیام صوتی"
                    else -> replyTo.fileName
                }
            }.take(120)
            payload.put("rid", rId).put("rsnd", rSnd).put("rbdy", rBody)
        }
        if (!contact.pc4.isPostQuantumActive) payload.put("pqek", getMyPqEkB64())
        val wire = sealSmart(Pc3Engine.fromHex(contact.pubHex), 2, payload.toString().toByteArray(Charsets.UTF_8), false)
        val rec = MessageRecord(
            id = id, peerId = contact.id, fromMe = true, kind = "text", body = text,
            replyToId = rId, replyToSender = rSnd, replyToBody = rBody,
            wireText = wire, timestamp = ts, delivered = contact.isSelf
        )
        store.addMessage(rec)
        if (!contact.isSelf) {
            val wireBytes = wire.toByteArray(Charsets.UTF_8)
            Thread({
                if (canceledMsgIds.containsKey(id)) return@Thread
                val ok = deliverFrameMultiPath(contact, FRAME_PERSIAN, wireBytes, id)
                if (canceledMsgIds.containsKey(id)) return@Thread
                if (ok) store.markDelivered(id)
                else relayToOnlineFriendsMesh(contact, id, wire)
                onMessageUpdated?.invoke(contact.id)
            }, "obs-send").apply { isDaemon = true; start() }
        }
        return rec
    }

    fun sendText(contact: ContactRecord, text: String): MessageRecord? {
        if (contact.keyChangedWarning) return null
        val me = store.me!!
        val id = UUID.randomUUID().toString()
        val ts = System.currentTimeMillis() / 1000L
        val payload = JSONObject().put("t", "msg").put("id", id).put("name", me.displayName)
            .put("port", listenPort).put("body", text).put("ts", ts)
        if (!contact.pc4.isPostQuantumActive) payload.put("pqek", getMyPqEkB64())
        val wire = sealSmart(Pc3Engine.fromHex(contact.pubHex), 2, payload.toString().toByteArray(Charsets.UTF_8), false)
        val delivered = if (contact.isSelf) true else deliverFrameMultiPath(contact, FRAME_PERSIAN, wire.toByteArray(Charsets.UTF_8), id)
        val rec = MessageRecord(id = id, peerId = contact.id, fromMe = true, kind = "text", body = text, wireText = wire, timestamp = ts, delivered = delivered)
        store.addMessage(rec)
        if (!delivered && !contact.isSelf) relayToOnlineFriendsMesh(contact, id, wire)
        return rec
    }

    fun sendBytesAsFileFast(contact: ContactRecord, fileName: String, mime: String, kind: String, bytes: ByteArray, caption: String = "", durSec: Int = 0, replyTo: MessageRecord? = null): MessageRecord? {
        if (contact.keyChangedWarning) return null
        val me = store.me!!
        val id = UUID.randomUUID().toString()
        val ts = System.currentTimeMillis() / 1000L
        val saved = store.saveMediaFile(fileName, bytes)
        val payload = JSONObject().put("t", "file").put("id", id).put("name", me.displayName)
            .put("port", listenPort).put("fname", fileName).put("mime", mime).put("kind", kind)
            .put("body", caption).put("dur", durSec)
            .put("data", Base64.encodeToString(bytes, Base64.NO_WRAP)).put("ts", ts)
        var rId = ""; var rSnd = ""; var rBody = ""
        if (replyTo != null) {
            rId = replyTo.id
            rSnd = if (replyTo.fromMe) me.displayName else contact.name
            rBody = replyTo.body.ifBlank {
                when (replyTo.kind) {
                    "image" -> "📷 تصویر"
                    "voice" -> "🎤 پیام صوتی"
                    else -> replyTo.fileName
                }
            }.take(120)
            payload.put("rid", rId).put("rsnd", rSnd).put("rbdy", rBody)
        }
        val wire = sealSmart(Pc3Engine.fromHex(contact.pubHex), 3, payload.toString().toByteArray(Charsets.UTF_8), false)
        val rec = MessageRecord(
            id = id, peerId = contact.id, fromMe = true, kind = kind, body = caption,
            fileName = fileName, mime = mime, localPath = saved, fileSize = bytes.size.toLong(),
            durationSec = durSec, replyToId = rId, replyToSender = rSnd, replyToBody = rBody,
            wireText = wire, timestamp = ts, delivered = contact.isSelf
        )
        store.addMessage(rec)
        onMessageUpdated?.invoke(contact.id)
        if (!contact.isSelf) {
            val wireBytes = wire.toByteArray(Charsets.UTF_8)
            Thread({
                if (canceledMsgIds.containsKey(id)) return@Thread
                val ok = deliverFrameMultiPath(contact, FRAME_PERSIAN, wireBytes, id)
                if (canceledMsgIds.containsKey(id)) return@Thread
                if (ok) store.markDelivered(id)
                else relayToOnlineFriendsMesh(contact, id, wire)
                onMessageUpdated?.invoke(contact.id)
            }, "obs-file-tx").apply { isDaemon = true; start() }
        }
        return rec
    }

    fun sendBytesAsFile(contact: ContactRecord, fileName: String, mime: String, kind: String, bytes: ByteArray, caption: String = "", durSec: Int = 0): MessageRecord? {
        return sendBytesAsFileFast(contact, fileName, mime, kind, bytes, caption, durSec)
    }

    fun introduceContact(recipient: ContactRecord, friend: ContactRecord): MessageRecord {
        val me = store.me!!
        val id = UUID.randomUUID().toString()
        val ts = System.currentTimeMillis() / 1000L
        val feps = friend.endpoints.joinToString(",")
        val payload = JSONObject()
            .put("t", "intro").put("id", id).put("name", me.displayName).put("port", listenPort)
            .put("fpub", friend.pubHex).put("fname", friend.name).put("fport", friend.port).put("feps", feps)
            .put("ts", ts)
        val wire = sealSmart(Pc3Engine.fromHex(recipient.pubHex), 2, payload.toString().toByteArray(Charsets.UTF_8), false)
        val delivered = if (recipient.isSelf) true else deliverFrameMultiPath(recipient, FRAME_PERSIAN, wire.toByteArray(Charsets.UTF_8), id)
        val rec = MessageRecord(
            id = id, peerId = recipient.id, fromMe = true, kind = "intro",
            body = "معرفی مخاطب: ${friend.name}",
            introPubHex = friend.pubHex, introName = friend.name, introPort = friend.port, introEndpoints = feps,
            wireText = wire, timestamp = ts, delivered = delivered
        )
        store.addMessage(rec)
        if (!delivered && !recipient.isSelf) relayToOnlineFriendsMesh(recipient, id, wire)
        return rec
    }

    fun sendCallSignal(contact: ContactRecord, action: String, callId: String): Boolean {
        if (contact.keyChangedWarning) return false
        val me = store.me ?: return false
        if (contact.isSelf) return false
        val peerPub = Pc3Engine.fromHex(contact.pubHex)
        val payload = JSONObject().put("t", "call").put("act", action).put("callId", callId).put("name", me.displayName)
        val wire = sealSmart(peerPub, 4, payload.toString().toByteArray(Charsets.UTF_8), false)
        val wireBytes = wire.toByteArray(Charsets.UTF_8)
        if (action == "end" || action == "reject") {
            val sock = peers[contact.id]?.takeIf { it.isConnected && !it.isClosed }
            if (sock != null) {
                return try { writeFrame(sock, FRAME_PERSIAN, wireBytes); true } catch (_: Exception) { false }
            }
            if (isBridgeConnected) return sendViaBridge(contact.id, FRAME_PERSIAN, wireBytes)
            if (store.prefs.blindRelaysEnabled && relay.connectedCount > 0) return relay.publishBlindContent(peerPub, wire, 2500)
            return false
        }
        return deliverFrameMultiPath(contact, FRAME_PERSIAN, wireBytes)
    }

    private fun writeFrame(sock: Socket, kind: Byte, payload: ByteArray) {
        val lock = writeLocks.computeIfAbsent(sock) { Any() }
        synchronized(lock) {
            val dout = DataOutputStream(sock.getOutputStream())
            dout.writeInt(1 + payload.size)
            dout.writeByte(kind.toInt())
            dout.write(payload)
            dout.flush()
        }
    }

    private fun discoveryListenLoop() {
        try {
            val ds = DatagramSocket(null).apply {
                reuseAddress = true
                broadcast = true
                bind(InetSocketAddress(DISCOVERY_PORT))
            }
            discSock = ds
            val buf = ByteArray(4096)
            while (running.get()) {
                val pkt = DatagramPacket(buf, buf.size)
                ds.receive(pkt)
                val me = store.me ?: continue
                try {
                    val text = String(pkt.data, 0, pkt.length, Charsets.UTF_8).trim()
                    var hex = ""
                    var name = ""
                    var port = 48291
                    if (text.startsWith("{")) {
                        val o = JSONObject(text)
                        hex = o.optString("pub", "")
                        if (o.optInt("bye", 0) == 1) {
                            val byeKey = hex.lowercase()
                            if (nearby.remove(byeKey) != null) onPeerStatusChanged?.invoke(byeKey)
                            continue
                        }
                        name = o.optString("name", "آبسیدین")
                        port = o.optInt("port", 48291)
                    } else {
                        val card = Pc3Engine.importContactCard(text)
                        hex = Pc3Engine.toHex(card.pubKey)
                        name = card.displayName
                        port = if (card.port > 0) card.port else 48291
                    }
                    if (hex.length != 64 || hex.equals(Pc3Engine.toHex(me.pubKey), ignoreCase = true)) continue
                    val dp = DiscoveredPeer(
                        hex.lowercase(),
                        name.ifBlank { "مخاطب ${hex.take(6)}" },
                        pkt.address.hostAddress ?: "",
                        if (port > 0) port else 48291,
                        System.currentTimeMillis() / 1000L
                    )
                    nearby[dp.pubHex] = dp
                    onPeerDiscovered?.invoke(dp)
                } catch (_: Exception) {}
            }
        } catch (_: Exception) {}
    }

    private fun discoveryBroadcastLoop() {
        var cacheTick = 0
        while (running.get()) {
            if (!backgroundMode) {
                sendDiscoveryBeaconOnce()
                if (++cacheTick % 45 == 0) saveDhtPeerCache()
            }
            val ticks = if (backgroundMode) 300 else 20
            for (i in 0 until ticks) {
                if (!running.get()) return
                try { Thread.sleep(100) } catch (_: Exception) { return }
            }
        }
    }

    fun stop() {
        broadcastPresence(false, 350L)
        sendDiscoveryBye()
        saveDhtPeerCache()
        running.set(false)
        dht.stop()
        relay.stop()
        try { serverSock?.close() } catch (_: Exception) {}
        try { discSock?.close() } catch (_: Exception) {}
        synchronized(bridgeLock) { try { bridgeSock?.close() } catch (_: Exception) {}; bridgeSock = null }
        for (s in peers.values) try { s.close() } catch (_: Exception) {}
        peers.clear()
    }
}
