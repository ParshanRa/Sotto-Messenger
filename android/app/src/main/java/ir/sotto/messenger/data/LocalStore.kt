package ir.sotto.messenger.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import ir.sotto.messenger.crypto.AesGcm
import ir.sotto.messenger.crypto.Identity
import ir.sotto.messenger.crypto.MlKem768
import ir.sotto.messenger.crypto.Pc3Engine
import ir.sotto.messenger.crypto.Pc4SessionState
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec

data class ContactRecord(
    val id: String,
    var name: String,
    val pubHex: String,
    var port: Int = 48291,
    val endpoints: MutableList<String> = mutableListOf(),
    var verified: Boolean = false,
    var keyChangedWarning: Boolean = false,
    var pinned: Boolean = false,
    var muted: Boolean = false,
    var favourite: Boolean = false,
    var archived: Boolean = false,
    var chatType: String = "dm", // "dm" | "group" | "channel"
    var isSelf: Boolean = false,
    var lastSeen: Long = 0L,
    var unread: Int = 0,
    var bio: String = "",
    var avatarB64: String = "",
    var pc4: Pc4SessionState = Pc4SessionState()
)

data class MessageRecord(
    val id: String,
    val peerId: String,
    val fromMe: Boolean,
    val kind: String, // text, image, voice, file, intro
    val body: String = "",
    val fileName: String = "",
    val mime: String = "",
    val localPath: String = "",
    val fileSize: Long = 0L,
    val durationSec: Int = 0,
    val wireText: String = "",
    val timestamp: Long = System.currentTimeMillis() / 1000L,
    var delivered: Boolean = false,
    var acked: Boolean = false,
    var read: Boolean = false,
    var relayedToMesh: Boolean = false,
    val reaction: String = "",
    val replyToId: String = "",
    val replyToSender: String = "",
    val replyToBody: String = "",
    val starred: Boolean = false,
    val pinned: Boolean = false,
    val edited: Boolean = false,
    val deleted: Boolean = false,
    val introPubHex: String = "",
    val introName: String = "",
    val introPort: Int = 48291,
    val introEndpoints: String = ""
)

data class BlindDropRecord(
    val dropId: String,
    val targetTag: String,
    val wireText: String,
    val expiresAt: Long
)

data class UserPrefs(
    var theme: String = "sotto_dark",
    var accentHex: String = "#00A884",
    var bubbleRadius: Int = 10,
    var compactMode: Boolean = false,
    var lockPin: String = "",
    var lockAuxHex: String = Pc3Engine.toHex(AesGcm.randomBytes(64)),
    var listenPort: Int = 48291,
    var homeNodeMode: Boolean = false,
    var friendMeshEnabled: Boolean = true,
    var bridgeHost: String = "",
    var bridgeSecret: String = "",
    var manualPublicAddress: String = "",
    var dhtEnabled: Boolean = true,
    var allowPrivateTunnel: Boolean = false,
    var volunteerRelayMode: Boolean = false,
    var offlineBluetoothMesh: Boolean = true,
    var blindRelaysEnabled: Boolean = true,
    var customRelays: String = "",
    var bio: String = "در دسترس روی سوتو",
    var avatarB64: String = "",
    var shakeToConnectEnabled: Boolean = false,
    var language: String = "fa", // "fa" | "en"
    var persistentOfflineBg: Boolean = true, // ON by default (silent IMPORTANCE_MIN deferred) for instant notifications!
    var biometricUnlockEnabled: Boolean = false
)

class LocalStore(context: Context) {
    private val dir = File(context.filesDir, "obsidian_vault").apply { mkdirs() }
    val mediaDir = File(dir, "media").apply { mkdirs() }
    private val vaultFile = File(dir, "vault.pc3")
    private val keyFile = File(dir, "vault.key")
    private val lock = Any()
    private var vaultKey: ByteArray? = null
    var vaultKeyError: String? = null
        private set

    var me: Identity? = null
        private set
    var prefs = UserPrefs()
    val contacts = mutableListOf<ContactRecord>()
    val messages = mutableListOf<MessageRecord>()
    val blindDrops = mutableListOf<BlindDropRecord>()
    val oneTimeTokens = mutableListOf<String>()
    val peerCache = mutableListOf<String>()
    private val seenPc3Hashes = LinkedHashSet<String>()

    private val ksMagic = byteArrayOf(0x4F, 0x42, 0x4B, 0x53) // "OBKS"
    private val ksAlias = "obsidian_vault_wrap_v1"

    private fun getOrCreateKeystoreKey(): SecretKey? {
        return try {
            val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            (ks.getKey(ksAlias, null) as? SecretKey) ?: run {
                val kg = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
                val spec = KeyGenParameterSpec.Builder(
                    ksAlias,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
                )
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build()
                kg.init(spec)
                kg.generateKey()
            }
        } catch (_: Exception) { null }
    }

