package ir.sotto.messenger.net

import ir.sotto.messenger.crypto.AesGcm
import ir.sotto.messenger.crypto.Identity
import ir.sotto.messenger.crypto.Pc3Engine
import ir.sotto.messenger.crypto.XEd25519
import java.io.ByteArrayOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.security.MessageDigest
import java.util.Random
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * Obsidian 5.0 Survival P2P Engine (Kotlin — 100% wire-compatible with Windows DhtP2p.cs):
 * 1) Real Iterative Kademlia XOR-Closest DHT (Mainline BEP-5 + Self-Healing Domestic Obsidian DHT Responder)
 * 2) Automatic Live NAT-Type Detection (Cone vs Symmetric CGNAT via multi-node BEP-42 "ip")
 * 3) Simultaneous Bidirectional UDP Hole Punching + Birthday-Paradox Multi-Socket Punching
 * 4) Volunteer Blind Relay Swarm Discovery + Low-Latency UDP Voice (0x05) + Domestic Peer Gossip (0x06).
 */
class DhtP2p {
    companion object {
        private val OBSU_MAGIC = byteArrayOf('O'.code.toByte(), 'B'.code.toByte(), 'S'.code.toByte(), 'U'.code.toByte())
        private const val PKT_PUNCH: Byte = 0x01
        private const val PKT_PUNCH_ACK: Byte = 0x02
        private const val PKT_DATA_CHUNK: Byte = 0x03
        private const val PKT_DATA_ACK: Byte = 0x04
        private const val PKT_VOICE: Byte = 0x05
        private const val PKT_GOSSIP: Byte = 0x06
        private const val MAX_CHUNK_PAYLOAD = 1050

        val VOLUNTEER_RELAY_HASH: ByteArray = computeStaticHash("OBS-VOLUNTEER-RELAY-V1")

        private val BOOTSTRAP_HOSTS = arrayOf(
            "router.bittorrent.com" to 6881,
            "dht.transmissionbt.com" to 6881,
            "router.utorrent.com" to 6881,
            "dht.aelitis.com" to 6881
        )

        private val SPRAY_PORT_DELTAS = intArrayOf(
            0, 1, -1, 2, -2, 3, -3, 4, -4, 5, 6, 7, 8, 10, 12, 16, -6, -8
        )

        private fun computeStaticHash(label: String): ByteArray =
            MessageDigest.getInstance("SHA-1").digest(label.toByteArray(Charsets.US_ASCII))

        private const val POW_ZERO_BITS = 14
        private val TAG_POW = "SOTTO-DHT-POW-V1:".toByteArray(Charsets.US_ASCII)
        private val TAG_PRESENCE = "SOTTO-PRESENCE-V1:".toByteArray(Charsets.US_ASCII)

        fun verifyPowNodeId(id20: ByteArray?): Boolean {
            if (id20 == null || id20.size != 20) return false
            val h = AesGcm.sha256(TAG_POW, id20)
            val fullBytes = POW_ZERO_BITS / 8
            val remBits = POW_ZERO_BITS % 8
            for (i in 0 until fullBytes) if (h[i].toInt() != 0) return false
            if (remBits > 0 && ((h[fullBytes].toInt() and 0xFF) ushr (8 - remBits)) != 0) return false
            return true
        }

        fun generatePowNodeId(): ByteArray {
            val cand = AesGcm.randomBytes(20)
            for (attempt in 0 until 200000) {
                cand[16] = (attempt and 0xFF).toByte()
                cand[17] = ((attempt ushr 8) and 0xFF).toByte()
                cand[18] = ((attempt ushr 16) and 0xFF).toByte()
                if (verifyPowNodeId(cand)) return cand
            }
            return cand
        }

        fun buildSignedPresenceRecord(me: Identity, ip: String, port: Int, ttlSec: Int = 900): String {
            val exp = (System.currentTimeMillis() / 1000L) + ttlSec.coerceIn(60, 900)
            val pubHex = Pc3Engine.toHex(me.pubKey)
            val body = "$pubHex|$ip|$port|$exp"
            val sig = XEd25519.sign(me.privKey, AesGcm.sha256(TAG_PRESENCE, body.toByteArray(Charsets.UTF_8)))
            return "$body|${Pc3Engine.toHex(sig)}"
        }

        fun verifySignedPresenceRecord(record: String): Triple<String, String, Int>? {
            val parts = record.split('|')
            if (parts.size != 5) return null
            val port = parts[2].toIntOrNull() ?: return null
            val exp = parts[3].toLongOrNull() ?: return null
            val now = System.currentTimeMillis() / 1000L
            if (exp < now || exp > now + 1200L) return null
            val pub = Pc3Engine.fromHex(parts[0])
            val sig = Pc3Engine.fromHex(parts[4])
            if (pub.size != 32 || sig.size != 64) return null
            val body = "${parts[0]}|${parts[1]}|${parts[2]}|${parts[3]}"
            if (!XEd25519.verify(pub, AesGcm.sha256(TAG_PRESENCE, body.toByteArray(Charsets.UTF_8)), sig)) return null
            return Triple(parts[0], parts[1], port)
        }

        fun computePeerDhtHash(pubKey: ByteArray): ByteArray {
            val dayEpoch = System.currentTimeMillis() / 86400000L
            val md = MessageDigest.getInstance("SHA-1")
            md.update("SOTTO-DHT-V2:$dayEpoch:".toByteArray(Charsets.US_ASCII))
            md.update(pubKey)
            return md.digest()
        }

        fun computeKnockHash(peerHash20: ByteArray): ByteArray {
            val md = MessageDigest.getInstance("SHA-1")
            md.update("OBS-KNOCK-V1:".toByteArray(Charsets.US_ASCII))
            md.update(peerHash20)
            return md.digest()
        }

        private fun compareXorDistance(a: ByteArray?, b: ByteArray?, target: ByteArray): Int {
            if (a == null && b == null) return 0
            if (a == null) return 1
            if (b == null) return -1
            val len = minOf(20, a.size, b.size, target.size)
            for (i in 0 until len) {
                val da = (a[i].toInt() xor target[i].toInt()) and 0xFF
                val db = (b[i].toInt() xor target[i].toInt()) and 0xFF
                if (da != db) return if (da < db) -1 else 1
            }
            return 0
        }
    }

