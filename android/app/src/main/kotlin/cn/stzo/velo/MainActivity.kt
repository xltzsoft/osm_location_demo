package cn.stzo.velo

import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.annotation.NonNull
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity: FlutterActivity() {
    private val CHANNEL = "cn.stzo.velo/pip"
    private val ACTION_RECORD_TOGGLE = "cn.stzo.velo.RECORD_TOGGLE"
    private val ACTION_EXIT_FLOATING = "cn.stzo.velo.EXIT_FLOATING"
    private var methodChannel: MethodChannel? = null

    private val pipReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                ACTION_RECORD_TOGGLE -> methodChannel?.invokeMethod("onRecordToggle", null)
                ACTION_EXIT_FLOATING -> {
                    // Stop the floating service FIRST to ensure window is removed
                    stopFloatingService()
                    // Then notify Flutter
                    methodChannel?.invokeMethod("onExitFloating", null)
                    // Bring app to foreground with robust flags
                    val bringToFrontIntent = Intent(this@MainActivity, MainActivity::class.java).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
                        addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    }
                    startActivity(bringToFrontIntent)
                }
            }
        }
    }

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        methodChannel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "enableFloating" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(this)) {
                         val intent = Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName"))
                         startActivity(intent)
                         result.error("PERMISSION_NEEDED", "Overlay permission needed", null)
                    } else {
                         startFloatingService()
                         moveTaskToBack(true)
                         result.success(null)
                    }
                }
                "disableFloating" -> {
                    stopFloatingService()
                    result.success(null)
                }
                "updateFloatingData" -> {
                    val speed = call.argument<Double>("speed") ?: 0.0
                    val battery = call.argument<Int>("battery") ?: 0
                    val isRecording = call.argument<Boolean>("isRecording") ?: false
                    val batteryConnected = call.argument<Boolean>("batteryConnected") ?: false
                    updateFloatingService(speed, battery, isRecording, batteryConnected)
                    result.success(null)
                }
                // Keep PiP methods for backward compatibility or safety, but they won't be used for the floating window
                "enterPip" -> result.notImplemented()
                else -> result.notImplemented()
            }
        }

        val filter = IntentFilter().apply {
            addAction(ACTION_RECORD_TOGGLE)
            addAction(ACTION_EXIT_FLOATING)
        }
        if (Build.VERSION.SDK_INT >= 33) {
             registerReceiver(pipReceiver, filter, Context.RECEIVER_EXPORTED)
        } else {
             registerReceiver(pipReceiver, filter)
        }
    }

    private fun startFloatingService() {
        val intent = Intent(this, FloatingWindowService::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
            startService(intent)
        } else {
            startService(intent)
        }
    }

    private fun stopFloatingService() {
        val intent = Intent(this, FloatingWindowService::class.java)
        stopService(intent)
    }

    private fun updateFloatingService(speed: Double, battery: Int, isRecording: Boolean, batteryConnected: Boolean) {
        // Use direct method call instead of broadcast (zero overhead)
        FloatingWindowService.instance?.updateData(speed, battery, isRecording, batteryConnected)
    }

    override fun onDestroy() {
        super.onDestroy()
        try {
            unregisterReceiver(pipReceiver)
        } catch (e: Exception) {
            // ignore
        }
    }
}
