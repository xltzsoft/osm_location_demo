package cn.stzo.velo

import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Color
import android.graphics.PixelFormat
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.view.Gravity
import android.view.LayoutInflater
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.TextView
import kotlin.math.abs


class FloatingWindowService : Service() {

    private var windowManager: WindowManager? = null
    private var floatingView: View? = null
    private var tvPrimary: TextView? = null
    private var tvPrimaryUnit: TextView? = null
    private var tvSecondary: TextView? = null
    private var btnRecord: Button? = null
    private var params: WindowManager.LayoutParams? = null
    
    // Handler for smooth UI updates (won't block touch events)
    private val uiHandler = Handler(Looper.getMainLooper())

    // Track state
    private var isBatteryConnected = false
    private var currentSpeed = 0.0
    private var currentBattery = 0
    private var isRecording = false

    companion object {
        const val ACTION_UPDATE_DATA = "cn.stzo.velo.UPDATE_DATA"
        const val ACTION_RECORD_TOGGLE = "cn.stzo.velo.RECORD_TOGGLE"
        const val ACTION_EXIT_FLOATING = "cn.stzo.velo.EXIT_FLOATING"
        
        // Static instance for direct access (no broadcast overhead)
        @Volatile
        var instance: FloatingWindowService? = null
            private set
    }
    
    // Direct update method - called from MainActivity without broadcast
    fun updateData(speed: Double, battery: Int, recording: Boolean, batteryConnected: Boolean) {
        currentSpeed = speed
        currentBattery = battery
        isBatteryConnected = batteryConnected
        
        // Post UI update to handler (non-blocking)
        uiHandler.post {
            updateDisplay()
            // Only update button if state changed from external source
            if (isRecording != recording) {
                isRecording = recording
                updateRecordButton()
            }
        }
    }