    private class DhtNodeInfo(var id20: ByteArray?, val ep: InetSocketAddress)
    private class PinnedTunnel(val socket: DatagramSocket, val remote: InetSocketAddress, @Volatile var lastActiveMs: Long)
    private class AnnounceJob(val hash20: ByteArray, val explicitPort: Int)
    private class SwarmEntry(val ep: InetSocketAddress, val expiresMs: Long)
    private class ReassemblyBuf(val frameKind: Byte, val total: Int) {
        val chunks = arrayOfNulls<ByteArray>(total)
        var received = 0
    }

    private var udp: DatagramSocket? = null
    private val running = AtomicBoolean(false)
    @Volatile var dhtEnabled: Boolean = true
    @Volatile var backgroundMode: Boolean = false
    @Volatile private var volunteerRelayEnabled: Boolean = false
    @Volatile private var volunteerTcpPort: Int = 0
    @Volatile private var knockBoostUntilMs: Long = 0L

    @Volatile var localUdpPort: Int = 0; private set
    @Volatile var externalIp: String = ""; private set
    @Volatile var externalPort: Int = 0; private set
    @Volatile var isSymmetricNat: Boolean = false; private set
    @Volatile var natTypeLabel: String = "در حال بررسی نوع NAT..."; private set
    @Volatile var punchesFired: Int = 0; private set

    private var nodeId = generatePowNodeId()
    @Volatile private var myHash20: ByteArray? = null
    @Volatile private var myKnockHash20: ByteArray? = null
    private val myTag8 = ByteArray(8)
    private val txSeq = AtomicInteger(0)
    private val msgSeq = AtomicInteger(0)

    private val dhtLock = Any()
    private val dhtNodes = LinkedHashMap<String, DhtNodeInfo>()
    private val sottoPeers = LinkedHashMap<String, InetSocketAddress>()
    private val foundPeers = HashMap<String, MutableList<InetSocketAddress>>()
    private val pendingAnnounces = HashMap<String, AnnounceJob>()
    private val pendingLookups = HashMap<String, ByteArray>()
    private val hostedSwarm = HashMap<String, MutableList<SwarmEntry>>()
    private val recentPunched = HashMap<String, Long>()
    private val extPortsByNode = HashMap<String, Int>()

    private val chunkAcks = ConcurrentHashMap<String, CountDownLatch>()
    private val rxBuffers = ConcurrentHashMap<String, ReassemblyBuf>()
    private val livePunchByIp = ConcurrentHashMap<String, InetSocketAddress>()
    private val pinnedTunnels = ConcurrentHashMap<String, PinnedTunnel>()

    val dhtNodeCount: Int get() = synchronized(dhtLock) { dhtNodes.size }
    val obsidianSwarmCount: Int get() = synchronized(dhtLock) { sottoPeers.size }

    var onFrameReceived: ((InetSocketAddress, Byte, ByteArray) -> Unit)? = null
    var onVoiceReceived: ((InetSocketAddress, ByteArray) -> Unit)? = null
    var onKnockDetected: ((InetSocketAddress) -> Unit)? = null

    private var myIdentity: Identity? = null
    private val foundPeerVotes = HashMap<String, HashMap<InetSocketAddress, HashSet<String>>>()

    fun setIdentity(me: Identity?) {
        myIdentity = me
        if (me != null) updateIdentity(me.pubKey)
    }

    fun start(preferredPort: Int, myPubKey: ByteArray?, enableDht: Boolean) {
        if (!running.compareAndSet(false, true)) return
        dhtEnabled = enableDht
        if (!verifyPowNodeId(nodeId)) nodeId = generatePowNodeId()
        if (myPubKey != null) updateIdentity(myPubKey)

        val s = try {
            if (preferredPort > 1024) DatagramSocket(preferredPort) else DatagramSocket()
        } catch (_: Exception) {
            DatagramSocket()
        }
        udp = s
        localUdpPort = s.localPort

        Thread({ recvLoop(s, false) }, "obs-udp-rx").apply { isDaemon = true; start() }
        Thread({ dhtMaintenanceLoop() }, "obs-dht").apply { isDaemon = true; start() }
        Thread({ knockWatchLoop() }, "obs-knock").apply { isDaemon = true; start() }
    }

    fun updateIdentity(myPubKey: ByteArray) {
        if (myPubKey.size == 32) {
            val h = computePeerDhtHash(myPubKey)
            myHash20 = h
            myKnockHash20 = computeKnockHash(h)
            System.arraycopy(myPubKey, 0, myTag8, 0, 8)
        }
    }

    fun setVolunteerRelay(enabled: Boolean, tcpListenPort: Int) {
        volunteerRelayEnabled = enabled
        volunteerTcpPort = tcpListenPort
        if (enabled && tcpListenPort > 0 && dhtEnabled && running.get()) {
            Thread({ announceHash(VOLUNTEER_RELAY_HASH, tcpListenPort) }, "obs-vol-ann").apply { isDaemon = true; start() }
        }
    }

    fun boostKnockWatch(durationSec: Int = 45) {
        val until = System.currentTimeMillis() + durationSec * 1000L
        if (until > knockBoostUntilMs) knockBoostUntilMs = until
    }

    fun seedKnownPeers(ipPorts: List<String>) {
        for (raw in ipPorts) {
            try {
                val s = raw.trim()
                val col = s.lastIndexOf(':')
                if (col <= 0) continue
                val host = s.substring(0, col).trim('[', ']')
                val port = s.substring(col + 1).toIntOrNull() ?: continue
                if (port !in 1..65535) continue
                val addr = InetAddress.getByName(host) as? Inet4Address ?: continue
                val ep = InetSocketAddress(addr, port)
                addDhtNode(null, ep, true)
                if (running.get() && dhtEnabled) {
                    sendDhtFindNode(ep, myHash20 ?: nodeId)
                    sendGossipPacket(ep)
                }
            } catch (_: Exception) {}
        }
    }

    fun exportPeerCache(maxCount: Int = 64): List<String> {
        val out = ArrayList<String>()
        synchronized(dhtLock) {
            for (k in sottoPeers.keys) { if (out.size >= maxCount) break; out.add(k) }
            for (k in dhtNodes.keys) { if (out.size >= maxCount) break; if (!out.contains(k)) out.add(k) }
        }
        return out
    }

    private val subnetCounts = HashMap<String, Int>()
    private val ipNodeCounts = HashMap<String, Int>()
    private val dhtRateByIp = HashMap<String, LongArray>()

