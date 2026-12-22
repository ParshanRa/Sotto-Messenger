package ir.sotto.messenger.net

import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.HttpURLConnection
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import java.net.NetworkInterface
import java.net.URL

data class NetProbeResult(
    val lanIPv4: List<String> = emptyList(),
    val tunnelIPv4: List<String> = emptyList(),
    val globalIPv6: List<String> = emptyList(),
    val upnpOk: Boolean = false,
    val upnpExternalIp: String = "",
    val cgnat: Boolean = false,
    val upnpNote: String = "در حال بررسی...",
    val listenPort: Int = 48291,
    val elapsedMs: Long = 0L
) {
    fun allDirectEndpoints(): List<String> {
        val out = ArrayList<String>()
        out.addAll(lanIPv4)
        tunnelIPv4.forEach { if (!out.contains(it)) out.add(it) }
        globalIPv6.forEach { out.add("[$it]") }
        if (upnpOk && upnpExternalIp.isNotEmpty() && !out.contains(upnpExternalIp)) out.add(upnpExternalIp)
        return out
    }
}

/** Zero-intermediary 4-method direct network prober (LAN, Global IPv6, UPnP IGD, Direct P2P). */
object DirectNet {
    fun isPrivateOrCgnat(ip: String): Boolean {
        val parts = ip.split(".")
        if (parts.size != 4) return true
        val a = parts[0].toIntOrNull() ?: return true
        val b = parts[1].toIntOrNull() ?: return true
        return a == 10 || a == 127 || (a == 172 && b in 16..31) || (a == 192 && b == 168) ||
            (a == 100 && b in 64..127) || (a == 169 && b == 254)
    }

    private fun isVirtualNic(nic: NetworkInterface): Boolean {
        val n = (nic.name + " " + (nic.displayName ?: "")).lowercase()
        val bad = arrayOf("tun", "tap", "wg", "tailscale", "zerotier", "dummy", "lo", "teredo", "sit", "ip6tnl", "v4-rmnet", "clat", "ppp", "utun", "v2ray", "singbox")
        return bad.any { n.startsWith(it) || n.contains(" $it") || n.contains("_$it") || n.contains("-$it") }
    }

