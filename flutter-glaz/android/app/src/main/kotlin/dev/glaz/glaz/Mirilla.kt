package dev.glaz.glaz

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * "glaz/mirilla": the phone's screen for the glasses' Mirilla
 * (lib/services/mirilla.dart, apps/mirilla/README.md).
 *
 *   start(width, height)  true once capturing; Android asks the user
 *                         first, so it needs the activity on screen
 *   resize(width, height) the picture's size while capturing
 *   stop()
 *   running()
 *
 * The frames go to "glaz/mirilla/frames" as byte arrays: width, height,
 * then a shade 0..3 a byte, row by row (MirillaQuantizer). An empty array
 * says the capture has stopped: Android's own Stop sharing, say.
 */
class Mirilla(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    private var pending: MethodChannel.Result? = null
    private var pendingWidth = 128
    private var pendingHeight = 72

    init {
        MethodChannel(messenger, "glaz/mirilla").setMethodCallHandler(this)
        EventChannel(messenger, "glaz/mirilla/frames").setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val width = call.argument<Int>("width") ?: 128
        val height = call.argument<Int>("height") ?: 72
        when (call.method) {
            "start" -> start(width, height, result)
            "resize" -> {
                MirillaService.resize(width, height)
                result.success(null)
            }
            "stop" -> {
                MirillaService.stop(context)
                result.success(null)
            }
            "running" -> result.success(MirillaService.running)
            else -> result.notImplemented()
        }
    }

    private fun start(width: Int, height: Int, result: MethodChannel.Result) {
        if (MirillaService.running) {
            MirillaService.resize(width, height)
            result.success(true)
            return
        }
        val activity = GlazEngine.activity
        if (activity == null || pending != null) {
            result.success(false)
            return
        }
        pending = result
        pendingWidth = width
        pendingHeight = height
        try {
            val mpm = context.getSystemService(MediaProjectionManager::class.java)
            activity.startActivityForResult(mpm.createScreenCaptureIntent(), REQUEST)
        } catch (e: Exception) {
            Log.w(TAG, "no consent screen: $e")
            pending = null
            result.success(false)
        }
    }

    /** MainActivity passes every result here first; true when it was ours. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val result = pending ?: return true
        pending = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            result.success(false)
            return true
        }
        MirillaService.start(context, resultCode, data, pendingWidth, pendingHeight)
        result.success(true)
        return true
    }

    fun close() {
        sink = null
        pending?.success(false)
        pending = null
        MirillaService.stop(context)
    }

    companion object {
        private const val TAG = "Mirilla"
        private const val REQUEST = 0x4D49 // "MI"
        private val main = Handler(Looper.getMainLooper())

        @Volatile
        private var sink: EventChannel.EventSink? = null

        /** A frame, or the capture's end (empty), to Dart on its thread. */
        fun emit(bytes: ByteArray) {
            main.post { sink?.success(bytes) }
        }
    }
}