    private fun allowDhtPacketFrom(ip: String): Boolean {
        val nowMin = System.currentTimeMillis() / 60000L
        synchronized(dhtRateByIp) {
            if (dhtRateByIp.size > 512) dhtRateByIp.clear()
            val st = dhtRateByIp[ip]
            if (st == null || st[0] != nowMin) {
                dhtRateByIp[ip] = longArrayOf(nowMin, 1L)
                return true
            }
            if (st[1] >= 30L) return false
            st[1]++
            return true
        }
    }

    private fun addDhtNode(id20: ByteArray?, ep: InetSocketAddress, isSotto: Boolean) {
        tryAddDhtNode(id20, ep, isSotto)
    }

    fun tryAddDhtNode(id20: ByteArray?, ep: InetSocketAddress, isSotto: Boolean): Boolean {
        if (ep.address !is Inet4Address || ep.port <= 0) return false
        // Item 1: Enforce live 14-bit PoW verification on incoming node IDs!
        if (id20 != null && !verifyPowNodeId(id20)) return false
        val ip = ep.address.hostAddress ?: return false
        val k = "$ip:${ep.port}"
        val parts = ip.split('.')
        val subnet24 = if (parts.size == 4) "${parts[0]}.${parts[1]}.${parts[2]}" else ip
        synchronized(dhtLock) {
            if (isSotto && sottoPeers.size < 140) sottoPeers[k] = ep
            val existing = dhtNodes[k]
            if (existing != null) {
                if (existing.id20 == null && id20 != null && id20.size == 20) existing.id20 = id20
                return true
            } else if (dhtNodes.size < 450) {
                val ic = ipNodeCounts[ip] ?: 0
                if (ic >= 1) return false
                val sc = subnetCounts[subnet24] ?: 0
                if (sc >= 4) return false
                ipNodeCounts[ip] = ic + 1
                subnetCounts[subnet24] = sc + 1
                dhtNodes[k] = DhtNodeInfo(if (id20 != null && id20.size == 20) id20 else null, ep)
                return true
            }
        }
        return false
    }

    fun acceptSignedPresenceAnnounce(hashKey: String, remote: InetSocketAddress, presenceRecord: String): Boolean {
        val verified = verifySignedPresenceRecord(presenceRecord) ?: return false
        val (_, pIp, pPort) = verified
        val announced = try {
            if (pIp.isNotEmpty() && pPort > 0) InetSocketAddress(InetAddress.getByName(pIp), pPort) else remote
        } catch (_: Exception) { remote }
        synchronized(dhtLock) {
            val lst = hostedSwarm.getOrPut(hashKey) { ArrayList() }
            val exp = System.currentTimeMillis() + 900000L
            lst.removeAll { it.ep == announced }
            lst.add(SwarmEntry(announced, exp))
            while (lst.size > 32) lst.removeAt(0)
        }
        return true
    }

    fun recordPeerVote(prefix: String, reporter: InetSocketAddress, candidate: InetSocketAddress) {
        val rip = reporter.address?.hostAddress ?: return
        val parts = rip.split('.')
        val repSubnet = if (parts.size == 4) "${parts[0]}.${parts[1]}.${parts[2]}" else rip
        synchronized(dhtLock) {
            val map = foundPeerVotes.getOrPut(prefix) { HashMap() }
            val subs = map.getOrPut(candidate) { HashSet() }
            subs.add(repSubnet)
        }
    }

    fun getRankedLookupResults(prefix: String): List<InetSocketAddress> = synchronized(dhtLock) {
        val map = foundPeerVotes[prefix]
        if (!map.isNullOrEmpty()) {
            map.entries.sortedByDescending { it.value.size }.map { it.key }
        } else {
            foundPeers[prefix]?.let { ArrayList(it) } ?: emptyList()
        }
    }

    private fun getClosestDhtNodes(target20: ByteArray?, maxCount: Int, excludeKeys: Set<String>?): List<InetSocketAddress> {
        val domestic = ArrayList<InetSocketAddress>()
        val ranked = ArrayList<DhtNodeInfo>()
        synchronized(dhtLock) {
            for ((k, ep) in sottoPeers) if (excludeKeys == null || !excludeKeys.contains(k)) domestic.add(ep)
            for ((k, info) in dhtNodes) if (excludeKeys == null || !excludeKeys.contains(k)) ranked.add(info)
        }
        if (target20 != null && target20.size == 20) {
            ranked.sortWith { a, b -> compareXorDistance(a.id20, b.id20, target20) }
        }
        val out = ArrayList<InetSocketAddress>()
        for (ep in domestic) {
            if (out.size >= minOf(6, maxCount)) break
            if (!out.contains(ep)) out.add(ep)
        }
        for (info in ranked) {
            if (out.size >= maxCount) break
            if (!out.contains(info.ep)) out.add(info.ep)
        }
        return out
    }

    private fun sendRaw(data: ByteArray, ep: InetSocketAddress) {
        if (!running.get()) return
        val pin = pinnedTunnels[ep.address.hostAddress ?: ""]
        if (pin != null && !pin.socket.isClosed) {
            try {
                pin.socket.send(DatagramPacket(data, data.size, pin.remote.address, pin.remote.port))
                pin.lastActiveMs = System.currentTimeMillis()
                return
            } catch (_: Exception) {}
        }
        val s = udp ?: return
        try { s.send(DatagramPacket(data, data.size, ep.address, ep.port)) } catch (_: Exception) {}
    }

    private fun recvLoop(s: DatagramSocket, isPinned: Boolean) {
        val buf = ByteArray(2048)
        while (running.get() && !s.isClosed) {
            try {
                val pkt = DatagramPacket(buf, buf.size)
                s.receive(pkt)
                if (pkt.length < 5) continue
                val data = pkt.data.copyOf(pkt.length)
                val remote = InetSocketAddress(pkt.address, pkt.port)
                if (data[0] == OBSU_MAGIC[0] && data[1] == OBSU_MAGIC[1] && data[2] == OBSU_MAGIC[2] && data[3] == OBSU_MAGIC[3]) {
                    handleObsuPacket(s, remote, data)
                } else if (!isPinned && dhtEnabled && data[0] == 'd'.code.toByte()) {
                    val rip = pkt.address?.hostAddress ?: ""
                    if (allowDhtPacketFrom(rip)) handleDhtPacket(remote, data)
                }
            } catch (_: Exception) {
                if (!running.get() || isPinned) break
            }
        }
    }

    /* ==================== RELIABLE UDP + BIRTHDAY-PARADOX MULTI-SOCKET PUNCHING ==================== */

