package dev.glaz.glaz

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.SystemClock
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display

/**
 * Mirilla's screen capture (Mirilla.kt): a foreground service, as Android
 * wants for MediaProjection, with its own "Mirilla" notification. It
 * mirrors the screen into a small virtual display (CAPTURE_LONG_SIDE),
 * makes each frame a picture of four shades (MirillaQuantizer) and passes
 * it on, at most one every MIN_FRAME_MS. A screen that does not change
 * makes no frames, and costs nothing.
 */
class MirillaService : Service() {

    private var projection: MediaProjection? = null
    private var display: VirtualDisplay? = null
    private var reader: ImageReader? = null
    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    private var captureWidth = 0
    private var captureHeight = 0
    private var dpi = 0
    private var scratch: ByteArray? = null
    private var lastFrame = 0L
    private val quantizer = MirillaQuantizer(128, 72)

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null || intent.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(NOTE_CHANNEL, "Mirilla", NotificationManager.IMPORTANCE_LOW)
                .apply { setShowBadge(false) },
        )
        // in the foreground before the projection is taken: Android 14 asks
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTE_ID, note(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
            } else {
                startForeground(NOTE_ID, note())
            }
        } catch (e: Exception) {
            Log.w(TAG, "not started: $e")
            stopSelf()
            return START_NOT_STICKY
        }
        if (projection != null) return START_NOT_STICKY
        val code = intent.getIntExtra(EXTRA_CODE, 0)
        val data = consent(intent)
        val p = try {
            data?.let { getSystemService(MediaProjectionManager::class.java).getMediaProjection(code, it) }
        } catch (e: Exception) {
            Log.w(TAG, "no projection: $e")
            null
        }
        if (p == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        projection = p
        quantizer.setSize(intent.getIntExtra(EXTRA_WIDTH, 128), intent.getIntExtra(EXTRA_HEIGHT, 72))
        val t = HandlerThread("mirilla").also { it.start() }
        thread = t
        val h = Handler(t.looper)
        handler = h
        // Android 14 wants the callback before the virtual display
        p.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                stopSelf()
            }

            override fun onCapturedContentResize(width: Int, height: Int) {
                h.post { resizeCapture(width, height) }
            }
        }, h)
        setUp(h)
        h.postDelayed(rotation, ROTATION_CHECK_MS)
        service = this
        running = true
        Log.i(TAG, "capturing ${captureWidth}x$captureHeight")
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        if (service === this) service = null
        val h = handler
        handler = null
        val d = display
        val r = reader
        val t = thread
        display = null
        reader = null
        if (h != null) {
            h.removeCallbacksAndMessages(null)
            // on its own thread, never under a frame being read
            h.post {
                d?.release()
                r?.close()
                t?.quitSafely()
            }
        }
        val p = projection
        projection = null
        try {
            p?.stop()
        } catch (_: Exception) {
        }
        Mirilla.emit(ByteArray(0))
        Log.i(TAG, "stopped")
        super.onDestroy()
    }

    private fun setUp(h: Handler) {
        val m = metrics()
        dpi = m.densityDpi
        val size = captureSize(m.widthPixels, m.heightPixels)
        captureWidth = size.first
        captureHeight = size.second
        val r = ImageReader.newInstance(captureWidth, captureHeight, PixelFormat.RGBA_8888, 2)
        r.setOnImageAvailableListener({ onImage(it) }, h)
        reader = r
        display = projection?.createVirtualDisplay(
            "mirilla", captureWidth, captureHeight, dpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, r.surface, null, h,
        )
    }

    /** The screen turned, or the one app shared changed size. */
    private fun resizeCapture(contentWidth: Int, contentHeight: Int) {
        val d = display ?: return
        if (contentWidth <= 0 || contentHeight <= 0) return
        val size = captureSize(contentWidth, contentHeight)
        if (size.first == captureWidth && size.second == captureHeight) return
        captureWidth = size.first
        captureHeight = size.second
        val old = reader
        val r = ImageReader.newInstance(captureWidth, captureHeight, PixelFormat.RGBA_8888, 2)
        r.setOnImageAvailableListener({ onImage(it) }, handler)
        reader = r
        d.resize(captureWidth, captureHeight, dpi)
        d.surface = r.surface
        old?.close()
    }

    private val rotation = object : Runnable {
        override fun run() {
            if (display == null) return
            val m = metrics()
            val landscape = m.widthPixels > m.heightPixels
            if (landscape != (captureWidth > captureHeight)) resizeCapture(m.widthPixels, m.heightPixels)
            handler?.postDelayed(this, ROTATION_CHECK_MS)
        }
    }

    private fun onImage(r: ImageReader) {
        val image = try {
            r.acquireLatestImage()
        } catch (e: Exception) {
            null
        } ?: return
        try {
            val now = SystemClock.uptimeMillis()
            if (now - lastFrame < MIN_FRAME_MS) return
            lastFrame = now
            val plane = image.planes[0]
            val buffer = plane.buffer
            buffer.rewind()
            val need = buffer.remaining()
            val bytes = scratch?.takeIf { it.size >= need } ?: ByteArray(need).also { scratch = it }
            buffer.get(bytes, 0, need)
            Mirilla.emit(
                quantizer.frame(bytes, plane.rowStride, plane.pixelStride, image.width, image.height),
            )
        } catch (e: Exception) {
            Log.w(TAG, "frame: $e")
        } finally {
            try {
                image.close()
            } catch (_: Exception) {
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun metrics(): DisplayMetrics {
        val m = DisplayMetrics()
        getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY).getRealMetrics(m)
        return m
    }

    private fun note(): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val stop = PendingIntent.getService(
            this, 1, Intent(this, MirillaService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return Notification.Builder(this, NOTE_CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_glaz)
            .setContentTitle("Mirilla")
            .setContentText("The phone's screen goes to the glasses")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(null, "Stop", stop).build())
            .build()
    }

    companion object {
        private const val TAG = "MirillaService"
        private const val NOTE_CHANNEL = "mirilla"
        private const val NOTE_ID = 0x4D49
        private const val ACTION_STOP = "dev.glaz.glaz.MIRILLA_STOP"
        private const val EXTRA_CODE = "code"
        private const val EXTRA_DATA = "data"
        private const val EXTRA_WIDTH = "width"
        private const val EXTRA_HEIGHT = "height"
        private const val CAPTURE_LONG_SIDE = 640
        private const val MIN_FRAME_MS = 80L
        private const val ROTATION_CHECK_MS = 1000L

        @Volatile
        var running = false
            private set

        @Volatile
        private var service: MirillaService? = null

        fun start(context: Context, code: Int, data: Intent, width: Int, height: Int) {
            val intent = Intent(context, MirillaService::class.java)
                .putExtra(EXTRA_CODE, code)
                .putExtra(EXTRA_DATA, data)
                .putExtra(EXTRA_WIDTH, width)
                .putExtra(EXTRA_HEIGHT, height)
            context.startForegroundService(intent)
        }

        fun stop(context: Context) {
            if (running) context.stopService(Intent(context, MirillaService::class.java))
        }

        fun resize(width: Int, height: Int) {
            val s = service ?: return
            s.handler?.post {
                try {
                    s.quantizer.setSize(width, height)
                } catch (e: IllegalArgumentException) {
                    Log.w(TAG, "resize: $e")
                }
            }
        }

        private fun captureSize(width: Int, height: Int): Pair<Int, Int> {
            val scale = minOf(1f, CAPTURE_LONG_SIDE / maxOf(width, height).toFloat())
            val w = maxOf(2, Math.round(width * scale) and 1.inv())
            val h = maxOf(2, Math.round(height * scale) and 1.inv())
            return Pair(w, h)
        }

        @Suppress("DEPRECATION")
        private fun consent(intent: Intent): Intent? =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(EXTRA_DATA, Intent::class.java)
            } else {
                intent.getParcelableExtra(EXTRA_DATA)
            }
    }
}
