package ir.sotto.messenger.ui

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.ImageFormat
import android.graphics.SurfaceTexture
import android.hardware.camera2.*
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.view.Surface
import android.view.TextureView
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 100% Native Offline Camera2 + ZXing-Core QR Scanner (zero Google Play Services, zero network!).
 */
@Composable
fun QrScannerDialog(
    pal: SottoPalette,
    onScanned: (String) -> Unit,
    onDismiss: () -> Unit
) {
    val ctx = LocalContext.current
    var errMsg by remember { mutableStateOf("") }
    val doneFlag = remember { AtomicBoolean(false) }

    val holder = remember { CameraQrHolder(ctx, doneFlag, { txt -> onScanned(txt) }, { e -> errMsg = e }) }
    DisposableEffect(Unit) {
        onDispose { holder.close() }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color(0xF005070E))
        ) {
            AndroidView(
                factory = { context ->
                    TextureView(context).apply {
                        surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                            override fun onSurfaceTextureAvailable(st: SurfaceTexture, w: Int, h: Int) {
                                holder.start(st)
                            }
                            override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, w: Int, h: Int) {}
                            override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean {
                                holder.close()
                                return true
                            }
                            override fun onSurfaceTextureUpdated(st: SurfaceTexture) {}
                        }
                    }
                },
                modifier = Modifier.fillMaxSize()
            )

            // Center targeting frame
            Box(
                modifier = Modifier
                    .align(Alignment.Center)
                    .size(250.dp)
                    .clip(RoundedCornerShape(24.dp))
                    .border(3.dp, pal.ok, RoundedCornerShape(24.dp))
            )

            // Top bar
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .align(Alignment.TopCenter)
                    .padding(horizontal = 18.dp, vertical = 42.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    tr("اسکن کد QR آبسیدین", "Scan Obsidian QR Code"),
                    color = Color.White,
                    fontWeight = FontWeight.Bold,
                    fontSize = 16.sp
                )
                IconButton(
                    onClick = onDismiss,
                    modifier = Modifier
                        .size(40.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .background(Color(0x99000000))
                ) {
                    Icon(Icons.Default.Close, tr("بستن", "Close"), tint = Color.White)
                }
            }

            // Bottom hint / error
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .align(Alignment.BottomCenter)
                    .padding(24.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Text(
                    if (errMsg.isNotEmpty()) errMsg else "دوربین را روی کد QR دستگاه مقابل نگه دارید (کاملاً آفلاین)",
                    color = if (errMsg.isNotEmpty()) pal.danger else Color.White,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Medium
                )
            }
        }
    }
}