    private fun buildPunchPacket(ptype: Byte): ByteArray {
        val pkt = ByteArray(13)
        System.arraycopy(OBSU_MAGIC, 0, pkt, 0, 4)
        pkt[4] = ptype
        System.arraycopy(myTag8, 0, pkt, 5, 8)
        return pkt
    }

    fun sendPunch(remote: InetSocketAddress) {
        sendRaw(buildPunchPacket(PKT_PUNCH), remote)
    }

    fun fireHolePunchSpray(remote: InetSocketAddress) {
        if (!running.get()) return
        punchesFired++
        Thread({
            for (wave in 0 until 3) {
                if (!running.get()) break
                for (d in SPRAY_PORT_DELTAS) {
                    val p = remote.port + d
                    if (p in 1025..65535) sendPunch(InetSocketAddress(remote.address, p))
                }
                if (wave < 2) try { Thread.sleep(200) } catch (_: Exception) { break }
            }
            val ipKey = remote.address.hostAddress ?: ""
            if (isSymmetricNat && !pinnedTunnels.containsKey(ipKey)) {
                runBirthdayParadoxPunch(remote.address, remote.port, 80, 2600)
            }
        }, "obs-punch-spray").apply { isDaemon = true; start() }
    }

    fun runBirthdayParadoxPunch(targetIp: InetAddress, hintPort: Int, socketCount: Int = 80, durationMs: Int = 2600): InetSocketAddress? {
        if (targetIp !is Inet4Address || !running.get()) return null
        val ipKey = targetIp.hostAddress ?: return null
        pinnedTunnels[ipKey]?.let { if (!it.socket.isClosed) return it.remote }

        val sockets = ArrayList<DatagramSocket>(socketCount)
        val rnd = Random()
        val punchPkt = buildPunchPacket(PKT_PUNCH)
        var winnerSock: DatagramSocket? = null
        var winnerRemote: InetSocketAddress? = null

        return try {
            for (i in 0 until socketCount) {
                if (!running.get()) break
                try {
                    val ds = DatagramSocket().apply { soTimeout = 10 }
                    sockets.add(ds)
                } catch (_: Exception) { break }
            }
            if (sockets.isEmpty()) return null

            val deadline = System.currentTimeMillis() + durationMs
            val rxBuf = ByteArray(1500)
            for (wave in 0 until 3) {
                if (System.currentTimeMillis() >= deadline || winnerSock != null || !running.get()) break
                for (i in sockets.indices) {
                    val p1 = if (wave == 0 && i < 32 && hintPort > 1024) (hintPort + (i - 16)).coerceIn(1025, 65535) else (1025 + rnd.nextInt(64500))
                    val p2 = 1025 + rnd.nextInt(64500)
                    try { sockets[i].send(DatagramPacket(punchPkt, punchPkt.size, targetIp, p1)) } catch (_: Exception) {}
                    try { sockets[i].send(DatagramPacket(punchPkt, punchPkt.size, targetIp, p2)) } catch (_: Exception) {}
                }

                val pollEnd = minOf(deadline, System.currentTimeMillis() + 700L)
                while (System.currentTimeMillis() < pollEnd && winnerSock == null && running.get()) {
                    for (ds in sockets) {
                        try {
                            val pkt = DatagramPacket(rxBuf, rxBuf.size)
                            ds.receive(pkt)
                            if (pkt.length >= 5 &&
                                pkt.data[0] == OBSU_MAGIC[0] && pkt.data[1] == OBSU_MAGIC[1] &&
                                pkt.data[2] == OBSU_MAGIC[2] && pkt.data[3] == OBSU_MAGIC[3]
                            ) {
                                winnerSock = ds
                                winnerRemote = InetSocketAddress(pkt.address, pkt.port)
                                val ack = buildPunchPacket(PKT_PUNCH_ACK)
                                try { ds.send(DatagramPacket(ack, ack.size, pkt.address, pkt.port)) } catch (_: Exception) {}
                                handleObsuPacket(ds, winnerRemote!!, pkt.data.copyOf(pkt.length))
                                break
                            }
                        } catch (_: SocketTimeoutException) {
                        } catch (_: Exception) {}
                    }
                }
            }

            if (winnerSock != null && winnerRemote != null) {
                winnerSock!!.soTimeout = 0
                promotePinnedTunnel(winnerSock!!, winnerRemote!!)
                winnerRemote
            } else null
        } finally {
            for (ds in sockets) {
                if (ds !== winnerSock) try { ds.close() } catch (_: Exception) {}
            }
        }
    }

    private fun promotePinnedTunnel(winSock: DatagramSocket, remote: InetSocketAddress) {
        val ipKey = remote.address.hostAddress ?: return
        val old = pinnedTunnels.put(ipKey, PinnedTunnel(winSock, remote, System.currentTimeMillis()))
        if (old != null && old.socket !== winSock) try { old.socket.close() } catch (_: Exception) {}
        livePunchByIp[ipKey] = remote
        Thread({ recvLoop(winSock, true) }, "obs-udp-pin").apply { isDaemon = true; start() }
    }

    fun sendVoicePacket(remote: InetSocketAddress, framePayload: ByteArray) {
        if (!running.get() || framePayload.size > 1350) return
        val pkt = ByteArray(5 + framePayload.size)
        System.arraycopy(OBSU_MAGIC, 0, pkt, 0, 4)
        pkt[4] = PKT_VOICE
        System.arraycopy(framePayload, 0, pkt, 5, framePayload.size)
        sendRaw(pkt, remote)
    }

    fun sendGossipPacket(remote: InetSocketAddress) {
        if (!running.get()) return
        val sample = ArrayList<InetSocketAddress>()
        synchronized(dhtLock) {
            for (ep in sottoPeers.values) {
                if (sample.size >= 16) break
                if (ep != remote && ep.address is Inet4Address) sample.add(ep)
            }
        }
        val pkt = ByteArray(6 + sample.size * 6)
        System.arraycopy(OBSU_MAGIC, 0, pkt, 0, 4)
        pkt[4] = PKT_GOSSIP
        pkt[5] = sample.size.toByte()
        var pos = 6
        for (ep in sample) {
            val ab = ep.address.address
            System.arraycopy(ab, 0, pkt, pos, 4); pos += 4
            pkt[pos++] = ((ep.port ushr 8) and 255).toByte()
            pkt[pos++] = (ep.port and 255).toByte()
        }
        sendRaw(pkt, remote)
    }