    // BroadcastReceiver to receive data updates
    private val updateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == ACTION_UPDATE_DATA) {
                // Update state variables
                currentSpeed = intent.getDoubleExtra("speed", currentSpeed)
                currentBattery = intent.getIntExtra("battery", currentBattery)
                val newRecording = intent.getBooleanExtra("is_recording", isRecording)
                isBatteryConnected = intent.getBooleanExtra("battery_connected", isBatteryConnected)
                
                // Post UI update to handler (non-blocking)
                uiHandler.post {
                    updateDisplay()
                    // Only update button if state changed (avoid overwriting optimistic update)
                    if (isRecording != newRecording) {
                        isRecording = newRecording
                        updateRecordButton()
                    }
                }
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? {
        return null
    }

    override fun onCreate() {
        super.onCreate()
        instance = this  // Set static instance for direct access
        windowManager = getSystemService(WINDOW_SERVICE) as WindowManager
        
        // Inflate Layout
        floatingView = LayoutInflater.from(this).inflate(R.layout.floating_window, null)

        // Find Views
        tvPrimary = floatingView?.findViewById(R.id.tvPrimary)
        tvPrimaryUnit = floatingView?.findViewById(R.id.tvPrimaryUnit)
        tvSecondary = floatingView?.findViewById(R.id.tvSecondary)
        btnRecord = floatingView?.findViewById(R.id.btnRecord)

        // Layout Params
        val layoutFlag = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }

        params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            layoutFlag,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT
        )

        params!!.gravity = Gravity.TOP or Gravity.START
        params!!.x = 100
        params!!.y = 100

        // Add View
        windowManager?.addView(floatingView, params)

        setupTouchListeners()
        registerUpdateReceiver()
    }

    private fun registerUpdateReceiver() {
        val filter = IntentFilter(ACTION_UPDATE_DATA)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(updateReceiver, filter, Context.RECEIVER_EXPORTED)
        } else {
            registerReceiver(updateReceiver, filter)
        }
    }

    private fun setupTouchListeners() {
        var initialX = 0
        var initialY = 0
        var initialTouchX = 0f
        var initialTouchY = 0f
        var isDragging = false

        // Root view touch listener for dragging and tap-to-exit
        floatingView?.setOnTouchListener { v, event ->
            when (event.action) {
                MotionEvent.ACTION_DOWN -> {
                    initialX = params!!.x
                    initialY = params!!.y
                    initialTouchX = event.rawX
                    initialTouchY = event.rawY
                    isDragging = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val deltaX = abs(event.rawX - initialTouchX)
                    val deltaY = abs(event.rawY - initialTouchY)
                    if (deltaX > 10 || deltaY > 10) {
                        isDragging = true
                    }
                    if (isDragging) {
                        params!!.x = initialX + (event.rawX - initialTouchX).toInt()
                        params!!.y = initialY + (event.rawY - initialTouchY).toInt()
                        windowManager?.updateViewLayout(floatingView, params)
                    }
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (!isDragging) {
                        // Tap detected on root - exit floating
                        exitFloatingWindow()
                    }
                    true
                }
                else -> false
            }
        }

        // Button listener - intercept touch to prevent root from getting it
        btnRecord?.setOnTouchListener { v, event ->
            when (event.action) {
                MotionEvent.ACTION_DOWN -> true
                MotionEvent.ACTION_UP -> {
                    // OPTIMISTIC UPDATE: Update UI immediately without waiting for Flutter
                    isRecording = !isRecording
                    updateRecordButton()
                    
                    // Then notify Flutter (async, no waiting)
                    val intent = Intent(ACTION_RECORD_TOGGLE)
                    intent.setPackage(packageName)
                    sendBroadcast(intent)
                    true
                }
                else -> false
            }
        }
    }

    private fun exitFloatingWindow() {
        // Remove the view first to ensure it disappears
        try {
            if (floatingView != null) {
                windowManager?.removeView(floatingView)
                floatingView = null
            }
        } catch (e: Exception) {
            // View already removed
        }
        
        // Send broadcast to notify Flutter
        val broadcastIntent = Intent(ACTION_EXIT_FLOATING)
        broadcastIntent.setPackage(packageName)
        sendBroadcast(broadcastIntent)
        
        // Directly launch MainActivity from Service (more reliable than broadcast)
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        startActivity(launchIntent)
        
        // Stop this service
        stopSelf()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Initial data can still be passed via startService, but updates use broadcast
        if (intent != null && intent.hasExtra("speed")) {
            currentSpeed = intent.getDoubleExtra("speed", currentSpeed)
            currentBattery = intent.getIntExtra("battery", currentBattery)
            isRecording = intent.getBooleanExtra("is_recording", isRecording)
            isBatteryConnected = intent.getBooleanExtra("battery_connected", isBatteryConnected)
            
            updateDisplay()
            updateRecordButton()
        }
        return START_NOT_STICKY
    }

    private fun updateDisplay() {
        if (isBatteryConnected && currentBattery >= 0) {
            // Battery is primary, speed is secondary
            tvPrimary?.text = "$currentBattery"
            val batteryColor = getColorByBattery(currentBattery)
            tvPrimary?.setTextColor(batteryColor)
            tvPrimaryUnit?.text = "%"
            tvPrimaryUnit?.setTextColor(setAlpha(batteryColor, 180))
            
            if (currentSpeed >= 0) {
                tvSecondary?.text = String.format("%.1f km/h", currentSpeed)
                tvSecondary?.setTextColor(getColorBySpeed(currentSpeed))
            }
        } else {
            // Speed is primary, battery shows "--"
            val speed = if (currentSpeed >= 0) currentSpeed else 0.0
            tvPrimary?.text = String.format("%.1f", speed)
            val speedColor = getColorBySpeed(speed)
            tvPrimary?.setTextColor(speedColor)
            tvPrimaryUnit?.text = "km/h"
            tvPrimaryUnit?.setTextColor(setAlpha(speedColor, 180))
            
            tvSecondary?.text = "电池: --"
            tvSecondary?.setTextColor(0xFF888888.toInt())
        }
    }

    private fun updateRecordButton() {
        if (isRecording) {
            btnRecord?.text = "停止录制"
            btnRecord?.setBackgroundResource(R.drawable.record_stop_bg)
        } else {
            btnRecord?.text = "开始录制"
            btnRecord?.setBackgroundResource(R.drawable.record_button_bg)
        }
    }

    /**
     * Color gradient for speed: Green (0) -> Yellow (40) -> Red (60+)
     */
    private fun getColorBySpeed(speed: Double): Int {
        val s = speed.coerceIn(0.0, 60.0)
        return when {
            s < 40 -> lerpColor(0xFF4CAF50.toInt(), 0xFFFFEB3B.toInt(), (s / 40).toFloat())
            else -> lerpColor(0xFFFFEB3B.toInt(), 0xFFF44336.toInt(), ((s - 40) / 20).toFloat())
        }
    }

    /**
     * Color gradient for battery: Red (<10) -> Yellow (<20) -> Green (>=20)
     */
    private fun getColorByBattery(battery: Int): Int {
        return when {
            battery < 10 -> 0xFFF44336.toInt() // Red
            battery < 20 -> 0xFFFFEB3B.toInt() // Yellow
            else -> 0xFF4CAF50.toInt() // Green
        }
    }

    private fun lerpColor(colorA: Int, colorB: Int, t: Float): Int {
        val alpha = ((Color.alpha(colorA) * (1 - t)) + (Color.alpha(colorB) * t)).toInt()
        val red = ((Color.red(colorA) * (1 - t)) + (Color.red(colorB) * t)).toInt()
        val green = ((Color.green(colorA) * (1 - t)) + (Color.green(colorB) * t)).toInt()
        val blue = ((Color.blue(colorA) * (1 - t)) + (Color.blue(colorB) * t)).toInt()
        return Color.argb(alpha, red, green, blue)
    }

    private fun setAlpha(color: Int, alpha: Int): Int {
        return Color.argb(alpha, Color.red(color), Color.green(color), Color.blue(color))
    }

    override fun onDestroy() {
        super.onDestroy()
        instance = null  // Clear static instance
        try {
            unregisterReceiver(updateReceiver)
        } catch (e: Exception) {
            // Receiver already unregistered
        }
        try {
            if (floatingView != null) {
                windowManager?.removeView(floatingView)
                floatingView = null
            }
        } catch (e: Exception) {
            // View already removed
        }
    }
}