private class CameraQrHolder(
    private val ctx: Context,
    private val doneFlag: AtomicBoolean,
    private val onScanned: (String) -> Unit,
    private val onError: (String) -> Unit
) {
    private var bgThread: HandlerThread? = null
    private var bgHandler: Handler? = null
    private var cameraDevice: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var reader: ImageReader? = null
    private var lastDecodeMs = 0L

    private val zxing = MultiFormatReader().apply {
        setHints(
            mapOf(
                DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE),
                DecodeHintType.TRY_HARDER to true
            )
        )
    }

    @SuppressLint("MissingPermission")
    fun start(surfaceTexture: SurfaceTexture) {
        try {
            val thread = HandlerThread("obs-qr-cam").apply { start() }
            bgThread = thread
            val handler = Handler(thread.looper)
            bgHandler = handler

            val cm = ctx.getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val camId = cm.cameraIdList.firstOrNull { id ->
                cm.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_BACK
            } ?: cm.cameraIdList.firstOrNull()
            if (camId == null) {
                onError("دوربین در دستگاه یافت نشد")
                return
            }

            surfaceTexture.setDefaultBufferSize(1280, 720)
            val previewSurface = Surface(surfaceTexture)
            val imgReader = ImageReader.newInstance(640, 480, ImageFormat.YUV_420_888, 2)
            reader = imgReader

            imgReader.setOnImageAvailableListener({ r ->
                val img = try { r.acquireLatestImage() } catch (_: Exception) { null } ?: return@setOnImageAvailableListener
                try {
                    val now = System.currentTimeMillis()
                    if (doneFlag.get() || now - lastDecodeMs < 140L) return@setOnImageAvailableListener
                    lastDecodeMs = now

                    val w = img.width
                    val h = img.height
                    val plane = img.planes[0]
                    val buf = plane.buffer
                    val rowStride = plane.rowStride
                    val yBytes = ByteArray(w * h)
                    if (rowStride == w) {
                        buf.get(yBytes, 0, yBytes.size)
                    } else {
                        val row = ByteArray(rowStride)
                        for (y in 0 until h) {
                            val rem = buf.remaining()
                            val toRead = minOf(rowStride, rem)
                            buf.get(row, 0, toRead)
                            System.arraycopy(row, 0, yBytes, y * w, minOf(w, toRead))
                        }
                    }

                    val text = tryDecodeYuv(yBytes, w, h) ?: tryDecodeRotated90(yBytes, w, h)
                    if (!text.isNullOrBlank() && doneFlag.compareAndSet(false, true)) {
                        Handler(ctx.mainLooper).post { onScanned(text.trim()) }
                    }
                } catch (_: Exception) {
                } finally {
                    try { img.close() } catch (_: Exception) {}
                }
            }, handler)

            cm.openCamera(camId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    cameraDevice = camera
                    try {
                        val req = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                            addTarget(previewSurface)
                            addTarget(imgReader.surface)
                            set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
                            set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
                        }
                        @Suppress("DEPRECATION")
                        camera.createCaptureSession(
                            listOf(previewSurface, imgReader.surface),
                            object : CameraCaptureSession.StateCallback() {
                                override fun onConfigured(s: CameraCaptureSession) {
                                    session = s
                                    try { s.setRepeatingRequest(req.build(), null, handler) } catch (_: Exception) {}
                                }
                                override fun onConfigureFailed(s: CameraCaptureSession) {
                                    Handler(ctx.mainLooper).post { onError("راه‌اندازی پیش‌نمایش دوربین ناموفق بود") }
                                }
                            },
                            handler
                        )
                    } catch (e: Exception) {
                        Handler(ctx.mainLooper).post { onError("خطای دوربین: ${e.message}") }
                    }
                }
                override fun onDisconnected(camera: CameraDevice) { close() }
                override fun onError(camera: CameraDevice, error: Int) {
                    Handler(ctx.mainLooper).post { onError("دسترسی به دوربین مسدود شد ($error)") }
                    close()
                }
            }, handler)
        } catch (e: Exception) {
            onError("خطا در باز کردن دوربین: ${e.message}")
        }
    }

    private fun tryDecodeYuv(yBytes: ByteArray, w: Int, h: Int): String? {
        return try {
            val src = PlanarYUVLuminanceSource(yBytes, w, h, 0, 0, w, h, false)
            zxing.decodeWithState(BinaryBitmap(HybridBinarizer(src)))?.text
        } catch (_: Exception) {
            null
        } finally {
            zxing.reset()
        }
    }

    private fun tryDecodeRotated90(yBytes: ByteArray, w: Int, h: Int): String? {
        return try {
            val rot = ByteArray(w * h)
            for (y in 0 until h) {
                for (x in 0 until w) {
                    rot[x * h + (h - 1 - y)] = yBytes[y * w + x]
                }
            }
            val src = PlanarYUVLuminanceSource(rot, h, w, 0, 0, h, w, false)
            zxing.decodeWithState(BinaryBitmap(HybridBinarizer(src)))?.text
        } catch (_: Exception) {
            null
        } finally {
            zxing.reset()
        }
    }

    fun close() {
        try { session?.close() } catch (_: Exception) {}
        session = null
        try { cameraDevice?.close() } catch (_: Exception) {}
        cameraDevice = null
        try { reader?.close() } catch (_: Exception) {}
        reader = null
        try { bgThread?.quitSafely() } catch (_: Exception) {}
        bgThread = null
    }
}