    fun knockAndSendReliable(
        targetHash20: ByteArray?,
        candidates: List<InetSocketAddress>,
        frameKind: Byte,
        payload: ByteArray,
        timeoutMs: Int = 8000
    ): InetSocketAddress? {
        if (!running.get()) return null
        if (targetHash20 != null && targetHash20.size == 20 && dhtEnabled) {
            Thread({ announceHash(computeKnockHash(targetHash20), 0) }, "obs-kn-ann").apply { isDaemon = true; start() }
        }
        val cands = ArrayList<InetSocketAddress>()
        for (ep in candidates) {
            if (cands.size >= 6) break
            if (!cands.contains(ep)) cands.add(ep)
        }
        if (cands.isEmpty()) return null

        for (ep in cands) fireHolePunchSpray(ep)

        val deadline = System.currentTimeMillis() + timeoutMs
        var birthdayTried = false
        while (System.currentTimeMillis() < deadline && running.get()) {
            for (ep in ArrayList(cands)) {
                val learned = livePunchByIp[ep.address.hostAddress ?: ""]
                if (learned != null && !cands.contains(learned)) cands.add(0, learned)
            }
            for (ep in ArrayList(cands)) {
                val rem = (deadline - System.currentTimeMillis()).toInt()
                if (rem <= 0) break
                val slice = minOf(1100, maxOf(450, rem))
                if (sendReliableFrame(ep, frameKind, payload, slice)) return ep
            }
            if (!birthdayTried && deadline - System.currentTimeMillis() > 2000L) {
                birthdayTried = true
                if (targetHash20 != null && targetHash20.size == 20 && dhtEnabled) {
                    Thread({ announceHash(computeKnockHash(targetHash20), 0) }, "obs-kn-ann2").apply { isDaemon = true; start() }
                }
                val bEp = runBirthdayParadoxPunch(cands[0].address, cands[0].port, 80, 2600)
                if (bEp != null && !cands.contains(bEp)) cands.add(0, bEp)
            }
        }
        return null
    }

    fun sendReliableFrame(remote: InetSocketAddress, frameKind: Byte, payload: ByteArray, timeoutMs: Int = 3500): Boolean {
        if (!running.get()) return false
        sendPunch(remote)

        val msgId = msgSeq.incrementAndGet()
        val totalChunks = maxOf(1, (payload.size + MAX_CHUNK_PAYLOAD - 1) / MAX_CHUNK_PAYLOAD)
        if (totalChunks > 65000) return false

        val ackLatches = Array(totalChunks) { CountDownLatch(1) }
        val ackKeys = Array(totalChunks) { c -> "$msgId:$c" }
        for (c in 0 until totalChunks) chunkAcks[ackKeys[c]] = ackLatches[c]

        return try {
            val deadline = System.currentTimeMillis() + timeoutMs
            var round = 0
            while (System.currentTimeMillis() < deadline && running.get() && round < 8) {
                var allAcked = true
                for (c in 0 until totalChunks) {
                    if (ackLatches[c].count == 0L) continue
                    allAcked = false
                    val off = c * MAX_CHUNK_PAYLOAD
                    val len = minOf(MAX_CHUNK_PAYLOAD, payload.size - off)
                    val pkt = ByteArray(14 + len)
                    System.arraycopy(OBSU_MAGIC, 0, pkt, 0, 4)
                    pkt[4] = PKT_DATA_CHUNK
                    pkt[5] = ((msgId ushr 24) and 255).toByte()
                    pkt[6] = ((msgId ushr 16) and 255).toByte()
                    pkt[7] = ((msgId ushr 8) and 255).toByte()
                    pkt[8] = (msgId and 255).toByte()
                    pkt[9] = ((c ushr 8) and 255).toByte()
                    pkt[10] = (c and 255).toByte()
                    pkt[11] = ((totalChunks ushr 8) and 255).toByte()
                    pkt[12] = (totalChunks and 255).toByte()
                    pkt[13] = frameKind
                    if (len > 0) System.arraycopy(payload, off, pkt, 14, len)
                    sendRaw(pkt, remote)
                }
                if (allAcked) return true

                val waitEnd = minOf(deadline, System.currentTimeMillis() + 200L)
                while (System.currentTimeMillis() < waitEnd) {
                    if (ackLatches.all { it.count == 0L }) return true
                    try { Thread.sleep(15) } catch (_: Exception) { break }
                }
                round++
            }
            ackLatches.all { it.count == 0L }
        } finally {
            for (k in ackKeys) chunkAcks.remove(k)
        }
    }