    /** Fast, 100% UI-thread-safe local Wi-Fi/LAN IPv4 list (zero network sockets!). */
    fun getFastLocalLanIPv4(): List<String> {
        val wifi = ArrayList<String>()
        val other = ArrayList<String>()
        try {
            val nics = NetworkInterface.getNetworkInterfaces()
            while (nics.hasMoreElements()) {
                val nic = nics.nextElement()
                if (!nic.isUp || nic.isLoopback || isVirtualNic(nic)) continue
                val nm = nic.name.lowercase()
                val isWifiOrEth = nm.startsWith("wlan") || nm.startsWith("eth") || nm.startsWith("ap") || nm.startsWith("swlan") || nm.startsWith("en")
                val addrs = nic.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val s = addr.hostAddress ?: continue
                        if (s.startsWith("169.254.") || s.startsWith("198.18.")) continue
                        if (isWifiOrEth) { if (!wifi.contains(s)) wifi.add(s) }
                        else { if (!other.contains(s)) other.add(s) }
                    }
                }
            }
        } catch (_: Exception) {}
        wifi.addAll(other)
        return wifi
    }

    /** Returns list of (localLanIp, subnetBroadcastIp) for every active non-virtual IPv4 interface. */
    fun getBroadcastTargets(): List<Pair<InetAddress, InetAddress>> {
        val out = ArrayList<Pair<InetAddress, InetAddress>>()
        try {
            val nics = NetworkInterface.getNetworkInterfaces()
            while (nics.hasMoreElements()) {
                val nic = nics.nextElement()
                if (!nic.isUp || nic.isLoopback || isVirtualNic(nic)) continue
                for (ia in nic.interfaceAddresses) {
                    val addr = ia.address
                    val bcast = ia.broadcast
                    if (addr is Inet4Address && !addr.isLoopbackAddress && bcast != null) {
                        val s = addr.hostAddress ?: continue
                        if (!s.startsWith("169.254.") && !s.startsWith("198.18.")) {
                            out.add(Pair(addr, bcast))
                        }
                    }
                }
            }
        } catch (_: Exception) {}
        return out
    }

    fun isTrueGlobalIPv6(addr: Inet6Address): Boolean {
        if (addr.isLinkLocalAddress || addr.isMulticastAddress || addr.isSiteLocalAddress || addr.isLoopbackAddress) return false
        val b = addr.address
        if ((b[0].toInt() and 0xE0) != 0x20) return false // 2000::/3
        val b0 = b[0].toInt() and 0xFF
        val b1 = b[1].toInt() and 0xFF
        val b2 = b[2].toInt() and 0xFF
        val b3 = b[3].toInt() and 0xFF
        if (b0 == 0x20 && b1 == 0x01 && b2 == 0x00 && b3 == 0x00) return false // Teredo
        if (b0 == 0x20 && b1 == 0x01 && b2 == 0x00 && (b3 and 0xF0) == 0x20) return false // ORCHID
        if (b0 == 0x20 && b1 == 0x01 && b2 == 0x0d && b3 == 0xb8) return false // Docs
        if (b0 == 0x20 && b1 == 0x02) return false // 6to4
        return true
    }

    /** Zero-packet OS routing lookup for real active outbound IPv4/IPv6 (must only be called off main thread!). */
    private fun detectKernelRoutedIp(target: String, wantV6: Boolean): String? {
        return try {
            DatagramSocket().use { s ->
                s.connect(InetAddress.getByName(target), 53)
                val la = s.localAddress ?: return null
                if (wantV6) {
                    if (la !is Inet6Address || !isTrueGlobalIPv6(la)) return null
                } else {
                    if (la !is Inet4Address || la.isLoopbackAddress) return null
                }
                la.hostAddress?.substringBefore('%')
            }
        } catch (_: Exception) { null }
    }

    /** Fast UI-thread-safe check for private VPN/Tailscale/WireGuard tunnel IPv4 (100.64.0.0/10 or wg/tailscale). */
    fun getFastPrivateTunnelIPv4(): List<String> {
        val out = ArrayList<String>()
        try {
            val nics = NetworkInterface.getNetworkInterfaces()
            while (nics.hasMoreElements()) {
                val nic = nics.nextElement()
                if (!nic.isUp || nic.isLoopback) continue
                val n = (nic.name + " " + (nic.displayName ?: "")).lowercase()
                val isPrivTun = n.contains("tailscale") || n.contains("wg") || n.contains("wireguard") || n.contains("zerotier") || n.startsWith("tun")
                if (!isPrivTun) continue
                val addrs = nic.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val s = addr.hostAddress ?: continue
                        val parts = s.split(".")
                        val a = parts.getOrNull(0)?.toIntOrNull() ?: 0
                        val b = parts.getOrNull(1)?.toIntOrNull() ?: 0
                        // Accept Tailscale CGNAT 100.64-127.x.x or WireGuard private IPs (skip 172.19/198.18 local proxy tun)
                        if ((a == 100 && b in 64..127) || n.contains("wg") || n.contains("wireguard") || n.contains("tailscale")) {
                            if (!out.contains(s)) out.add(s)
                        }
                    }
                }
            }
        } catch (_: Exception) {}
        return out
    }

    fun probeAll(port: Int, allowPrivateTunnel: Boolean = false): NetProbeResult {
        val t0 = System.currentTimeMillis()
        val lan = ArrayList<String>()
        val tun = if (allowPrivateTunnel) getFastPrivateTunnelIPv4() else emptyList()
        val v6 = ArrayList<String>()
        try {
            // 1) Collect physical Wi-Fi/Ethernet LAN IPv4s FIRST (never VPN tun0!)
            val physicalV4 = getFastLocalLanIPv4()
            val routedV4 = detectKernelRoutedIp("1.1.1.1", false)
            if (!routedV4.isNullOrEmpty() && physicalV4.contains(routedV4)) lan.add(routedV4)
            for (ip in physicalV4) if (!lan.contains(ip)) lan.add(ip)

            // 2) Verify whether OS kernel actually has a live IPv6 default route on a physical adapter
            val routedV6 = detectKernelRoutedIp("2001:4860:4860::8888", true)
            val physV6 = HashSet<String>()
            val nics = NetworkInterface.getNetworkInterfaces()
            while (nics.hasMoreElements()) {
                val nic = nics.nextElement()
                if (!nic.isUp || nic.isLoopback || isVirtualNic(nic)) continue
                val addrs = nic.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr is Inet6Address && isTrueGlobalIPv6(addr)) {
                        val s = (addr.hostAddress ?: continue).substringBefore('%')
                        physV6.add(s)
                    }
                }
            }
            if (!routedV6.isNullOrEmpty() && physV6.contains(routedV6)) {
                v6.add(routedV6)
            }
        } catch (_: Exception) {}

        var upnpOk = false
        var extIp = ""
        var cgnat = false
        var upnpNote = "روتر از UPnP یا NAT-PMP پشتیبانی نکرد (مسیرهای جایگزین فعال هستند)"

        if (lan.isNotEmpty()) {
            try {
                val up = tryUpnp(port, lan.first()) ?: tryNatPmp(port, lan.first())
                if (up != null) {
                    extIp = up.first
                    cgnat = extIp.isNotEmpty() && isPrivateOrCgnat(extIp)
                    upnpOk = !cgnat
                    upnpNote = if (cgnat) "پورت باز شد، اما اینترنت پشت CGNAT قرار دارد ($extIp)"
                    else if (extIp.isNotEmpty()) "پورت عمومی $port با موفقیت باز شد ($extIp)"
                    else "پورت $port روی روتر باز شد"
                }
            } catch (_: Exception) {}
        }

        return NetProbeResult(lan, tun, v6, upnpOk, extIp, cgnat, upnpNote, port, System.currentTimeMillis() - t0)
    }

    private fun tryNatPmp(port: Int, localIp: String): Pair<String, Boolean>? {
        val parts = localIp.split(".")
        if (parts.size != 4) return null
        val gwIp = "${parts[0]}.${parts[1]}.${parts[2]}.1"
        return try {
            DatagramSocket().use { sock ->
                sock.soTimeout = 600
                val gw = InetAddress.getByName(gwIp)
                // Request External IP (op=0)
                val ipReq = byteArrayOf(0, 0)
                sock.send(DatagramPacket(ipReq, ipReq.size, gw, 5351))
                val buf = ByteArray(32)
                val p1 = DatagramPacket(buf, buf.size)
                sock.receive(p1)
                if (p1.length < 12 || buf[1] != 128.toByte()) return null
                val ext = "${buf[8].toInt() and 255}.${buf[9].toInt() and 255}.${buf[10].toInt() and 255}.${buf[11].toInt() and 255}"
                // Map UDP (op=1) and TCP (op=2)
                for (op in byteArrayOf(1, 2)) {
                    val mReq = byteArrayOf(
                        0, op, 0, 0,
                        ((port ushr 8) and 255).toByte(), (port and 255).toByte(),
                        ((port ushr 8) and 255).toByte(), (port and 255).toByte(),
                        0, 0, 0x0E, 0x10
                    )
                    sock.send(DatagramPacket(mReq, mReq.size, gw, 5351))
                }
                Pair(ext, true)
            }
        } catch (_: Exception) { null }
    }

    private fun tryUpnp(port: Int, localIp: String): Pair<String, Boolean>? {
        var location: String? = null
        DatagramSocket().use { sock ->
            sock.soTimeout = 900
            val mcast = InetAddress.getByName("239.255.255.250")
            val msg = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n".toByteArray()
            sock.send(DatagramPacket(msg, msg.size, mcast, 1900))
            val buf = ByteArray(2048)
            val pkt = DatagramPacket(buf, buf.size)
            sock.receive(pkt)
            val txt = String(pkt.data, 0, pkt.length)
            location = Regex("LOCATION:\\s*(\\S+)", RegexOption.IGNORE_CASE).find(txt)?.groupValues?.get(1)?.trim()
        }
        val loc = location ?: return null
        val xml = (URL(loc).openConnection() as HttpURLConnection).run {
            connectTimeout = 1000; readTimeout = 1000
            inputStream.bufferedReader().readText()
        }
        val m = Regex(
            "<serviceType>\\s*(urn:schemas-upnp-org:service:WAN(?:IP|PPP)Connection:\\d+)\\s*</serviceType>.*?<controlURL>\\s*([^<\\s]+)\\s*</controlURL>",
            setOf(RegexOption.DOT_MATCHES_ALL, RegexOption.IGNORE_CASE)
        ).find(xml) ?: return null
        val st = m.groupValues[1].trim()
        val ctrl = URL(URL(loc), m.groupValues[2].trim()).toString()
        val mapBody = "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>" +
            "<u:AddPortMapping xmlns:u=\"$st\"><NewRemoteHost></NewRemoteHost><NewExternalPort>$port</NewExternalPort><NewProtocol>TCP</NewProtocol>" +
            "<NewInternalPort>$port</NewInternalPort><NewInternalClient>$localIp</NewInternalClient><NewEnabled>1</NewEnabled><NewPortMappingDescription>ObsidianPC3</NewPortMappingDescription><NewLeaseDuration>3600</NewLeaseDuration></u:AddPortMapping></s:Body></s:Envelope>"
        soap(ctrl, st, "AddPortMapping", mapBody) ?: return null
        val ipBody = "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>" +
            "<u:GetExternalIPAddress xmlns:u=\"$st\"/></s:Body></s:Envelope>"
        val ipResp = soap(ctrl, st, "GetExternalIPAddress", ipBody) ?: ""
        val ext = Regex("<NewExternalIPAddress>\\s*([^<\\s]+)\\s*</NewExternalIPAddress>", RegexOption.IGNORE_CASE).find(ipResp)?.groupValues?.get(1)?.trim() ?: ""
        return Pair(ext, true)
    }

    private fun soap(url: String, st: String, act: String, body: String): String? {
        return try {
            val c = URL(url).openConnection() as HttpURLConnection
            c.requestMethod = "POST"
            c.connectTimeout = 1000
            c.readTimeout = 1000
            c.doOutput = true
            c.setRequestProperty("Content-Type", "text/xml; charset=\"utf-8\"")
            c.setRequestProperty("SOAPACTION", "\"$st#$act\"")
            c.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            if (c.responseCode in 200..299) c.inputStream.bufferedReader().readText() else null
        } catch (_: Exception) { null }
    }
}
