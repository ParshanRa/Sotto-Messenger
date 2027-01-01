package ir.sotto.messenger

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import com.google.zxing.integration.android.IntentIntegrator
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File

class MainActivity : FlutterFragmentActivity() {
    companion object {
        private const val REQ_CAPTURE_PHOTO = 7101
        private const val REQ_PICK_FILE = 7102
        private const val REQ_PERM_CAMERA_PHOTO = 7201
        private const val REQ_PERM_CAMERA_QR = 7202
        private const val REQ_PERM_AUDIO = 7203
        private const val REQ_PERM_NOTIF = 7204
    }

    private var pendingResult: MethodChannel.Result? = null
    private var pendingQrPrompt: String = ""
    private var photoFile: File? = null
    private var recorder: MediaRecorder? = null
    private var recordFile: File? = null
    private var recordStartMs: Long = 0L
    private var mediaPlayer: MediaPlayer? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        SottoBackgroundService.ensureChannels(this)
        SottoSyncJobService.schedule(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
            != PackageManager.PERMISSION_GRANTED
        ) {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQ_PERM_NOTIF
            )
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ir.sotto.messenger/paths")
            .setMethodCallHandler { call, result ->
                if (call.method == "getFilesDir") {
                    result.success(applicationContext.filesDir.absolutePath)
                } else {
                    result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ir.sotto.messenger/native")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canUseBiometric" -> {
                        val bm = BiometricManager.from(this)
                        val can = bm.canAuthenticate(
                            BiometricManager.Authenticators.BIOMETRIC_STRONG or
                                BiometricManager.Authenticators.BIOMETRIC_WEAK
                        ) == BiometricManager.BIOMETRIC_SUCCESS
                        result.success(can)
                    }

                    "authenticateBiometric" -> {
                        val title = call.argument<String>("title") ?: "Unlock Sotto"
                        val subtitle = call.argument<String>("subtitle") ?: ""
                        val cancel = call.argument<String>("cancel") ?: "Cancel"
                        runBiometricPrompt(title, subtitle, cancel, result)
                    }

                    "capturePhoto" -> {
                        if (pendingResult != null) {
                            result.error("BUSY", "Another request is active", null)
                            return@setMethodCallHandler
                        }
                        pendingResult = result
                        if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA)
                            != PackageManager.PERMISSION_GRANTED
                        ) {
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.CAMERA),
                                REQ_PERM_CAMERA_PHOTO
                            )
                        } else {
                            launchCameraCapture()
                        }
                    }

                    "pickFile" -> {
                        if (pendingResult != null) {
                            result.error("BUSY", "Another request is active", null)
                            return@setMethodCallHandler
                        }
                        pendingResult = result
                        val mime = call.argument<String>("mime") ?: "*/*"
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = mime
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQ_PICK_FILE)
                        } catch (e: Exception) {
                            pendingResult = null
                            result.error("PICK_ERR", e.message, null)
                        }
                    }

                    "scanQrCode" -> {
                        if (pendingResult != null) {
                            result.error("BUSY", "Another request is active", null)
                            return@setMethodCallHandler
                        }
                        pendingResult = result
                        pendingQrPrompt = call.argument<String>("prompt") ?: "Scan Sotto QR Code"
                        if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA)
                            != PackageManager.PERMISSION_GRANTED
                        ) {
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.CAMERA),
                                REQ_PERM_CAMERA_QR
                            )
                        } else {
                            launchQrScanner()
                        }
                    }

                    "startVoiceRecord" -> {
                        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO)
                            != PackageManager.PERMISSION_GRANTED
                        ) {
                            pendingResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.RECORD_AUDIO),
                                REQ_PERM_AUDIO
                            )
                        } else {
                            result.success(startRecordingInternal())
                        }
                    }

                    "stopVoiceRecord" -> {
                        result.success(stopRecordingInternal(keep = true))
                    }

                    "cancelVoiceRecord" -> {
                        stopRecordingInternal(keep = false)
                        result.success(true)
                    }

                    "playAudioBytes" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        val ext = call.argument<String>("ext") ?: "m4a"
                        if (bytes == null || bytes.isEmpty()) {
                            result.success(false)
                        } else {
                            result.success(playAudioInternal(bytes, ext))
                        }
                    }

                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.success(false)
                        } else {
                            try {
                                val f = File(path)
                                val uri = FileProvider.getUriForFile(
                                    this,
                                    "${applicationContext.packageName}.fileprovider",
                                    f
                                )
                                val intent = Intent(Intent.ACTION_VIEW).apply {
                                    setDataAndType(uri, "application/vnd.android.package-archive")
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(intent)
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                    }

                    "showMessageNotification" -> {
                        val peerId = call.argument<String>("peerId") ?: ""
                        val title = call.argument<String>("title") ?: "Sotto"
                        val body = call.argument<String>("body") ?: ""
                        SottoBackgroundService.showMessageNotification(this, peerId, title, body)
                        result.success(true)
                    }

                    "clearNotification" -> {
                        val peerId = call.argument<String>("peerId") ?: ""
                        SottoBackgroundService.clearNotification(this, peerId)
                        result.success(true)
                    }

                    "setBackgroundService" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: true
                        if (enabled) {
                            SottoBackgroundService.start(this)
                        } else {
                            SottoBackgroundService.stop(this)
                        }
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun runBiometricPrompt(
        title: String,
        subtitle: String,
        cancelText: String,
        result: MethodChannel.Result
    ) {
        var replied = false
        val executor = ContextCompat.getMainExecutor(this)
        val prompt = BiometricPrompt(
            this,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(res: BiometricPrompt.AuthenticationResult) {
                    if (!replied) {
                        replied = true
                        result.success(true)
                    }
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    if (!replied) {
                        replied = true
                        result.success(false)
                    }
                }

                override fun onAuthenticationFailed() {
                    // User can retry inside the prompt dialog
                }
            }
        )
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(title)
            .apply { if (subtitle.isNotEmpty()) setSubtitle(subtitle) }
            .setNegativeButtonText(cancelText)
            .setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.BIOMETRIC_WEAK
            )
            .build()
        try {
            prompt.authenticate(info)
        } catch (_: Exception) {
            if (!replied) {
                replied = true
                result.success(false)
            }
        }
    }

    private fun launchCameraCapture() {
        try {
            val f = File(cacheDir, "sotto_cam_${System.currentTimeMillis()}.jpg")
            photoFile = f
            val uri = FileProvider.getUriForFile(this, "${applicationContext.packageName}.fileprovider", f)
            val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                putExtra(MediaStore.EXTRA_OUTPUT, uri)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_CAPTURE_PHOTO)
        } catch (e: Exception) {
            val r = pendingResult
            pendingResult = null
            r?.error("CAM_ERR", e.message, null)
        }
    }

    private fun launchQrScanner() {
        try {
            val integrator = IntentIntegrator(this)
            integrator.setDesiredBarcodeFormats(IntentIntegrator.QR_CODE)
            integrator.setPrompt(pendingQrPrompt)
            integrator.setBeepEnabled(false)
            integrator.setOrientationLocked(false)
            integrator.initiateScan()
        } catch (e: Exception) {
            val r = pendingResult
            pendingResult = null
            r?.error("QR_ERR", e.message, null)
        }
    }

    private fun startRecordingInternal(): Boolean {
        stopRecordingInternal(keep = false)
        return try {
            val f = File(cacheDir, "sotto_voice_${System.currentTimeMillis()}.m4a")
            recordFile = f
            val mr = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                MediaRecorder(this)
            } else {
                @Suppress("DEPRECATION")
                MediaRecorder()
            }
            mr.setAudioSource(MediaRecorder.AudioSource.MIC)
            mr.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            mr.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            mr.setAudioSamplingRate(44100)
            mr.setAudioEncodingBitRate(64000)
            mr.setOutputFile(f.absolutePath)
            mr.prepare()
            mr.start()
            recorder = mr
            recordStartMs = System.currentTimeMillis()
            true
        } catch (_: Exception) {
            recordFile?.delete()
            recordFile = null
            recorder = null
            false
        }
    }

    private fun stopRecordingInternal(keep: Boolean): Map<String, Any>? {
        val mr = recorder
        val f = recordFile
        recorder = null
        recordFile = null
        if (mr != null) {
            try {
                mr.stop()
            } catch (_: Exception) {
            }
            try {
                mr.release()
            } catch (_: Exception) {
            }
        }
        if (!keep || f == null || !f.exists()) {
            f?.delete()
            return null
        }
        val bytes = try {
            f.readBytes()
        } catch (_: Exception) {
            ByteArray(0)
        }
        f.delete()
        if (bytes.isEmpty()) return null
        val durSec = (((System.currentTimeMillis() - recordStartMs) / 1000L).toInt()).coerceAtLeast(1)
        return mapOf(
            "name" to "voice_${System.currentTimeMillis()}.m4a",
            "mime" to "audio/mp4",
            "bytes" to bytes,
            "durationSec" to durSec
        )
    }

    private fun playAudioInternal(bytes: ByteArray, ext: String): Boolean {
        return try {
            mediaPlayer?.stop()
            mediaPlayer?.release()
            mediaPlayer = null
            val tmp = File(cacheDir, "sotto_play_${System.currentTimeMillis()}.$ext")
            tmp.writeBytes(bytes)
            val mp = MediaPlayer()
            mp.setDataSource(tmp.absolutePath)
            mp.setOnCompletionListener {
                it.release()
                tmp.delete()
                if (mediaPlayer === it) mediaPlayer = null
            }
            mp.prepare()
            mp.start()
            mediaPlayer = mp
            true
        } catch (_: Exception) {
            false
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        when (requestCode) {
            REQ_PERM_CAMERA_PHOTO -> {
                if (granted) launchCameraCapture() else {
                    pendingResult?.success(null)
                    pendingResult = null
                }
            }
            REQ_PERM_CAMERA_QR -> {
                if (granted) launchQrScanner() else {
                    pendingResult?.success(null)
                    pendingResult = null
                }
            }
            REQ_PERM_AUDIO -> {
                val r = pendingResult
                pendingResult = null
                if (granted) r?.success(startRecordingInternal()) else r?.success(false)
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        val qrRes = IntentIntegrator.parseActivityResult(requestCode, resultCode, data)
        if (qrRes != null) {
            val r = pendingResult
            pendingResult = null
            r?.success(qrRes.contents)
            return
        }

        if (requestCode == REQ_CAPTURE_PHOTO) {
            val r = pendingResult
            pendingResult = null
            val f = photoFile
            photoFile = null
            if (resultCode == Activity.RESULT_OK && f != null && f.exists()) {
                try {
                    val bmp = BitmapFactory.decodeFile(f.absolutePath)
                    f.delete()
                    if (bmp != null) {
                        val maxDim = 1600
                        val scaled = if (bmp.width > maxDim || bmp.height > maxDim) {
                            val ratio = minOf(maxDim.toFloat() / bmp.width, maxDim.toFloat() / bmp.height)
                            Bitmap.createScaledBitmap(
                                bmp,
                                (bmp.width * ratio).toInt().coerceAtLeast(1),
                                (bmp.height * ratio).toInt().coerceAtLeast(1),
                                true
                            )
                        } else bmp
                        val out = ByteArrayOutputStream()
                        scaled.compress(Bitmap.CompressFormat.JPEG, 82, out)
                        r?.success(
                            mapOf(
                                "name" to "photo_${System.currentTimeMillis()}.jpg",
                                "mime" to "image/jpeg",
                                "bytes" to out.toByteArray()
                            )
                        )
                    } else {
                        r?.success(null)
                    }
                } catch (_: Exception) {
                    f.delete()
                    r?.success(null)
                }
            } else {
                f?.delete()
                r?.success(null)
            }
            return
        }

        if (requestCode == REQ_PICK_FILE) {
            val r = pendingResult
            pendingResult = null
            val uri: Uri? = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri != null) {
                try {
                    val mime = contentResolver.getType(uri) ?: "application/octet-stream"
                    var name = "file_${System.currentTimeMillis()}"
                    contentResolver.query(uri, null, null, null, null)?.use { c ->
                        val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0 && c.moveToFirst()) {
                            c.getString(idx)?.let { if (it.isNotBlank()) name = it }
                        }
                    }
                    val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                    if (bytes != null && bytes.isNotEmpty()) {
                        r?.success(mapOf("name" to name, "mime" to mime, "bytes" to bytes))
                    } else {
                        r?.success(null)
                    }
                } catch (_: Exception) {
                    r?.success(null)
                }
            } else {
                r?.success(null)
            }
            return
        }

        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        stopRecordingInternal(keep = false)
        mediaPlayer?.release()
        mediaPlayer = null
        super.onDestroy()
    }
}