    private fun handleObsuPacket(rxSock: DatagramSocket, remote: InetSocketAddress, data: ByteArray) {
        addDhtNode(null, remote, true)
        when (data[4]) {
            PKT_PUNCH -> {
                remote.address.hostAddress?.let { livePunchByIp[it] = remote }
                val ack = buildPunchPacket(PKT_PUNCH_ACK)
                try { rxSock.send(DatagramPacket(ack, ack.size, remote.address, remote.port)) } catch (_: Exception) {}
            }
            PKT_PUNCH_ACK -> {
                remote.address.hostAddress?.let { livePunchByIp[it] = remote }
            }
            PKT_VOICE -> if (data.size > 5) {
                val payload = data.copyOfRange(5, data.size)
                Thread({ try { onVoiceReceived?.invoke(remote, payload) } catch (_: Exception) {} }, "obs-udp-v").apply { isDaemon = true; start() }
            }
            PKT_GOSSIP -> if (data.size >= 6) {
                val cnt = data[5].toInt() and 255
                var pos = 6
                for (i in 0 until cnt) {
                    if (pos + 6 > data.size) break
                    val addr = InetAddress.getByAddress(data.copyOfRange(pos, pos + 4))
                    val port = ((data[pos + 4].toInt() and 255) shl 8) or (data[pos + 5].toInt() and 255)
                    pos += 6
                    val ipStr = addr.hostAddress ?: ""
                    if (port > 1024 && ipStr.isNotEmpty() && !DirectNet.isPrivateOrCgnat(ipStr)) {
                        addDhtNode(null, InetSocketAddress(addr, port), true)
                    }
                }
            }
            PKT_DATA_ACK -> if (data.size >= 11) {
                val msgId = ((data[5].toInt() and 255) shl 24) or ((data[6].toInt() and 255) shl 16) or
                    ((data[7].toInt() and 255) shl 8) or (data[8].toInt() and 255)
                val chunkIdx = ((data[9].toInt() and 255) shl 8) or (data[10].toInt() and 255)
                chunkAcks["$msgId:$chunkIdx"]?.countDown()
            }
            PKT_DATA_CHUNK -> if (data.size >= 14) {
                remote.address.hostAddress?.let { livePunchByIp[it] = remote }
                val msgId = ((data[5].toInt() and 255) shl 24) or ((data[6].toInt() and 255) shl 16) or
                    ((data[7].toInt() and 255) shl 8) or (data[8].toInt() and 255)
                val chunkIdx = ((data[9].toInt() and 255) shl 8) or (data[10].toInt() and 255)
                val totalChunks = ((data[11].toInt() and 255) shl 8) or (data[12].toInt() and 255)
                val fk = data[13]
                if (totalChunks < 1 || totalChunks > 65000 || chunkIdx !in 0 until totalChunks) return

                val ack = ByteArray(11)
                System.arraycopy(OBSU_MAGIC, 0, ack, 0, 4)
                ack[4] = PKT_DATA_ACK
                System.arraycopy(data, 5, ack, 5, 6)
                try { rxSock.send(DatagramPacket(ack, ack.size, remote.address, remote.port)) } catch (_: Exception) {}

                val key = "${remote.address.hostAddress}:${remote.port}#$msgId"
                val buf = rxBuffers.computeIfAbsent(key) { ReassemblyBuf(fk, totalChunks) }
                var completed: ByteArray? = null
                synchronized(buf) {
                    if (buf.chunks[chunkIdx] == null) {
                        buf.chunks[chunkIdx] = data.copyOfRange(14, data.size)
                        buf.received++
                        if (buf.received >= buf.total) {
                            val totalLen = buf.chunks.sumOf { it?.size ?: 0 }
                            val full = ByteArray(totalLen)
                            var pos = 0
                            for (c in buf.chunks) {
                                if (c != null) { System.arraycopy(c, 0, full, pos, c.size); pos += c.size }
                            }
                            completed = full
                        }
                    }
                }
                completed?.let { full ->
                    rxBuffers.remove(key)
                    Thread({ try { onFrameReceived?.invoke(remote, fk, full) } catch (_: Exception) {} }, "obs-udp-cb").apply { isDaemon = true; start() }
                }
            }
        }
    }

    /* ==================== ITERATIVE KADEMLIA XOR DHT + DOMESTIC RESPONDER ==================== */

    private fun dhtMaintenanceLoop() {
        if (dhtEnabled) bootstrapDht()
        while (running.get()) {
            if (dhtEnabled) {
                if (dhtNodeCount < 16) bootstrapDht()
                myHash20?.let { announceHash(it, 0) }
                if (volunteerRelayEnabled && volunteerTcpPort > 0) announceHash(VOLUNTEER_RELAY_HASH, volunteerTcpPort)
                pruneHostedSwarm()
            }
            val waitSec = if (backgroundMode) 240 else 45
            for (i in 0 until waitSec * 5) {
                if (!running.get()) return
                try { Thread.sleep(200) } catch (_: Exception) { return }
            }
        }
    }

    private fun knockWatchLoop() {
        while (running.get()) {
            val now = System.currentTimeMillis()
            val boosted = now < knockBoostUntilMs
            val kh = myKnockHash20
            if (dhtEnabled && kh != null && dhtNodeCount > 0) {
                try {
                    val knockers = lookupPeersByPrefix(kh, if (boosted) 1800 else 2200)
                    for (ep in knockers) {
                        if (ep.address.hostAddress == externalIp && ep.port == externalPort) continue
                        val k = "${ep.address.hostAddress}:${ep.port}"
                        val shouldPunch = synchronized(dhtLock) {
                            val last = recentPunched[k] ?: 0L
                            if (now - last > 7000L) { recentPunched[k] = now; true } else false
                        }
                        if (shouldPunch) {
                            fireHolePunchSpray(ep)
                            Thread({ try { onKnockDetected?.invoke(ep) } catch (_: Exception) {} }, "obs-kn-cb").apply { isDaemon = true; start() }
                        }
                    }
                } catch (_: Exception) {}
            }
            val sleepMs = if (boosted) 2200 else if (backgroundMode) 60000 else 12000
            for (i in 0 until sleepMs / 200) {
                if (!running.get()) return
                try { Thread.sleep(200) } catch (_: Exception) { return }
                if (!boosted && System.currentTimeMillis() < knockBoostUntilMs) break
            }
        }
    }

    private fun pruneHostedSwarm() {
        val now = System.currentTimeMillis()
        synchronized(dhtLock) {
            val it = hostedSwarm.entries.iterator()
            while (it.hasNext()) {
                val e = it.next()
                e.value.removeAll { it.expiresMs < now }
                if (e.value.isEmpty()) it.remove()
            }
        }
    }

    fun bootstrapDht() {
        if (!dhtEnabled || !running.get()) return
        val domestic = synchronized(dhtLock) { sottoPeers.values.take(20) }
        for (ep in domestic) {
            sendDhtFindNode(ep, myHash20 ?: nodeId)
            sendGossipPacket(ep)
        }
        for ((host, port) in BOOTSTRAP_HOSTS) {
            try {
                val v4 = InetAddress.getAllByName(host).firstOrNull { it is Inet4Address } ?: continue
                val ep = InetSocketAddress(v4, port)
                sendDhtFindNode(ep, myHash20 ?: nodeId)
                myKnockHash20?.let { sendDhtFindNode(ep, it) }
            } catch (_: Exception) {}
        }
    }

    fun announceHash(hash20: ByteArray, explicitPort: Int = 0) {
        if (!dhtEnabled || !running.get() || hash20.size != 20) return
        val pfx = Pc3Engine.toHex(hash20).take(6)
        synchronized(dhtLock) { pendingAnnounces[pfx] = AnnounceJob(hash20, explicitPort) }
        val queried = HashSet<String>()
        for (round in 0 until 3) {
            if (!running.get()) break
            val batch = getClosestDhtNodes(hash20, 12, queried)
            if (batch.isEmpty()) break
            for (ep in batch) {
                queried.add("${ep.address.hostAddress}:${ep.port}")
                sendDhtGetPeers(ep, hash20, true)
            }
            if (round < 2) try { Thread.sleep(350) } catch (_: Exception) { break }
        }
    }

    fun lookupVolunteerRelays(timeoutMs: Int = 3000): List<InetSocketAddress> =
        lookupPeersByPrefix(VOLUNTEER_RELAY_HASH, timeoutMs)

