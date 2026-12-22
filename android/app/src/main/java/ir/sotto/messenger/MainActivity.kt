package ir.sotto.messenger

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.toArgb
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import ir.sotto.messenger.crypto.Pc3Engine
import ir.sotto.messenger.ui.CallUiState
import ir.sotto.messenger.ui.SottoApp
import java.io.File
import kotlin.math.sqrt

class MainActivity : ComponentActivity(), SensorEventListener {
    private var sensorManager: SensorManager? = null
    private var lastShakeAt = 0L
    private var shakeHitCount = 0
    private var lastShakePeakAt = 0L

    private var refreshTick by mutableIntStateOf(0)
    private var shakeTick by mutableIntStateOf(0)
    private var openPeerRequest by mutableStateOf<String?>(null)
    private var callState by mutableStateOf(CallUiState())
    private var pendingFilePeerId: String? = null
    private var pendingMicCb: ((Boolean) -> Unit)? = null
    private var pendingCamCb: ((Boolean) -> Unit)? = null
    private var pendingBtCb: ((Boolean) -> Unit)? = null
    private var pendingBytesCb: ((ByteArray) -> Unit)? = null
    private var pendingCameraCb: ((ByteArray) -> Unit)? = null

    private fun compressImageForMessenger(raw: ByteArray, maxDim: Int = 800, maxBytes: Int = 38000): ByteArray {
        return try {
            val opts = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
            android.graphics.BitmapFactory.decodeByteArray(raw, 0, raw.size, opts)
            var sample = 1
            while ((opts.outWidth / sample) > maxDim * 2 || (opts.outHeight / sample) > maxDim * 2) sample *= 2
            val bmp = android.graphics.BitmapFactory.decodeByteArray(raw, 0, raw.size, android.graphics.BitmapFactory.Options().apply { inSampleSize = sample })
                ?: return raw
            var cur = bmp
            val scale = minOf(1f, maxDim.toFloat() / maxOf(bmp.width, bmp.height).coerceAtLeast(1))
            if (scale < 0.98f) {
                cur = android.graphics.Bitmap.createScaledBitmap(bmp, (bmp.width * scale).toInt().coerceAtLeast(1), (bmp.height * scale).toInt().coerceAtLeast(1), true)
                if (cur !== bmp) bmp.recycle()
            }
            var quality = 78
            var outBytes: ByteArray
            val baos = java.io.ByteArrayOutputStream()
            while (true) {
                baos.reset()
                cur.compress(android.graphics.Bitmap.CompressFormat.JPEG, quality, baos)
                outBytes = baos.toByteArray()
                if (outBytes.size <= maxBytes || quality <= 36) break
                quality -= 10
            }
            if (outBytes.size > maxBytes && maxOf(cur.width, cur.height) > 520) {
                val s2 = 520f / maxOf(cur.width, cur.height)
                val smaller = android.graphics.Bitmap.createScaledBitmap(cur, (cur.width * s2).toInt().coerceAtLeast(1), (cur.height * s2).toInt().coerceAtLeast(1), true)
                baos.reset()
                smaller.compress(android.graphics.Bitmap.CompressFormat.JPEG, 52, baos)
                outBytes = baos.toByteArray()
                smaller.recycle()
            }
            cur.recycle()
            outBytes
        } catch (_: Exception) { raw }
    }