    private fun saveKeyKeystore(rawKey: ByteArray): Boolean {
        return try {
            val sk = getOrCreateKeystoreKey()
            if (sk == null) {
                vaultKeyError = "Android Keystore در دسترس نیست؛ کلید خزانه ذخیره نشد."
                return false
            }
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, sk)
            val iv = cipher.iv
            val ct = cipher.doFinal(rawKey)
            val out = ByteArray(4 + 1 + iv.size + ct.size)
            System.arraycopy(ksMagic, 0, out, 0, 4)
            out[4] = iv.size.toByte()
            System.arraycopy(iv, 0, out, 5, iv.size)
            System.arraycopy(ct, 0, out, 5 + iv.size, ct.size)
            val tmp = File(keyFile.absolutePath + ".tmp")
            tmp.writeBytes(out)
            tmp.renameTo(keyFile)
            true
        } catch (e: Exception) {
            // Fail-closed: NEVER fall back to writing a raw unprotected key on disk!
            vaultKeyError = "خطا در محافظت Keystore از کلید خزانه: ${e.message}"
            false
        }
    }

    private fun loadOrInitKey(): ByteArray? {
        vaultKeyError = null
        if (keyFile.exists()) {
            val raw = keyFile.readBytes()
            if (raw.size > 16 && raw[0] == ksMagic[0] && raw[1] == ksMagic[1] && raw[2] == ksMagic[2] && raw[3] == ksMagic[3]) {
                try {
                    val ivLen = raw[4].toInt() and 0xFF
                    if (ivLen in 12..16 && raw.size > 5 + ivLen) {
                        val iv = raw.copyOfRange(5, 5 + ivLen)
                        val ct = raw.copyOfRange(5 + ivLen, raw.size)
                        val sk = getOrCreateKeystoreKey()
                        if (sk != null) {
                            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                            cipher.init(Cipher.DECRYPT_MODE, sk, GCMParameterSpec(128, iv))
                            val pt = cipher.doFinal(ct)
                            if (pt.size == 32) return pt
                        }
                    }
                } catch (_: Exception) {}
                // Fail-closed: DO NOT overwrite existing vault or generate a new key!
                vaultKeyError = "کلید رمزنگاری این دستگاه با خزانه هم‌خوانی ندارد؛ فایل‌های خزانه دست‌نخورده حفظ شدند."
                return null
            }
            if (raw.size == 32) {
                // Seamless auto-migration from legacy raw vault.key to Android Keystore
                return if (saveKeyKeystore(raw)) raw else null
            }
            vaultKeyError = "فایل کلید خزانه خراب است؛ فایل‌های خزانه دست‌نخورده حفظ شدند."
            return null
        }
        if (vaultFile.exists()) {
            vaultKeyError = "فایل کلید خزانه یافت نشد؛ خزانهٔ فعلی برای جلوگیری از حذف اطلاعات دست‌نخورده ماند."
            return null
        }
        val fresh = AesGcm.randomBytes(32)
        return if (saveKeyKeystore(fresh)) fresh else null
    }

    fun backupAndResetCorruptVault(): Boolean = synchronized(lock) {
        try {
            val stamp = java.text.SimpleDateFormat("yyyyMMdd-HHmmss", java.util.Locale.US).format(java.util.Date())
            if (vaultFile.exists()) vaultFile.renameTo(File(vaultFile.absolutePath + ".bak-$stamp"))
            if (keyFile.exists()) keyFile.renameTo(File(keyFile.absolutePath + ".bak-$stamp"))
            vaultKeyError = null
            me = null
            contacts.clear()
            messages.clear()
            blindDrops.clear()
            oneTimeTokens.clear()
            peerCache.clear()
            val fresh = AesGcm.randomBytes(32)
            if (!saveKeyKeystore(fresh)) { vaultKey = null; return false }
            vaultKey = fresh
            true
        } catch (e: Exception) {
            vaultKeyError = e.message
            false
        }
    }

    val hasLockPin: Boolean get() = prefs.lockPin.isNotBlank()

    fun setPin(plainPin: String) = synchronized(lock) {
        val trimmed = plainPin.trim()
        if (trimmed.isEmpty()) {
            prefs.lockPin = ""
            prefs.lockAuxHex = Pc3Engine.toHex(AesGcm.randomBytes(64))
        } else {
            val salt = AesGcm.randomBytes(16)
            val spec = PBEKeySpec(trimmed.toCharArray(), salt, 60000, 256)
            val dk = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
            prefs.lockPin = "pbkdf2\$v1\$${Pc3Engine.toHex(salt)}\$${Pc3Engine.toHex(dk)}"
            if (prefs.lockAuxHex.length != 128) prefs.lockAuxHex = Pc3Engine.toHex(AesGcm.randomBytes(64))
        }
        saveLocked()
    }

    fun setWipePin(currentNormalPin: String, newWipePin: String): String? = synchronized(lock) {
        if (!hasLockPin) return "ابتدا باید رمز ورود اصلی را تنظیم کنید."
        if (!verifyPin(currentNormalPin)) return "رمز ورود اصلی اشتباه است."
        val w = newWipePin.trim()
        if (w.length < 4) return "رمز نابودی باید حداقل ۴ رقم/کاراکتر باشد."
        if (verifyPin(w)) return "رمز نابودی نمی‌تواند با رمز ورود اصلی یکسان باشد."
        val salt = AesGcm.randomBytes(16)
        val spec = PBEKeySpec(w.toCharArray(), salt, 60000, 256)
        val dk = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        val pad = AesGcm.randomBytes(16)
        val blob = ByteArray(64)
        System.arraycopy(salt, 0, blob, 0, 16)
        System.arraycopy(dk, 0, blob, 16, 32)
        System.arraycopy(pad, 0, blob, 48, 16)
        prefs.lockAuxHex = Pc3Engine.toHex(blob)
        saveLocked()
        null
    }

    fun clearWipePin(currentNormalPin: String): String? = synchronized(lock) {
        if (!hasLockPin) return "رمز ورود اصلی تنظیم نشده است."
        if (!verifyPin(currentNormalPin)) return "رمز ورود اصلی اشتباه است."
        prefs.lockAuxHex = Pc3Engine.toHex(AesGcm.randomBytes(64))
        saveLocked()
        null
    }

    /** Returns 1=NormalUnlock, 2=EmergencyWipe, 0=Invalid. */
    fun checkPinOrWipe(candidate: String): Int {
        if (verifyPin(candidate)) return 1
        val aux = prefs.lockAuxHex.trim()
        val cand = candidate.trim()
        if (aux.length == 128 && cand.isNotEmpty()) {
            try {
                val raw = Pc3Engine.fromHex(aux)
                if (raw.size == 64) {
                    val salt = raw.copyOfRange(0, 16)
                    val expected = raw.copyOfRange(16, 48)
                    val spec = PBEKeySpec(cand.toCharArray(), salt, 60000, 256)
                    val actual = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
                    if (MessageDigest.isEqual(actual, expected)) return 2
                }
            } catch (_: Exception) {}
        }
        return 0
    }

    private fun secureWipeFile(f: File) {
        try {
            if (!f.exists() || !f.isFile) return
            val len = f.length()
            if (len in 1..(128L * 1024 * 1024)) {
                java.io.RandomAccessFile(f, "rw").use { raf ->
                    val zeros = ByteArray(minOf(65536L, len).toInt())
                    var rem = len
                    while (rem > 0) {
                        val chunk = minOf(zeros.size.toLong(), rem).toInt()
                        raf.write(zeros, 0, chunk)
                        rem -= chunk
                    }
                }
            }
            f.delete()
        } catch (_: Exception) { try { f.delete() } catch (_: Exception) {} }
    }

    fun executeEmergencyWipe() = synchronized(lock) {
        try {
            mediaDir.listFiles()?.forEach { secureWipeFile(it) }
            val parent = vaultFile.parentFile
            parent?.listFiles()?.forEach { f ->
                if (f.isFile && (f.name.startsWith("vault") || f.name.endsWith(".tmp") || f.name.endsWith(".bak")))
                    secureWipeFile(f)
            }
            File(mediaDir.parentFile ?: mediaDir, "sotto_view").listFiles()?.forEach { secureWipeFile(it) }
        } catch (_: Exception) {}
        me = null
        prefs = UserPrefs()
        contacts.clear()
        messages.clear()
        blindDrops.clear()
        oneTimeTokens.clear()
        peerCache.clear()
        seenPc3Hashes.clear()
        vaultKeyError = null
        vaultKey = null
        mediaDir.mkdirs()
        val fresh = AesGcm.randomBytes(32)
        if (saveKeyKeystore(fresh)) vaultKey = fresh
    }

    fun verifyPin(candidate: String): Boolean {
        val stored = prefs.lockPin.trim()
        if (stored.isEmpty()) return true
        val cand = candidate.trim()
        if (stored.startsWith("pbkdf2\$v1\$")) {
            val parts = stored.split('$')
            if (parts.size != 4) return false
            return try {
                val salt = Pc3Engine.fromHex(parts[2])
                val expected = Pc3Engine.fromHex(parts[3])
                val spec = PBEKeySpec(cand.toCharArray(), salt, 60000, expected.size * 8)
                val actual = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
                MessageDigest.isEqual(actual, expected)
            } catch (_: Exception) { false }
        }
        if (cand == stored) {
            setPin(cand)
            return true
        }
        return false
    }

    private fun tryDeleteMediaFileLocked(path: String) {
        if (path.isBlank()) return
        try {
            val f = File(path).canonicalFile
            val root = mediaDir.canonicalFile
            if (!f.path.startsWith(root.path)) return
            if (messages.any { it.localPath.isNotBlank() && File(it.localPath).canonicalPath == f.path }) return
            if (f.exists()) {
                try {
                    val len = f.length()
                    if (len in 1..(64L * 1024 * 1024)) {
                        java.io.RandomAccessFile(f, "rw").use { raf ->
                            val zeros = ByteArray(minOf(65536L, len).toInt())
                            var rem = len
                            while (rem > 0) {
                                val chunk = minOf(zeros.size.toLong(), rem).toInt()
                                raf.write(zeros, 0, chunk)
                                rem -= chunk
                            }
                        }
                    }
                } catch (_: Exception) {}
                f.delete()
            }
        } catch (_: Exception) {}
    }

    init {
        vaultKey = loadOrInitKey()
        load()
    }

    val hasIdentity: Boolean get() = me != null

    fun initIdentity(name: String) = synchronized(lock) {
        me = Pc3Engine.createIdentity(name)
        ensureSelfContact()
        saveLocked()
    }

    fun updateDisplayName(name: String) = synchronized(lock) {
        me?.let { it.displayName = name.trim().ifEmpty { it.displayName } }
        saveLocked()
    }

    fun updateProfile(name: String, bio: String?, avatarB64: String?) = synchronized(lock) {
        if (name.isNotBlank()) me?.let { it.displayName = name.trim() }
        if (bio != null) prefs.bio = bio.trim()
        if (avatarB64 != null) prefs.avatarB64 = avatarB64
        saveLocked()
    }

    fun updateContactProfile(peerId: String, name: String?, bio: String?, avatarB64: String?) = synchronized(lock) {
        val c = contacts.firstOrNull { it.id == peerId } ?: return
        var changed = false
        if (!name.isNullOrBlank() && !c.isSelf && c.name != name.trim()) { c.name = name.trim(); changed = true }
        if (bio != null && c.bio != bio) { c.bio = bio; changed = true }
        if (!avatarB64.isNullOrEmpty() && c.avatarB64 != avatarB64) { c.avatarB64 = avatarB64; changed = true }
        if (changed) saveLocked()
    }

    private fun ensureSelfContact() {
        val m = me ?: return
        val myId = Pc3Engine.toHex(m.pubKey)
        if (contacts.none { it.isSelf || it.id == myId }) {
            contacts.add(
                0,
                ContactRecord(
                    id = myId, name = "یادداشت‌های امن من", pubHex = myId,
                    isSelf = true, verified = true, lastSeen = System.currentTimeMillis() / 1000L
                )
            )
        }
    }

    fun upsertContact(pubKey: ByteArray, name: String, port: Int, eps: List<String>): ContactRecord = synchronized(lock) {
        val id = Pc3Engine.toHex(pubKey)
        var c = contacts.firstOrNull { it.id == id }
        if (c == null) {
            c = ContactRecord(
                id = id,
                name = name.trim().ifEmpty { if (prefs.language == "en") "Contact ${id.take(6)}" else "مخاطب ${id.take(6)}" },
                pubHex = id,
                port = if (port > 0) port else 48291,
                isSelf = me?.let { Pc3Engine.toHex(it.pubKey) == id } ?: false
            )
            contacts.add(c)
        } else {
            if (name.isNotBlank() && !c.isSelf) c.name = name.trim()
            if (port > 0) c.port = port
        }
        for (ep in eps) {
            val clean = ep.trim()
            if (clean.isNotEmpty() && !c.endpoints.contains(clean)) c.endpoints.add(clean)
        }
        c.lastSeen = System.currentTimeMillis() / 1000L
        saveLocked()
        c
    }

    fun findContact(peerId: String?): ContactRecord? = synchronized(lock) {
        if (peerId == null) null else contacts.firstOrNull { it.id == peerId }
    }

    fun getOrCreatePc4State(peerId: String?): Pc4SessionState? = synchronized(lock) {
        if (peerId == null) null else contacts.firstOrNull { it.id == peerId }?.pc4
    }

    fun deleteContact(peerId: String): Boolean = synchronized(lock) {
        val target = contacts.firstOrNull { it.id == peerId } ?: return false
        if (target.isSelf) return false
        val oldPaths = messages.filter { it.peerId == peerId && it.localPath.isNotBlank() }.map { it.localPath }
        contacts.remove(target)
        messages.removeAll { it.peerId == peerId }
        oldPaths.forEach { tryDeleteMediaFileLocked(it) }
        saveLocked()
        true
    }

    fun addMessage(m: MessageRecord): Boolean = synchronized(lock) {
        val idx = messages.indexOfFirst { it.id == m.id }
        if (idx >= 0) {
            val ex = messages[idx]
            if ((m.delivered && !ex.delivered) || (m.acked && !ex.acked) || (m.read && !ex.read)) {
                messages[idx] = ex.copy(
                    delivered = ex.delivered || m.delivered,
                    acked = ex.acked || m.acked,
                    read = ex.read || m.read
                )
                saveLocked()
            }
            return false
        }
        var toAdd = m
        if (!m.fromMe) {
            val lastTs = messages.lastOrNull { it.peerId == m.peerId }?.timestamp ?: 0L
            if (lastTs > 0L && m.timestamp <= lastTs) {
                val nowSec = System.currentTimeMillis() / 1000L
                toAdd = m.copy(timestamp = maxOf(nowSec, lastTs + 1L))
            }
        }
        messages.add(toAdd)
        saveLocked()
        true
    }

    fun getPendingOutbox(peerId: String? = null): List<MessageRecord> = synchronized(lock) {
        messages.filter { it.fromMe && !it.delivered && it.wireText.isNotEmpty() && (peerId == null || it.peerId == peerId) }
    }

    fun markDelivered(msgId: String) = synchronized(lock) {
        val idx = messages.indexOfFirst { it.id == msgId }
        if (idx >= 0 && !messages[idx].delivered) {
            messages[idx] = messages[idx].copy(delivered = true)
            saveLocked()
        }
    }

    fun markAcked(msgId: String) = synchronized(lock) {
        val idx = messages.indexOfFirst { it.id == msgId }
        if (idx >= 0 && (!messages[idx].delivered || !messages[idx].acked)) {
            messages[idx] = messages[idx].copy(delivered = true, acked = true)
            saveLocked()
        }
    }

    fun markRead(msgId: String) = synchronized(lock) {
        val idx = messages.indexOfFirst { it.id == msgId }
        if (idx >= 0 && (!messages[idx].delivered || !messages[idx].acked || !messages[idx].read)) {
            messages[idx] = messages[idx].copy(delivered = true, acked = true, read = true)
            saveLocked()
        }
    }

    fun markAllSentReadForPeer(peerId: String) = synchronized(lock) {
        var changed = false
        for (i in messages.indices) {
            val m = messages[i]
            if (m.peerId == peerId && m.fromMe && (!m.delivered || !m.acked || !m.read)) {
                messages[i] = m.copy(delivered = true, acked = true, read = true)
                changed = true
            }
        }
        if (changed) saveLocked()
    }

    fun incrementUnread(peerId: String) = synchronized(lock) {
        val c = contacts.firstOrNull { it.id == peerId } ?: return
        if (!c.isSelf) {
            c.unread++
            saveLocked()
        }
    }

    fun updateContactLastSeen(peerId: String, tsSec: Long) = synchronized(lock) {
        val c = contacts.firstOrNull { it.id == peerId } ?: return
        if (tsSec > c.lastSeen) {
            c.lastSeen = tsSec
            saveLocked()
        }
    }

    fun createLocalGroupOrChannel(name: String, type: String): ContactRecord = synchronized(lock) {
        val cleanType = if (type == "channel") "channel" else "group"
        val rnd = Pc3Engine.toHex(AesGcm.randomBytes(32))
        val c = ContactRecord(
            id = rnd,
            name = name.trim().ifEmpty { if (cleanType == "channel") "کانال جدید" else "گروه جدید" },
            pubHex = rnd,
            chatType = cleanType,
            lastSeen = System.currentTimeMillis() / 1000L
        )
        contacts.add(c)
        saveLocked()
        c
    }

    fun markRelayed(msgId: String) = synchronized(lock) {
        val idx = messages.indexOfFirst { it.id == msgId }
        if (idx >= 0 && !messages[idx].relayedToMesh) {
            messages[idx] = messages[idx].copy(relayedToMesh = true)
            saveLocked()
        }
    }

    fun removeMessage(msgId: String): Boolean = synchronized(lock) {
        val oldPaths = messages.filter { it.id == msgId && it.localPath.isNotBlank() }.map { it.localPath }
        val removed = messages.removeAll { it.id == msgId }
        oldPaths.forEach { tryDeleteMediaFileLocked(it) }
        if (removed) saveLocked()
        removed
    }

    fun setMessageReaction(msgId: String, emoji: String) = synchronized(lock) {
        val idx = messages.indexOfFirst { it.id == msgId }
        if (idx >= 0) {
            messages[idx] = messages[idx].copy(reaction = emoji)
            saveLocked()
        }
    }

    fun editMessageBody(msgId: String, newBody: String) = synchronized(lock) {
        val idx = messages.indexOfFirst { it.id == msgId }
        if (idx >= 0) {
            messages[idx] = messages[idx].copy(body = newBody, wireText = "", edited = true)
            saveLocked()
        }
    }

    fun markMessageDeletedForEveryone(msgId: String) = synchronized(lock) {
        val idx = messages.indexOfFirst { it.id == msgId }
        if (idx >= 0) {
            val oldPath = messages[idx].localPath
            messages.removeAt(idx)
            tryDeleteMediaFileLocked(oldPath)
            saveLocked()
        }
    }

    fun toggleMessageStar(msgId: String) = synchronized(lock) {
        val idx = messages.indexOfFirst { it.id == msgId }
        if (idx >= 0) {
            messages[idx] = messages[idx].copy(starred = !messages[idx].starred)
            saveLocked()
        }
    }

    fun toggleMessagePin(msgId: String) = synchronized(lock) {
        val idx = messages.indexOfFirst { it.id == msgId }
        if (idx >= 0) {
            val peer = messages[idx].peerId
            val nextPin = !messages[idx].pinned
            for (i in messages.indices) {
                if (messages[i].peerId == peer && messages[i].pinned) {
                    messages[i] = messages[i].copy(pinned = false)
                }
            }
            messages[idx] = messages[idx].copy(pinned = nextPin)
            saveLocked()
        }
    }

    fun toggleContactPin(peerId: String) = synchronized(lock) {
        val c = contacts.firstOrNull { it.id == peerId } ?: return
        c.pinned = !c.pinned
        saveLocked()
    }

    fun toggleContactMute(peerId: String) = synchronized(lock) {
        val c = contacts.firstOrNull { it.id == peerId } ?: return
        c.muted = !c.muted
        saveLocked()
    }

    fun toggleContactFavourite(peerId: String) = synchronized(lock) {
        val c = contacts.firstOrNull { it.id == peerId } ?: return
        c.favourite = !c.favourite
        saveLocked()
    }

    fun toggleContactArchived(peerId: String) = synchronized(lock) {
        val c = contacts.firstOrNull { it.id == peerId } ?: return
        c.archived = !c.archived
        if (c.archived) c.pinned = false
        saveLocked()
    }

    fun toggleContactUnread(peerId: String) = synchronized(lock) {
        val c = contacts.firstOrNull { it.id == peerId } ?: return
        c.unread = if (c.unread > 0) 0 else 1
        saveLocked()
    }

    fun clearChatMessages(peerId: String) = synchronized(lock) {
        val oldPaths = messages.filter { it.peerId == peerId && it.localPath.isNotBlank() }.map { it.localPath }
        val removed = messages.removeAll { it.peerId == peerId }
        oldPaths.forEach { tryDeleteMediaFileLocked(it) }
        val c = contacts.firstOrNull { it.id == peerId }
        if (c != null) c.unread = 0
        if (removed || c != null) saveLocked()
    }

    fun createOneTimeToken(): String = synchronized(lock) {
        val now = System.currentTimeMillis() / 1000L
        val exp = now + 86400L // 24-hour expiry
        val tok = Pc3Engine.toHex(AesGcm.randomBytes(16)) // 128-bit burn token
        pruneExpiredTokensLocked(now)
        oneTimeTokens.add("$tok:$exp")
        while (oneTimeTokens.size > 20) oneTimeTokens.removeAt(0)
        saveLocked()
        tok
    }

    private fun pruneExpiredTokensLocked(nowSec: Long) {
        oneTimeTokens.removeAll { entry ->
            val sep = entry.indexOf(':')
            if (sep > 0) {
                val exp = entry.substring(sep + 1).toLongOrNull() ?: 0L
                exp in 1 until nowSec
            } else false
        }
    }

    fun consumeOneTimeToken(tok: String): Boolean = synchronized(lock) {
        val clean = tok.trim().lowercase()
        // Strict full 128-bit (32 hex chars) burn token required — no 8-char prefix accepted!
        if (clean.length != 32) return false
        val cleanB = clean.toByteArray(Charsets.US_ASCII)
        val now = System.currentTimeMillis() / 1000L
        pruneExpiredTokensLocked(now)
        val idx = oneTimeTokens.indexOfFirst { entry ->
            val sep = entry.indexOf(':')
            val raw = (if (sep > 0) entry.substring(0, sep) else entry).lowercase()
            raw.length == 32 && AesGcm.constantTimeEquals(raw.toByteArray(Charsets.US_ASCII), cleanB)
        }
        if (idx < 0) return false
        oneTimeTokens.removeAt(idx)
        saveLocked()
        true
    }

    fun checkAndRecordPc3Hash(hash: String): Boolean = synchronized(lock) {
        if (hash.isEmpty()) return false
        if (!seenPc3Hashes.add(hash)) return true
        while (seenPc3Hashes.size > 2000) {
            val it = seenPc3Hashes.iterator()
            if (it.hasNext()) { it.next(); it.remove() } else break
        }
        saveLocked()
        false
    }

    fun acknowledgeKeyChange(peerId: String) = synchronized(lock) {
        val c = contacts.firstOrNull { it.id == peerId } ?: return
        if (c.keyChangedWarning) {
            c.keyChangedWarning = false
            saveLocked()
        }
    }

    fun addBlindDrop(drop: BlindDropRecord) = synchronized(lock) {
        val now = System.currentTimeMillis() / 1000L
        blindDrops.removeAll { it.expiresAt <= now }
        if (blindDrops.any { it.dropId == drop.dropId }) return
        blindDrops.add(drop)
        if (blindDrops.size > 200) blindDrops.removeAt(0)
        saveLocked()
    }

    fun takeBlindDropsForTag(tagHex: String): List<BlindDropRecord> = synchronized(lock) {
        val now = System.currentTimeMillis() / 1000L
        blindDrops.removeAll { it.expiresAt <= now }
        val matched = blindDrops.filter { it.targetTag.equals(tagHex, ignoreCase = true) }
        if (matched.isNotEmpty()) {
            blindDrops.removeAll { it.targetTag.equals(tagHex, ignoreCase = true) }
            saveLocked()
        }
        matched
    }

    fun getMessages(peerId: String): List<MessageRecord> = synchronized(lock) {
        messages.filter { it.peerId == peerId }
    }

    fun getLastMessage(peerId: String): MessageRecord? = synchronized(lock) {
        messages.lastOrNull { it.peerId == peerId }
    }

    fun getRecentMessageIds(peerId: String, maxCount: Int = 80): List<String> =
        getMessages(peerId).takeLast(maxCount).map { it.id }

    fun getSentMessagesMissingFrom(peerId: String, remoteIds: Set<String>, maxCount: Int = 35): List<MessageRecord> =
        getMessages(peerId).takeLast(80).filter { it.fromMe && it.wireText.isNotEmpty() && !remoteIds.contains(it.id) }.take(maxCount)

    private val mediaMagic = byteArrayOf(0x53, 0x45, 0x4E, 0x43) // "SENC"
    private val mediaSalt = "SOTTO-MEDIA-V1".toByteArray(Charsets.UTF_8)
    private val mediaInfo = "file-enc".toByteArray(Charsets.UTF_8)

    private fun deriveMediaKey(): ByteArray? {
        val k = vaultKey ?: return null
        return AesGcm.hkdfSha256(k, mediaSalt, mediaInfo, 32)
    }

    fun saveMediaFile(fileName: String, bytes: ByteArray): String {
        val safe = fileName.replace(Regex("[\\\\/:*?\"<>|]"), "_").take(80).ifEmpty { "file.bin" }
        val f = File(mediaDir, "${System.currentTimeMillis()}_${safe}.senc")
        val mk = deriveMediaKey()
        if (mk != null) {
            val nonce = AesGcm.randomBytes(12)
            val ct = AesGcm.seal(mk, nonce, bytes, mediaSalt)
            val blob = ByteArray(4 + 12 + ct.size)
            System.arraycopy(mediaMagic, 0, blob, 0, 4)
            System.arraycopy(nonce, 0, blob, 4, 12)
            System.arraycopy(ct, 0, blob, 16, ct.size)
            f.writeBytes(blob)
            return f.absolutePath
        }
        f.writeBytes(bytes)
        return f.absolutePath
    }

    fun readMediaBytes(localPath: String): ByteArray? {
        if (localPath.isBlank()) return null
        val f = File(localPath)
        if (!f.exists()) return null
        val raw = f.readBytes()
        if (raw.size >= 32 && raw[0] == mediaMagic[0] && raw[1] == mediaMagic[1] && raw[2] == mediaMagic[2] && raw[3] == mediaMagic[3]) {
            val mk = deriveMediaKey() ?: return null
            return AesGcm.open(mk, raw.copyOfRange(4, 16), raw.copyOfRange(16, raw.size), mediaSalt)
        }
        return raw
    }

    fun materializeTempMedia(localPath: String, originalName: String = ""): File? {
        val pt = readMediaBytes(localPath) ?: return null
        val dir = File(mediaDir.parentFile ?: mediaDir, "sotto_view").apply { mkdirs() }
        val base = originalName.ifBlank { File(localPath).name }.removeSuffix(".senc")
            .replace(Regex("[\\\\/:*?\"<>|]"), "_").take(80).ifEmpty { "media.bin" }
        val out = File(dir, "${System.currentTimeMillis()}_$base")
        out.writeBytes(pt)
        return out
    }

    fun save() = synchronized(lock) { saveLocked() }

    private fun saveLocked() {
        val key = vaultKey ?: return
        if (vaultKeyError != null) return
        val root = JSONObject()
        me?.let {
            it.ensurePqKeys()
            root.put("name", it.displayName)
            root.put("priv", Pc3Engine.toHex(it.privKey))
            root.put("pub", Pc3Engine.toHex(it.pubKey))
            root.put("pqSeed", Pc3Engine.toHex(it.pqSeed))
        }
        root.put(
            "prefs",
            JSONObject()
                .put("theme", prefs.theme)
                .put("accent", prefs.accentHex)
                .put("radius", prefs.bubbleRadius)
                .put("compact", prefs.compactMode)
                .put("pin", prefs.lockPin)
                .put("kAux", prefs.lockAuxHex)
                .put("port", prefs.listenPort)
                .put("homeNode", prefs.homeNodeMode)
                .put("friendMesh", prefs.friendMeshEnabled)
                .put("bridgeHost", prefs.bridgeHost)
                .put("bridgeSecret", prefs.bridgeSecret)
                .put("manualPub", prefs.manualPublicAddress)
                .put("dht", prefs.dhtEnabled)
                .put("privTun", prefs.allowPrivateTunnel)
                .put("volRelay", prefs.volunteerRelayMode)
                .put("btMesh", prefs.offlineBluetoothMesh)
                .put("blindRelays", prefs.blindRelaysEnabled)
                .put("customRelays", prefs.customRelays)
                .put("bio", prefs.bio)
                .put("avatarB64", prefs.avatarB64)
                .put("shakeEn", prefs.shakeToConnectEnabled)
                .put("lang", prefs.language)
                .put("persistBg", prefs.persistentOfflineBg)
                .put("bioLock", prefs.biometricUnlockEnabled)
        )
        val cArr = JSONArray()
        for (c in contacts) {
            val eps = JSONArray()
            c.endpoints.forEach { eps.put(it) }
            cArr.put(
                JSONObject()
                    .put("id", c.id).put("name", c.name).put("pub", c.pubHex).put("port", c.port)
                    .put("eps", eps).put("ver", c.verified).put("pin", c.pinned).put("mute", c.muted)
                    .put("fav", c.favourite).put("arch", c.archived).put("ctype", c.chatType).put("self", c.isSelf)
                    .put("seen", c.lastSeen).put("unread", c.unread)
                    .put("bio", c.bio).put("avatarB64", c.avatarB64)
                    .put("pc4", c.pc4.toJson())
            )
        }
        root.put("contacts", cArr)

        val mArr = JSONArray()
        for (m in messages) {
            mArr.put(
                JSONObject()
                    .put("id", m.id).put("peer", m.peerId).put("me", m.fromMe).put("kind", m.kind)
                    .put("body", m.body).put("fn", m.fileName).put("mime", m.mime).put("path", m.localPath)
                    .put("sz", m.fileSize).put("dur", m.durationSec).put("wire", m.wireText)
                    .put("ts", m.timestamp).put("dlv", m.delivered).put("ack", m.acked).put("rd", m.read).put("relayed", m.relayedToMesh)
                    .put("react", m.reaction).put("rid", m.replyToId).put("rsnd", m.replyToSender).put("rbdy", m.replyToBody)
                    .put("star", m.starred).put("mpin", m.pinned).put("edt", m.edited).put("del", m.deleted)
                    .put("ipub", m.introPubHex).put("iname", m.introName)
                    .put("iport", m.introPort).put("ieps", m.introEndpoints)
            )
        }
        root.put("messages", mArr)

        val dArr = JSONArray()
        for (d in blindDrops) {
            dArr.put(
                JSONObject()
                    .put("id", d.dropId).put("tag", d.targetTag)
                    .put("wire", d.wireText).put("exp", d.expiresAt)
            )
        }
        root.put("drops", dArr)

        val tArr = JSONArray()
        oneTimeTokens.forEach { tArr.put(it) }
        root.put("otTokens", tArr)

        val pArr = JSONArray()
        peerCache.take(80).forEach { pArr.put(it) }
        root.put("peerCache", pArr)

        val pc3Arr = JSONArray()
        seenPc3Hashes.forEach { pc3Arr.put(it) }
        root.put("seenPc3", pc3Arr)

        val pt = root.toString().toByteArray(Charsets.UTF_8)
        val nonce = AesGcm.randomBytes(12)
        val ct = AesGcm.seal(key, nonce, pt, "OBSIDIAN-VAULT-V1".toByteArray())
        val blob = ByteArray(12 + ct.size)
        System.arraycopy(nonce, 0, blob, 0, 12)
        System.arraycopy(ct, 0, blob, 12, ct.size)
        val tmp = File(vaultFile.absolutePath + ".tmp")
        tmp.writeBytes(blob)
        tmp.renameTo(vaultFile)
    }

    private fun load() {
        val key = vaultKey ?: return
        if (vaultKeyError != null) return
        if (!vaultFile.exists()) return
        try {
            val blob = vaultFile.readBytes()
            if (blob.size < 28) return
            val pt = AesGcm.open(key, blob.copyOfRange(0, 12), blob.copyOfRange(12, blob.size), "OBSIDIAN-VAULT-V1".toByteArray())
            if (pt == null) {
                vaultKeyError = "رمزگشایی خزانه ناموفق بود؛ کلید خزانه با فایل vault.pc3 هم‌خوانی ندارد. فایل‌های خزانه دست‌نخورده حفظ شدند."
                return
            }
            val root = JSONObject(String(pt, Charsets.UTF_8))
            val priv = root.optString("priv", "")
            val pub = root.optString("pub", "")
            val pqSeedHex = root.optString("pqSeed", "")
            if (priv.length == 64 && pub.length == 64) {
                val pqSeed = if (pqSeedHex.length == MlKem768.SEED_SIZE * 2) Pc3Engine.fromHex(pqSeedHex) else ByteArray(0)
                val upgradedPq = pqSeed.size != MlKem768.SEED_SIZE
                me = Identity(Pc3Engine.fromHex(priv), Pc3Engine.fromHex(pub), root.optString("name", "کاربر سوتو"), pqSeed).apply { ensurePqKeys() }
                if (upgradedPq) saveLocked()
            }
            root.optJSONObject("prefs")?.let { p ->
                prefs.theme = p.optString("theme", "Sotto")
                prefs.accentHex = p.optString("accent", "#7C5CFF")
                prefs.bubbleRadius = p.optInt("radius", 18)
                prefs.compactMode = p.optBoolean("compact", false)
                prefs.lockPin = p.optString("pin", "")
                val auxStr = p.optString("kAux", "")
                prefs.lockAuxHex = if (auxStr.length == 128) auxStr else Pc3Engine.toHex(AesGcm.randomBytes(64))
                prefs.listenPort = p.optInt("port", 48291)
                prefs.homeNodeMode = p.optBoolean("homeNode", false)
                prefs.friendMeshEnabled = p.optBoolean("friendMesh", true)
                prefs.bridgeHost = p.optString("bridgeHost", "")
                prefs.bridgeSecret = p.optString("bridgeSecret", "")
                prefs.manualPublicAddress = p.optString("manualPub", "")
                prefs.dhtEnabled = p.optBoolean("dht", true)
                prefs.allowPrivateTunnel = p.optBoolean("privTun", false)
                prefs.volunteerRelayMode = p.optBoolean("volRelay", false)
                prefs.offlineBluetoothMesh = p.optBoolean("btMesh", true)
                prefs.blindRelaysEnabled = p.optBoolean("blindRelays", true)
                prefs.customRelays = p.optString("customRelays", "")
                prefs.bio = p.optString("bio", "در دسترس روی سوتو")
                    .replace("آبسیدین", "سوتو")
                    .replace("Obsidian", "Sotto")
                prefs.avatarB64 = p.optString("avatarB64", "")
                prefs.shakeToConnectEnabled = p.optBoolean("shakeEn", false)
                prefs.language = p.optString("lang", "fa").let { if (it == "en") "en" else "fa" }
                prefs.persistentOfflineBg = p.optBoolean("persistBg", true)
                prefs.biometricUnlockEnabled = p.optBoolean("bioLock", false)
            }
            contacts.clear()
            root.optJSONArray("contacts")?.let { arr ->
                for (i in 0 until arr.length()) {
                    val o = arr.getJSONObject(i)
                    val eps = mutableListOf<String>()
                    o.optJSONArray("eps")?.let { ea -> for (j in 0 until ea.length()) eps.add(ea.getString(j)) }
                    contacts.add(
                        ContactRecord(
                            id = o.getString("id"), name = o.getString("name"), pubHex = o.getString("pub"),
                            port = o.optInt("port", 48291), endpoints = eps, verified = o.optBoolean("ver", false),
                            pinned = o.optBoolean("pin", false), muted = o.optBoolean("mute", false),
                            favourite = o.optBoolean("fav", false), archived = o.optBoolean("arch", false),
                            chatType = o.optString("ctype", "dm"),
                            isSelf = o.optBoolean("self", false), lastSeen = o.optLong("seen", 0L), unread = o.optInt("unread", 0),
                            bio = o.optString("bio", ""), avatarB64 = o.optString("avatarB64", ""),
                            pc4 = Pc4SessionState.fromJson(o.optJSONObject("pc4"))
                        )
                    )
                }
            }
            messages.clear()
            root.optJSONArray("messages")?.let { arr ->
                for (i in 0 until arr.length()) {
                    val o = arr.getJSONObject(i)
                    messages.add(
                        MessageRecord(
                            id = o.getString("id"), peerId = o.getString("peer"), fromMe = o.optBoolean("me", false),
                            kind = o.optString("kind", "text"), body = o.optString("body", ""),
                            fileName = o.optString("fn", ""), mime = o.optString("mime", ""),
                            localPath = o.optString("path", ""), fileSize = o.optLong("sz", 0L),
                            durationSec = o.optInt("dur", 0), wireText = o.optString("wire", ""),
                            timestamp = o.optLong("ts", 0L), delivered = o.optBoolean("dlv", false),
                            acked = o.optBoolean("ack", false), read = o.optBoolean("rd", false), relayedToMesh = o.optBoolean("relayed", false),
                            reaction = o.optString("react", ""), replyToId = o.optString("rid", ""),
                            replyToSender = o.optString("rsnd", ""), replyToBody = o.optString("rbdy", ""),
                            starred = o.optBoolean("star", false), pinned = o.optBoolean("mpin", false), edited = o.optBoolean("edt", false),
                            deleted = o.optBoolean("del", false),
                            introPubHex = o.optString("ipub", ""), introName = o.optString("iname", ""),
                            introPort = o.optInt("iport", 48291), introEndpoints = o.optString("ieps", "")
                        )
                    )
                }
            }
            blindDrops.clear()
            root.optJSONArray("drops")?.let { arr ->
                for (i in 0 until arr.length()) {
                    val o = arr.getJSONObject(i)
                    blindDrops.add(
                        BlindDropRecord(
                            dropId = o.getString("id"), targetTag = o.getString("tag"),
                            wireText = o.getString("wire"), expiresAt = o.optLong("exp", 0L)
                        )
                    )
                }
            }
            oneTimeTokens.clear()
            root.optJSONArray("otTokens")?.let { arr ->
                for (i in 0 until arr.length()) oneTimeTokens.add(arr.getString(i))
            }
            peerCache.clear()
            root.optJSONArray("peerCache")?.let { arr ->
                for (i in 0 until arr.length()) peerCache.add(arr.getString(i))
            }
            seenPc3Hashes.clear()
            root.optJSONArray("seenPc3")?.let { arr ->
                for (i in 0 until arr.length()) seenPc3Hashes.add(arr.getString(i))
            }
            ensureSelfContact()
        } catch (_: Exception) {}
    }
}