    fun lookupPeersByPrefix(hash20: ByteArray, timeoutMs: Int = 3200): List<InetSocketAddress> {
        if (!dhtEnabled || !running.get() || hash20.size != 20) return emptyList()
        val pfx = Pc3Engine.toHex(hash20).take(6)
        synchronized(dhtLock) {
            foundPeers.remove(pfx)
            foundPeerVotes.remove(pfx)
            pendingLookups[pfx] = hash20
        }
        if (dhtNodeCount < 6) bootstrapDht()

        val queried = HashSet<String>()
        val deadline = System.currentTimeMillis() + timeoutMs
        for (round in 0 until 4) {
            if (System.currentTimeMillis() >= deadline || !running.get()) break
            val batch = getClosestDhtNodes(hash20, 12, queried)
            for (ep in batch) {
                queried.add("${ep.address.hostAddress}:${ep.port}")
                sendDhtGetPeers(ep, hash20, false)
            }
            val waitEnd = minOf(deadline, System.currentTimeMillis() + 420L)
            while (System.currentTimeMillis() < waitEnd && running.get()) {
                val rankedNow = getRankedLookupResults(pfx)
                if (rankedNow.size >= 2 && round >= 1) return rankedNow
                try { Thread.sleep(70) } catch (_: Exception) { break }
            }
        }
        return getRankedLookupResults(pfx)
    }

    private fun sendDhtFindNode(ep: InetSocketAddress, target20: ByteArray) {
        val tx = "f" + (txSeq.incrementAndGet() and 0xFFFF).toString(16)
        val ms = ByteArrayOutputStream()
        ms.write("d1:ad2:id20:".toByteArray()); ms.write(nodeId)
        ms.write("6:target20:".toByteArray()); ms.write(target20)
        ms.write("e1:q9:find_node1:t${tx.length}:${tx}1:y1:qe".toByteArray())
        sendRaw(ms.toByteArray(), ep)
    }

    private fun sendDhtGetPeers(ep: InetSocketAddress, hash20: ByteArray, forAnnounce: Boolean) {
        val tx = (if (forAnnounce) "a" else "g") + Pc3Engine.toHex(hash20).take(6)
        val ms = ByteArrayOutputStream()
        ms.write("d1:ad2:id20:".toByteArray()); ms.write(nodeId)
        ms.write("9:info_hash20:".toByteArray()); ms.write(hash20)
        ms.write("e1:q9:get_peers1:t${tx.length}:${tx}1:y1:qe".toByteArray())
        sendRaw(ms.toByteArray(), ep)
    }

    private fun sendDhtAnnounce(ep: InetSocketAddress, hash20: ByteArray, token: ByteArray, explicitPort: Int) {
        val tx = "p" + (txSeq.incrementAndGet() and 0xFFFF).toString(16)
        val implied = if (explicitPort > 0) 0 else 1
        val portVal = if (explicitPort > 0) explicitPort else localUdpPort
        val ms = ByteArrayOutputStream()
        ms.write("d1:ad2:id20:".toByteArray()); ms.write(nodeId)
        ms.write("12:implied_porti${implied}e9:info_hash20:".toByteArray()); ms.write(hash20)
        ms.write("4:porti${portVal}e".toByteArray())
        myIdentity?.let { idObj ->
            val pres = buildSignedPresenceRecord(idObj, externalIp, portVal, 900)
            if (pres.isNotEmpty()) {
                val pb = pres.toByteArray(Charsets.UTF_8)
                ms.write("8:presence${pb.size}:".toByteArray()); ms.write(pb)
            }
        }
        ms.write("5:token${token.size}:".toByteArray()); ms.write(token)
        ms.write("e1:q13:announce_peer1:t${tx.length}:${tx}1:y1:qe".toByteArray())
        sendRaw(ms.toByteArray(), ep)
    }

    private fun packCompactIpPort(ep: InetSocketAddress): ByteArray? {
        val ab = ep.address.address
        if (ab.size != 4) return null
        return byteArrayOf(ab[0], ab[1], ab[2], ab[3], ((ep.port ushr 8) and 255).toByte(), (ep.port and 255).toByte())
    }