    private val pickFileLauncher = registerForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        val peerId = pendingFilePeerId ?: return@registerForActivityResult
        if (uri == null) return@registerForActivityResult
        val contact = SottoRuntime.store.findContact(peerId) ?: return@registerForActivityResult
        Thread {
            try {
                var name = "photo.jpg"
                contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                    if (c.moveToFirst()) name = c.getString(0) ?: name
                }
                var mime = contentResolver.getType(uri) ?: "application/octet-stream"
                val kind = if (mime.startsWith("image/") || name.lowercase().let { it.endsWith(".jpg") || it.endsWith(".jpeg") || it.endsWith(".png") || it.endsWith(".webp") }) "image" else "file"
                var bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: return@Thread
                if (kind == "image") {
                    bytes = compressImageForMessenger(bytes)
                    mime = "image/jpeg"
                    if (!name.lowercase().endsWith(".jpg") && !name.lowercase().endsWith(".jpeg")) name = "$name.jpg"
                }
                SottoRuntime.node.sendBytesAsFileFast(contact, name, mime, kind, bytes)
                runOnUiThread { refreshTick++ }
            } catch (_: Exception) {}
        }.start()
    }

    private val pickRawBytesLauncher = registerForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        val cb = pendingBytesCb
        pendingBytesCb = null
        if (uri == null || cb == null) return@registerForActivityResult
        Thread {
            try {
                val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: return@Thread
                runOnUiThread { cb(bytes) }
            } catch (_: Exception) {}
        }.start()
    }

    private val takeCameraLauncher = registerForActivityResult(ActivityResultContracts.TakePicturePreview()) { bmp: android.graphics.Bitmap? ->
        val cb = pendingCameraCb
        pendingCameraCb = null
        if (bmp == null || cb == null) return@registerForActivityResult
        Thread {
            try {
                val baos = java.io.ByteArrayOutputStream()
                bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG, 90, baos)
                val bytes = baos.toByteArray()
                runOnUiThread { cb(bytes) }
            } catch (_: Exception) {}
        }.start()
    }

    private val micPermLauncher = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val cb = pendingMicCb
        pendingMicCb = null
        cb?.invoke(granted)
    }

    private val camPermLauncher = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val cb = pendingCamCb
        pendingCamCb = null
        cb?.invoke(granted)
    }

    private val btPermLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { res ->
        val cb = pendingBtCb
        pendingBtCb = null
        val ok = res.values.all { it }
        if (ok) SottoRuntime.btMesh.start()
        cb?.invoke(ok)
    }

    private val notifPermLauncher = registerForActivityResult(ActivityResultContracts.RequestPermission()) { _ -> }

    private fun saveToDownloads(fileName: String, mime: String, bytes: ByteArray): String? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                if (mime.startsWith("image/")) {
                    val cv = ContentValues().apply {
                        put(MediaStore.Images.Media.DISPLAY_NAME, fileName)
                        put(MediaStore.Images.Media.MIME_TYPE, mime)
                        put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/Sotto")
                    }
                    val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, cv) ?: return null
                    contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                    "Pictures/Sotto/$fileName"
                } else {
                    val cv = ContentValues().apply {
                        put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                        put(MediaStore.Downloads.MIME_TYPE, mime)
                        put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/Sotto")
                    }
                    val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, cv) ?: return null
                    contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                    "Downloads/Sotto/$fileName"
                }
            } else {
                val dir = File(getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), "Sotto").apply { mkdirs() }
                val f = File(dir, fileName)
                f.writeBytes(bytes)
                f.absolutePath
            }
        } catch (_: Exception) {
            try {
                val f = File(filesDir, fileName)
                f.writeBytes(bytes)
                f.absolutePath
            } catch (_: Exception) { null }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        SottoRuntime.ensureInit(applicationContext)
        sensorManager = getSystemService(Context.SENSOR_SERVICE) as? SensorManager

        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            notifPermLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }

        val store = SottoRuntime.store
        val node = SottoRuntime.node
        val audio = SottoRuntime.audio

        SottoRuntime.onUiRefresh = { runOnUiThread { refreshTick++ } }
        SottoRuntime.onUiCallSignal = { sig ->
            runOnUiThread {
                when (sig.action) {
                    "ring" -> callState = CallUiState(active = true, incoming = true, connected = false, peerId = sig.peerId, peerName = sig.peerName, callId = sig.callId)
                    "accept" -> if (sig.callId == callState.callId) {
                        val c = store.findContact(sig.peerId)
                        if (c != null) {
                            Thread {
                                node.setActiveCall(c.id, sig.callId, Pc3Engine.fromHex(c.pubHex))
                                audio.startCallAudio { pcm -> node.sendCallAudioPcm(pcm) }
                            }.start()
                            callState = callState.copy(incoming = false, connected = true, startedAt = System.currentTimeMillis())
                        }
                    }
                    "reject", "end" -> {
                        audio.stopCallAudio()
                        node.clearActiveCall()
                        callState = CallUiState()
                    }
                }
            }
        }

        if (store.hasIdentity) {
            SottoRuntime.startNodeAndService()
        }
        intent?.getStringExtra("open_peer_id")?.takeIf { it.isNotBlank() }?.let { openPeerRequest = it }

        setContent {
            SottoApp(
                store = store,
                node = node,
                audio = audio,
                refreshTick = refreshTick,
                shakeTick = shakeTick,
                openPeerRequest = openPeerRequest,
                onConsumeOpenPeer = { openPeerRequest = null },
                callState = callState,
                onCallStateChange = { callState = it },
                onIdentityCreated = { SottoRuntime.startNodeAndService() },
                onRequestPickFile = { peerId ->
                    pendingFilePeerId = peerId
                    pickFileLauncher.launch("*/*")
                },
                onPickBytes = { mime, cb ->
                    pendingBytesCb = cb
                    pickRawBytesLauncher.launch(mime)
                },
                onSaveExport = { name, mime, bytes ->
                    saveToDownloads(name, mime, bytes)
                },
                onRequestMicPermission = { cb ->
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                        cb(true)
                    } else {
                        pendingMicCb = cb
                        micPermLauncher.launch(Manifest.permission.RECORD_AUDIO)
                    }
                },
                onRequestCameraPermission = { cb ->
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
                        cb(true)
                    } else {
                        pendingCamCb = cb
                        camPermLauncher.launch(Manifest.permission.CAMERA)
                    }
                },
                onRequestBluetoothPermission = { cb ->
                    if (Build.VERSION.SDK_INT >= 31) {
                        val perms = arrayOf(
                            Manifest.permission.BLUETOOTH_SCAN,
                            Manifest.permission.BLUETOOTH_CONNECT,
                            Manifest.permission.BLUETOOTH_ADVERTISE
                        )
                        if (perms.all { ContextCompat.checkSelfPermission(this, it) == PackageManager.PERMISSION_GRANTED }) {
                            SottoRuntime.btMesh.start()
                            cb(true)
                        } else {
                            pendingBtCb = cb
                            btPermLauncher.launch(perms)
                        }
                    } else {
                        SottoRuntime.btMesh.start()
                        cb(true)
                    }
                },
                btMesh = SottoRuntime.btMesh,
                onRequestBiometricUnlock = { cb -> promptBiometricUnlock(cb) },
                onCaptureCameraPhoto = { cb ->
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
                        pendingCameraCb = cb
                        takeCameraLauncher.launch(null)
                    } else {
                        pendingCamCb = { granted ->
                            if (granted) {
                                pendingCameraCb = cb
                                takeCameraLauncher.launch(null)
                            }
                        }
                        camPermLauncher.launch(Manifest.permission.CAMERA)
                    }
                },
                onThemeChanged = { pal ->
                    @Suppress("DEPRECATION")
                    window.statusBarColor = pal.header.toArgb()
                    @Suppress("DEPRECATION")
                    window.navigationBarColor = pal.surface.toArgb()
                    val ctrl = WindowCompat.getInsetsController(window, window.decorView)
                    ctrl.isAppearanceLightStatusBars = !pal.isDark
                    ctrl.isAppearanceLightNavigationBars = !pal.isDark
                }
            )
        }
    }

    private fun promptBiometricUnlock(cb: (Boolean, String) -> Unit) {
        val isEn = SottoRuntime.store.prefs.language == "en"
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            cb(false, if (isEn) "Fingerprint unlock requires Android 9+" else "ورود با اثر انگشت نیازمند اندروید ۹ یا بالاتر است")
            return
        }
        try {
            val cancelSignal = android.os.CancellationSignal()
            val prompt = android.hardware.biometrics.BiometricPrompt.Builder(this)
                .setTitle(if (isEn) "Unlock Sotto" else "باز کردن قفل سوتو")
                .setSubtitle(if (isEn) "Verify with your fingerprint" else "با اثر انگشت خود وارد شوید")
                .setNegativeButton(
                    if (isEn) "Use passcode" else "استفاده از رمز",
                    mainExecutor
                ) { _, _ -> cb(false, "") }
                .build()
            prompt.authenticate(
                cancelSignal,
                mainExecutor,
                object : android.hardware.biometrics.BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(result: android.hardware.biometrics.BiometricPrompt.AuthenticationResult?) {
                        runOnUiThread { cb(true, "") }
                    }
                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                        runOnUiThread { cb(false, errString?.toString() ?: "") }
                    }
                    override fun onAuthenticationFailed() {}
                }
            )
        } catch (e: Exception) {
            cb(false, e.message ?: "")
        }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        intent.getStringExtra("open_peer_id")?.takeIf { it.isNotBlank() }?.let {
            openPeerRequest = it
            refreshTick++
        }
    }

    override fun onResume() {
        super.onResume()
        SottoRuntime.setUiForeground(true)
        val accel = sensorManager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
        if (accel != null) {
            sensorManager?.registerListener(this, accel, SensorManager.SENSOR_DELAY_UI)
        }
        refreshTick++
    }

    override fun onPause() {
        SottoRuntime.setUiForeground(false)
        sensorManager?.unregisterListener(this)
        super.onPause()
    }

    override fun onSensorChanged(event: SensorEvent?) {
        if (event == null || !SottoRuntime.store.hasIdentity || !SottoRuntime.store.prefs.shakeToConnectEnabled) return
        val x = event.values[0] / SensorManager.GRAVITY_EARTH
        val y = event.values[1] / SensorManager.GRAVITY_EARTH
        val z = event.values[2] / SensorManager.GRAVITY_EARTH
        val gForce = sqrt(x * x + y * y + z * z)
        val now = System.currentTimeMillis()
        if (gForce > 3.15f && now - lastShakeAt > 2500L) {
            if (now - lastShakePeakAt > 950L) {
                shakeHitCount = 1
                lastShakePeakAt = now
            } else if (now - lastShakePeakAt >= 160L) {
                shakeHitCount++
                lastShakePeakAt = now
            }
            if (shakeHitCount >= 3) {
                shakeHitCount = 0
                lastShakeAt = now
                SottoRuntime.node.triggerDiscoveryBurst()
                shakeTick++
                val isEn = SottoRuntime.store.prefs.language == "en"
                Toast.makeText(
                    this,
                    if (isEn) "Nearby radar activated — searching for nearby devices..." else "جستجوی دستگاه‌های نزدیک فعال شد...",
                    Toast.LENGTH_SHORT
                ).show()
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    override fun onDestroy() {
        // Keep PeerNode running cleanly in background via SottoBackgroundService!
        SottoRuntime.onUiRefresh = null
        SottoRuntime.onUiCallSignal = null
        super.onDestroy()
    }
}
