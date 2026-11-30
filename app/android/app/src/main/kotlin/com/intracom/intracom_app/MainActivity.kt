package com.intracom.intracom_app

import android.app.KeyguardManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.RingtoneManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.intracom/native_alerts"
        private const val CALL_CHANNEL_ID = "intracom_calls_v2"
        private const val MSG_CHANNEL_ID = "intracom_messages_v2"
        private const val CALL_NOTIF_ID = 2001
        private var msgNotifSeq = 3000
    }

    private var toneGenerator: ToneGenerator? = null
    private var ringbackHandler: Handler? = null
    private var ringbackRunnable: Runnable? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        createNotificationChannels()

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "startKeepAliveService" -> {
                    try {
                        val intent = Intent(this, IntraComKeepAliveService::class.java)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "stopKeepAliveService" -> {
                    try {
                        stopService(Intent(this, IntraComKeepAliveService::class.java))
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "isDeviceLocked" -> {
                    result.success(isScreenLockedOrOff())
                }
                "showIncomingCallNotification" -> {
                    val callerName = call.argument<String>("callerName") ?: "IntraCom User"
                    val callerNumber = call.argument<String>("callerNumber") ?: ""
                    val isVideo = call.argument<Boolean>("isVideo") ?: false
                    showIncomingCallNotification(callerName, callerNumber, isVideo)
                    result.success(true)
                }
                "cancelIncomingCallNotification" -> {
                    val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    nm.cancel(CALL_NOTIF_ID)
                    result.success(true)
                }
                "showMessageNotification" -> {
                    val senderName = call.argument<String>("senderName") ?: "New Message"
                    val text = call.argument<String>("text") ?: ""
                    showMessageNotification(senderName, text)
                    result.success(true)
                }
                "setShowWhenLocked" -> {
                    val enable = call.argument<Boolean>("enable") ?: false
                    applyLockScreenFlags(enable)
                    result.success(true)
                }
                "setSpeakerphoneOn" -> {
                    val enable = call.argument<Boolean>("enable") ?: false
                    applySpeakerphone(enable)
                    result.success(true)
                }
                "startRingback" -> {
                    startAndroidRingback()
                    result.success(true)
                }
                "stopRingback" -> {
                    stopAndroidRingback()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun startAndroidRingback() {
        stopAndroidRingback()
        try {
            val tg = ToneGenerator(AudioManager.STREAM_VOICE_CALL, 65)
            toneGenerator = tg
            val handler = Handler(Looper.getMainLooper())
            ringbackHandler = handler
            val runnable = object : Runnable {
                override fun run() {
                    try {
                        toneGenerator?.startTone(ToneGenerator.TONE_SUP_RINGTONE, 1000)
                        ringbackHandler?.postDelayed(this, 3200)
                    } catch (_: Exception) {}
                }
            }
            ringbackRunnable = runnable
            handler.post(runnable)
        } catch (_: Exception) {}
    }

    private fun stopAndroidRingback() {
        try {
            ringbackRunnable?.let { ringbackHandler?.removeCallbacks(it) }
            ringbackRunnable = null
            ringbackHandler = null
            toneGenerator?.stopTone()
            toneGenerator?.release()
            toneGenerator = null
        } catch (_: Exception) {}
    }

    private fun applySpeakerphone(enable: Boolean) {
        try {
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            am.mode = AudioManager.MODE_IN_COMMUNICATION
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val devices = am.availableCommunicationDevices
                val currentType = am.communicationDevice?.type
                if (enable) {
                    val speaker = devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                    if (speaker != null && currentType != AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) {
                        am.setCommunicationDevice(speaker)
                    }
                } else {
                    val external = devices.firstOrNull {
                        it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                        it.type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                        it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                        it.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES
                    }
                    if (external != null) {
                        if (currentType != external.type) {
                            am.setCommunicationDevice(external)
                        }
                    } else {
                        val earpiece = devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE }
                        if (earpiece != null) {
                            if (currentType != AudioDeviceInfo.TYPE_BUILTIN_EARPIECE) {
                                am.setCommunicationDevice(earpiece)
                            }
                        } else {
                            am.clearCommunicationDevice()
                        }
                    }
                }
            }
            @Suppress("DEPRECATION")
            am.isSpeakerphoneOn = enable
        } catch (_: Exception) {}
    }

    private fun isScreenLockedOrOff(): Boolean {
        val km = getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        val isLocked = km.isKeyguardLocked
        val isOff = !pm.isInteractive
        return isLocked || isOff
    }

    private fun applyLockScreenFlags(enable: Boolean) {
        runOnUiThread {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                setShowWhenLocked(enable)
                setTurnScreenOn(enable)
            }
            if (enable) {
                window.addFlags(
                    WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON or
                        WindowManager.LayoutParams.FLAG_ALLOW_LOCK_WHILE_SCREEN_ON
                )
            } else {
                window.clearFlags(
                    WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON or
                        WindowManager.LayoutParams.FLAG_ALLOW_LOCK_WHILE_SCREEN_ON
                )
            }
        }
    }

    private fun showIncomingCallNotification(callerName: String, callerNumber: String, isVideo: Boolean) {
        val fullScreenIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
            putExtra("incoming_call", true)
        }
        val fullScreenPendingIntent = PendingIntent.getActivity(
            this,
            101,
            fullScreenIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val locked = isScreenLockedOrOff()
        if (locked) {
            applyLockScreenFlags(true)
        }

        val ringtoneUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
        val title = if (isVideo) "Incoming Video Call" else "Incoming IntraCom Call"
        val builder = NotificationCompat.Builder(this, CALL_CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText("$callerName ($callerNumber)")
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setAutoCancel(true)
            .setSound(ringtoneUri)
            .setVibrate(longArrayOf(0, 600, 400, 600, 400))
            .setContentIntent(fullScreenPendingIntent)
            .setFullScreenIntent(fullScreenPendingIntent, true)

        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(CALL_NOTIF_ID, builder.build())

        // If device is locked, also launch MainActivity immediately so full-screen call UI appears over lockscreen
        if (locked) {
            try {
                startActivity(fullScreenIntent)
            } catch (_: Exception) {}
        }
    }

    private fun showMessageNotification(senderName: String, text: String) {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            102,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val soundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
        val notification = NotificationCompat.Builder(this, MSG_CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(senderName)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setAutoCancel(true)
            .setSound(soundUri)
            .setVibrate(longArrayOf(0, 250, 150, 250))
            .setContentIntent(pendingIntent)
            .build()

        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        msgNotifSeq = if (msgNotifSeq > 3999) 3000 else msgNotifSeq + 1
        nm.notify(msgNotifSeq, notification)
    }

    private fun createNotificationChannels() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

            val ringtoneUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
            val callChannel = NotificationChannel(
                CALL_CHANNEL_ID,
                "Incoming Calls",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Full-screen & heads-up notifications for incoming IntraCom calls"
                lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
                setSound(
                    ringtoneUri,
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                enableVibration(true)
                vibrationPattern = longArrayOf(0, 600, 400, 600, 400)
            }
            nm.createNotificationChannel(callChannel)

            val msgSoundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            val msgChannel = NotificationChannel(
                MSG_CHANNEL_ID,
                "Messages",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Notifications for incoming IntraCom messages"
                lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
                setSound(
                    msgSoundUri,
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                enableVibration(true)
            }
            nm.createNotificationChannel(msgChannel)
        }
    }
}
