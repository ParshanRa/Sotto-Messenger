package ir.sotto.messenger.net

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothServerSocket
import android.bluetooth.BluetoothSocket
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.os.ParcelUuid
import ir.sotto.messenger.crypto.Pc3Engine
import ir.sotto.messenger.data.BlindDropRecord
import ir.sotto.messenger.data.ContactRecord
import ir.sotto.messenger.data.LocalStore
import org.json.JSONArray
import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

data class BluetoothPeer(val name: String, val address: String, val seenAt: Long)

/**
 * Obsidian 4.5 Off-Grid Bluetooth Mesh (Total Blackout Survival):
 * Works with ZERO internet, ZERO Wi-Fi router, ZERO SIM card, ZERO Play Services!
 * - BLE Service UUID advertising/scanning discovers nearby Obsidian phones within ~10-40m
 * - Insecure Bluetooth RFCOMM SPP exchanges:
 *   1) Automatic PC3 Contact Handshake (add contacts completely off-grid!)
 *   2) Epidemic Store-Carry-Forward BlindDrops (multi-hop encrypted Persian Ghazal delivery!)
 *   3) Direct PC3 messages while in Bluetooth range!
 */
class OfflineBluetoothMesh(
    private val ctx: Context,
    private val store: LocalStore,
    private val node: PeerNode
) {
    companion object {
        val SPP_UUID: UUID = UUID.fromString("8e7c4829-0b51-4d1a-9f3c-482910000001")
        val BLE_SERVICE_UUID: ParcelUuid = ParcelUuid(UUID.fromString("00004829-0000-1000-8000-00805f9b34fb"))
    }

    private val running = AtomicBoolean(false)
    private var serverSock: BluetoothServerSocket? = null
    private val nearbyBt = ConcurrentHashMap<String, BluetoothPeer>()
    private val lastSyncMs = ConcurrentHashMap<String, Long>()

    @Volatile var statusText: String = "خاموش"; private set
    var onPeersChanged: (() -> Unit)? = null

    private fun getAdapter(): BluetoothAdapter? {
        return try {
            val bm = ctx.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            bm?.adapter
        } catch (_: Exception) { null }
    }

    private val advCallback = object : AdvertiseCallback() {
        override fun onStartSuccess(settingsInEffect: AdvertiseSettings?) {}
        override fun onStartFailure(errorCode: Int) {}
    }

    private val scanCallback = object : ScanCallback() {
        @SuppressLint("MissingPermission")
        override fun onScanResult(callbackType: Int, result: ScanResult?) {
            val dev = result?.device ?: return
            val addr = dev.address ?: return
            val nm = try { dev.name } catch (_: Exception) { null } ?: "آبسیدین بلوتوث (${addr.takeLast(5)})"
            nearbyBt[addr] = BluetoothPeer(nm, addr, System.currentTimeMillis() / 1000L)
            onPeersChanged?.invoke()
            maybeAutoSyncDrops(addr)
        }
    }

    @SuppressLint("MissingPermission")
    fun start() {
        if (!store.prefs.offlineBluetoothMesh) {
            statusText = "غیرفعال در تنظیمات"
            return
        }
        val adapter = getAdapter()
        if (adapter == null || !adapter.isEnabled) {
            statusText = "بلوتوث خاموش است"
            return
        }
        if (!running.compareAndSet(false, true)) return
        statusText = "فعال (آماده مش آفلاین بلوتوث)"

        // 1) Insecure RFCOMM Server loop
        Thread({
            try {
                val ss = adapter.listenUsingInsecureRfcommWithServiceRecord("ObsidianMesh", SPP_UUID)
                serverSock = ss
                while (running.get()) {
                    val sock = try { ss.accept() } catch (_: Exception) { break }
                    Thread({ handleIncomingSocket(sock) }, "obs-bt-rx").apply { isDaemon = true; start() }
                }
            } catch (_: SecurityException) {
                statusText = "نیازمند مجوز بلوتوث"
                running.set(false)
            } catch (_: Exception) {
                if (running.get()) statusText = "بلوتوث در دسترس نیست"
                running.set(false)
            }
        }, "obs-bt-accept").apply { isDaemon = true; start() }

        // 2) BLE Advertise + Scan for nearby Obsidian phones (optional — never fails if unsupported)
        try {
            val adv = adapter.bluetoothLeAdvertiser
            if (adv != null) {
                val settings = AdvertiseSettings.Builder()
                    .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_POWER)
                    .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
                    .setConnectable(true)
                    .build()
                val data = AdvertiseData.Builder()
                    .addServiceUuid(BLE_SERVICE_UUID)
                    .setIncludeDeviceName(false)
                    .build()
                adv.startAdvertising(settings, data, advCallback)
            }
            val scanner = adapter.bluetoothLeScanner
            if (scanner != null) {
                val filter = ScanFilter.Builder().setServiceUuid(BLE_SERVICE_UUID).build()
                val scanSettings = ScanSettings.Builder()
                    .setScanMode(ScanSettings.SCAN_MODE_LOW_POWER)
                    .build()
                scanner.startScan(listOf(filter), scanSettings, scanCallback)
            }
        } catch (_: Exception) {}

        // 3) Include already-paired devices for zero-BLE fallback
        refreshPairedPeers()
    }

    @SuppressLint("MissingPermission")
    fun refreshPairedPeers() {
        val adapter = getAdapter() ?: return
        if (!adapter.isEnabled) return
        try {
            val now = System.currentTimeMillis() / 1000L
            for (d in adapter.bondedDevices) {
                val addr = d.address ?: continue
                if (!nearbyBt.containsKey(addr)) {
                    nearbyBt[addr] = BluetoothPeer("${d.name ?: "دستگاه بلوتوث"} (جفت‌شده)", addr, now)
                }
            }
            onPeersChanged?.invoke()
        } catch (_: Exception) {}
    }

    fun getNearbyBluetoothPeers(): List<BluetoothPeer> {
        val now = System.currentTimeMillis() / 1000L
        return nearbyBt.values.filter { now - it.seenAt <= 90L }
    }

    private fun maybeAutoSyncDrops(address: String) {
        if (store.blindDrops.isEmpty() && store.getPendingOutbox().isEmpty()) return
        val now = System.currentTimeMillis()
        val last = lastSyncMs[address] ?: 0L
        if (now - last < 30_000L) return
        lastSyncMs[address] = now
        Thread({ connectAndExchange(address, addContact = false) }, "obs-bt-sync").apply { isDaemon = true; start() }
    }

    @SuppressLint("MissingPermission")
    fun connectPeerAndAdd(address: String): Result<ContactRecord> {
        return connectAndExchange(address, addContact = true)
    }

    @SuppressLint("MissingPermission")
    private fun connectAndExchange(address: String, addContact: Boolean): Result<ContactRecord> {
        val me = store.me ?: return Result.failure(IllegalStateException("هویت هنوز ساخته نشده است"))
        val adapter = getAdapter() ?: return Result.failure(RuntimeException("بلوتوث در دسترس نیست"))
        if (!adapter.isEnabled) return Result.failure(RuntimeException("لطفاً بلوتوث را روشن کنید"))
        var sock: BluetoothSocket? = null
        return try {
            val dev: BluetoothDevice = adapter.getRemoteDevice(address)
            sock = dev.createInsecureRfcommSocketToServiceRecord(SPP_UUID)
            sock.connect()
            val dout = DataOutputStream(sock.outputStream)
            val din = DataInputStream(sock.inputStream)

            val req = buildSyncEnvelope(me.displayName, addContact)
            writePacket(dout, req.toString().toByteArray(Charsets.UTF_8))

            val respBytes = readPacket(din) ?: return Result.failure(RuntimeException("پاسخ از دستگاه بلوتوث دریافت نشد"))
            val resp = JSONObject(String(respBytes, Charsets.UTF_8))
            val added = applySyncEnvelope(resp, addContact)
            if (added != null) Result.success(added)
            else Result.failure(RuntimeException("کارت هویت در پاسخ بلوتوث یافت نشد"))
        } catch (e: SecurityException) {
            Result.failure(RuntimeException("مجوز بلوتوث داده نشده است"))
        } catch (e: Exception) {
            Result.failure(RuntimeException("اتصال بلوتوث برقرار نشد (مطمئن شوید آبسیدین روی گوشی مقابل باز است)"))
        } finally {
            try { sock?.close() } catch (_: Exception) {}
        }
    }

    private fun handleIncomingSocket(sock: BluetoothSocket) {
        try {
            val din = DataInputStream(sock.inputStream)
            val dout = DataOutputStream(sock.outputStream)
            val reqBytes = readPacket(din) ?: return
            val req = JSONObject(String(reqBytes, Charsets.UTF_8))
            val wantCard = req.optBoolean("add", false)
            // Security: never silently auto-add an unsolicited incoming BLE peer without explicit user action
            applySyncEnvelope(req, false)

            val me = store.me ?: return
            val resp = buildSyncEnvelope(me.displayName, wantCard)
            writePacket(dout, resp.toString().toByteArray(Charsets.UTF_8))
        } catch (_: Exception) {
        } finally {
            try { sock.close() } catch (_: Exception) {}
        }
    }

    private fun buildSyncEnvelope(name: String, includeCard: Boolean): JSONObject {
        val me = store.me!!
        val obj = JSONObject().put("v", 1).put("add", includeCard)
        if (includeCard) {
            obj.put("card", Pc3Engine.exportContactCard(me, node.listenPort, node.lastProbe.allDirectEndpoints()))
        }
        // Bundle all blind drops + pending encrypted Ghazal outbox messages for epidemic off-grid delivery!
        val drops = JSONArray()
        for (d in store.blindDrops.take(25)) {
            drops.put(JSONObject().put("id", d.dropId).put("tag", d.targetTag).put("wire", d.wireText).put("exp", d.expiresAt))
        }
        for (m in store.getPendingOutbox().take(20)) {
            val c = store.findContact(m.peerId) ?: continue
            if (c.isSelf || m.wireText.isEmpty()) continue
            val tag = PeerNode.computeTargetTag(Pc3Engine.fromHex(c.pubHex))
            drops.put(JSONObject().put("id", m.id).put("tag", tag).put("wire", m.wireText).put("exp", System.currentTimeMillis() / 1000L + 48L * 3600L))
        }
        obj.put("drops", drops)
        return obj
    }

    private fun applySyncEnvelope(obj: JSONObject, allowAdd: Boolean): ContactRecord? {
        val me = store.me ?: return null
        var addedContact: ContactRecord? = null
        val cardTxt = obj.optString("card", "")
        if (allowAdd && cardTxt.isNotEmpty()) {
            try {
                val card = Pc3Engine.importContactCard(cardTxt)
                val existed = store.findContact(Pc3Engine.toHex(card.pubKey)) != null
                val c = store.upsertContact(card.pubKey, card.displayName, card.port, card.endpoints)
                if (!existed) node.onContactAdded?.invoke(c)
                addedContact = c
            } catch (_: Exception) {}
        }
        val myTag = PeerNode.computeTargetTag(me.pubKey)
        val drops = obj.optJSONArray("drops")
        if (drops != null) {
            for (i in 0 until drops.length()) {
                val d = drops.optJSONObject(i) ?: continue
                val id = d.optString("id", "")
                val tag = d.optString("tag", "")
                val wire = d.optString("wire", "")
                val exp = d.optLong("exp", System.currentTimeMillis() / 1000L + 48L * 3600L)
                if (wire.isEmpty()) continue
                if (tag == myTag) {
                    // This blind drop is FOR US! Decrypt and deliver into chat!
                    node.importRawGhazalMessage(wire)
                } else if (store.prefs.friendMeshEnabled && id.isNotEmpty() && tag.isNotEmpty()) {
                    // Store-Carry-Forward blindly for another Iranian user!
                    store.addBlindDrop(BlindDropRecord(id, tag, wire, exp))
                }
            }
        }
        return addedContact
    }

    private fun writePacket(dout: DataOutputStream, bytes: ByteArray) {
        dout.writeInt(bytes.size)
        dout.write(bytes)
        dout.flush()
    }

    private fun readPacket(din: DataInputStream): ByteArray? {
        val len = din.readInt()
        if (len <= 0 || len > 4 * 1024 * 1024) return null
        val buf = ByteArray(len)
        din.readFully(buf)
        return buf
    }

    @SuppressLint("MissingPermission")
    fun stop() {
        running.set(false)
        statusText = "خاموش"
        try { serverSock?.close() } catch (_: Exception) {}
        serverSock = null
        try {
            val adapter = getAdapter()
            adapter?.bluetoothLeAdvertiser?.stopAdvertising(advCallback)
            adapter?.bluetoothLeScanner?.stopScan(scanCallback)
        } catch (_: Exception) {}
    }
}