    private fun buildCompactNodes(target20: ByteArray?, maxCount: Int): ByteArray {
        val eps = getClosestDhtNodes(target20, maxCount, null)
        val ms = ByteArrayOutputStream()
        for (ep in eps) {
            val cp = packCompactIpPort(ep) ?: continue
            ms.write(nodeId); ms.write(cp)
        }
        return ms.toByteArray()
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleDhtQuery(remote: InetSocketAddress, root: Map<String, Any>) {
        if (remote.address !is Inet4Address) return
        val a = root["a"] as? Map<String, Any>
        val qid = a?.get("id") as? ByteArray
        if (qid != null && !verifyPowNodeId(qid)) return
        tryAddDhtNode(qid, remote, true)
        val q = (root["q"] as? ByteArray)?.toString(Charsets.US_ASCII) ?: return
        val txBytes = root["t"] as? ByteArray ?: return
        if (txBytes.isEmpty()) return
        val extIp = packCompactIpPort(remote)
        val tok = "obs5".toByteArray(Charsets.US_ASCII)

        val ms = ByteArrayOutputStream()
        ms.write("d".toByteArray())
        if (extIp != null) { ms.write("2:ip6:".toByteArray()); ms.write(extIp) }
        ms.write("1:rd2:id20:".toByteArray()); ms.write(nodeId)

        when (q) {
            "find_node" -> {
                val nodes = buildCompactNodes(a?.get("target") as? ByteArray, 8)
                ms.write("5:nodes${nodes.size}:".toByteArray()); ms.write(nodes)
            }
            "get_peers" -> {
                val ih = a?.get("info_hash") as? ByteArray
                val nodes = buildCompactNodes(ih, 8)
                ms.write("5:nodes${nodes.size}:".toByteArray()); ms.write(nodes)
                ms.write("5:token${tok.size}:".toByteArray()); ms.write(tok)
                if (ih != null && ih.size == 20) {
                    val hk = Pc3Engine.toHex(ih)
                    val vals = ArrayList<ByteArray>()
                    val now = System.currentTimeMillis()
                    synchronized(dhtLock) {
                        hostedSwarm[hk]?.forEach { se ->
                            if (se.expiresMs > now && vals.size < 16) packCompactIpPort(se.ep)?.let { vals.add(it) }
                        }
                    }
                    if (vals.isNotEmpty()) {
                        ms.write("6:valuesl".toByteArray())
                        for (v in vals) { ms.write("6:".toByteArray()); ms.write(v) }
                        ms.write("e".toByteArray())
                    }
                }
            }
            "announce_peer" -> {
                val ih = a?.get("info_hash") as? ByteArray
                if (ih != null && ih.size == 20) {
                    val hk = Pc3Engine.toHex(ih)
                    val presStr = (a["presence"] as? ByteArray)?.toString(Charsets.UTF_8) ?: ""
                    // Item 2: Require valid short-lived XEd25519-signed presence record!
                    acceptSignedPresenceAnnounce(hk, remote, presStr)
                }
            }
        }
        ms.write("e1:t${txBytes.size}:".toByteArray()); ms.write(txBytes)
        ms.write("1:y1:re".toByteArray())
        sendRaw(ms.toByteArray(), remote)
    }

    private fun recordObservedExternalEndpoint(dhtNode: InetSocketAddress, ipStr: String, port: Int) {
        externalIp = ipStr
        externalPort = port
        synchronized(dhtLock) {
            val k = dhtNode.address.hostAddress ?: return
            if (extPortsByNode.size < 12) extPortsByNode[k] = port
            if (extPortsByNode.size >= 2) {
                val distinct = extPortsByNode.values.toSet().size
                isSymmetricNat = distinct > 1
                natTypeLabel = if (isSymmetricNat) {
                    "NAT متقارن (Symmetric CGNAT — پانچ چندسوکتی فعال)"
                } else {
                    "NAT استاندارد (Cone — مناسب اتصال مستقیم)"
                }
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleDhtPacket(remote: InetSocketAddress, data: ByteArray) {
        try {
            val pos = intArrayOf(0)
            val root = bdecode(data, pos) as? Map<String, Any> ?: return
            val y = (root["y"] as? ByteArray)?.toString(Charsets.US_ASCII) ?: ""
            if (y == "q") { handleDhtQuery(remote, root); return }

            (root["ip"] as? ByteArray)?.let { ext ->
                if (ext.size == 6) {
                    val ipStr = InetAddress.getByAddress(ext.copyOfRange(0, 4)).hostAddress ?: ""
                    val port = ((ext[4].toInt() and 255) shl 8) or (ext[5].toInt() and 255)
                    if (ipStr.isNotEmpty() && !DirectNet.isPrivateOrCgnat(ipStr) && port > 0) {
                        recordObservedExternalEndpoint(remote, ipStr, port)
                    }
                }
            }

            if (y != "r") return
            val r = root["r"] as? Map<String, Any> ?: return
            val tx = (root["t"] as? ByteArray)?.toString(Charsets.US_ASCII) ?: ""

            (r["id"] as? ByteArray)?.let { rid ->
                if (rid.size == 20) addDhtNode(rid, remote, false)
            }

            (r["nodes"] as? ByteArray)?.let { nodes ->
                var i = 0
                while (i + 26 <= nodes.size) {
                    val nid = nodes.copyOfRange(i, i + 20)
                    val nip = InetAddress.getByAddress(nodes.copyOfRange(i + 20, i + 24))
                    val nport = ((nodes[i + 24].toInt() and 255) shl 8) or (nodes[i + 25].toInt() and 255)
                    if (nport > 0) addDhtNode(nid, InetSocketAddress(nip, nport), false)
                    i += 26
                }
            }

            if (tx.startsWith("a") && tx.length >= 7) {
                val pfx = tx.substring(1)
                val job = synchronized(dhtLock) { pendingAnnounces[pfx] }
                if (job != null) {
                    val tok = r["token"] as? ByteArray
                    if (tok != null && tok.isNotEmpty()) sendDhtAnnounce(remote, job.hash20, tok, job.explicitPort)
                }
            }

            if (tx.startsWith("g") && tx.length >= 7) {
                val vals = r["values"] as? List<Any> ?: return
                val pfx = tx.substring(1)
                for (v in vals) {
                    val pb = v as? ByteArray ?: continue
                    if (pb.size != 6) continue
                    val pip = InetAddress.getByAddress(pb.copyOfRange(0, 4))
                    val pport = ((pb[4].toInt() and 255) shl 8) or (pb[5].toInt() and 255)
                    if (pport <= 0) continue
                    val pep = InetSocketAddress(pip, pport)
                    recordPeerVote(pfx, remote, pep)
                    synchronized(dhtLock) {
                        val list = foundPeers.getOrPut(pfx) { ArrayList() }
                        if (!list.contains(pep)) list.add(pep)
                    }
                }
            }
        } catch (_: Exception) {}
    }

    private fun bdecode(data: ByteArray, pos: IntArray): Any? {
        if (pos[0] >= data.size) return null
        return when (data[pos[0]].toInt().toChar()) {
            'i' -> {
                pos[0]++
                var end = pos[0]
                while (end < data.size && data[end] != 'e'.code.toByte()) end++
                if (end >= data.size) return null
                val v = String(data, pos[0], end - pos[0], Charsets.US_ASCII).toLong()
                pos[0] = end + 1
                v
            }
            'l' -> {
                pos[0]++
                val list = ArrayList<Any>()
                while (pos[0] < data.size && data[pos[0]] != 'e'.code.toByte()) {
                    bdecode(data, pos)?.let { list.add(it) }
                }
                if (pos[0] < data.size) pos[0]++
                list
            }
            'd' -> {
                pos[0]++
                val map = HashMap<String, Any>()
                while (pos[0] < data.size && data[pos[0]] != 'e'.code.toByte()) {
                    val kb = bdecode(data, pos) as? ByteArray
                    val valObj = bdecode(data, pos)
                    if (kb != null && valObj != null) map[String(kb, Charsets.US_ASCII)] = valObj
                }
                if (pos[0] < data.size) pos[0]++
                map
            }
            in '0'..'9' -> {
                var colon = pos[0]
                while (colon < data.size && data[colon] != ':'.code.toByte()) colon++
                if (colon >= data.size) return null
                val len = String(data, pos[0], colon - pos[0], Charsets.US_ASCII).toInt()
                pos[0] = colon + 1
                if (pos[0] + len > data.size) return null
                val buf = data.copyOfRange(pos[0], pos[0] + len)
                pos[0] += len
                buf
            }
            else -> null
        }
    }

    fun stop() {
        running.set(false)
        try { udp?.close() } catch (_: Exception) {}
        for (pin in pinnedTunnels.values) try { pin.socket.close() } catch (_: Exception) {}
        pinnedTunnels.clear()
    }
}
