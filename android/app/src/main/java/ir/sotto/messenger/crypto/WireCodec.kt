package ir.sotto.messenger.crypto

import android.content.Context

/**
 * Pluggable wire transport codec for Sotto PC3/PC4 encrypted envelopes.
 * Open-source builds encode envelopes with compact Base64URL (~L4:...);
 * official release builds additionally load an optional native transport plugin.
 * Both builds are 100% interoperable.
 */
object WireCodec {
    @Volatile
    private var appCtx: Context? = null

    @Volatile
    private var nativeLoaded: Boolean = false

    init {
        nativeLoaded = try {
            System.loadLibrary("sotto_rn")
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun init(context: Context) {
        appCtx = context.applicationContext
    }

    val isNativePoeticAvailable: Boolean
        get() = nativeLoaded && appCtx != null

    @JvmStatic
    private external fun nativeEncode(ctx: Context, data: ByteArray): String?

    @JvmStatic
    private external fun nativeDecode(ctx: Context, text: String): ByteArray?

    @JvmStatic
    private external fun nativeLooksLike(text: String): Boolean

    fun looksLikePoetic(wireText: String): Boolean {
        if (!nativeLoaded || wireText.isBlank()) return false
        return try { nativeLooksLike(wireText) } catch (_: Throwable) { false }
    }

    fun dress(payload: ByteArray): String {
        if (payload.isEmpty()) return ""
        val ctx = appCtx
        if (nativeLoaded && ctx != null && payload.size in 48..3600) {
            val encoded = try { nativeEncode(ctx, payload) } catch (_: Throwable) { null }
            if (!encoded.isNullOrBlank()) return encoded
        }
        return Pc4Engine.encodeCompactLatin(payload)
    }

    fun undress(wireText: String): ByteArray {
        val t = wireText.trim()
        if (t.isEmpty()) return ByteArray(0)
        if (t.startsWith("~L4:")) {
            var b64 = t.substring(4).replace('-', '+').replace('_', '/')
            when (b64.length % 4) {
                2 -> b64 += "=="
                3 -> b64 += "="
            }
            return android.util.Base64.decode(b64, android.util.Base64.DEFAULT)
        }
        val ctx = appCtx
        if (nativeLoaded && ctx != null && looksLikePoetic(t)) {
            val dec = try { nativeDecode(ctx, t) } catch (_: Throwable) { null }
            if (dec != null && dec.isNotEmpty()) return dec
        }
        throw IllegalArgumentException("Unsupported wire format")
    }
}
