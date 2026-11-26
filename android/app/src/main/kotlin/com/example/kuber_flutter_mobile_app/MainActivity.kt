package com.example.kuber_flutter_mobile_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val METHOD_CHANNEL = "com.kuber.app/payment_bridge"
    private val EVENT_CHANNEL = "com.kuber.app/payment_events"
    private var eventSink: EventChannel.EventSink? = null

    private val paymentReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == "com.kuber.app.PAYMENT_DETECTED") {
                val payload = mapOf(
                    "amount" to intent.getDoubleExtra("amount", 0.0),
                    "merchant" to (intent.getStringExtra("merchant") ?: "UPI Merchant"),
                    "rawText" to (intent.getStringExtra("rawText") ?: "")
                )
                eventSink?.success(payload)
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openNotificationAccessSettings" -> {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        result.success(true)
                    }
                    "isNotificationServiceEnabled" -> {
                        val flat = Settings.Secure.getString(
                            contentResolver,
                            "enabled_notification_listeners"
                        )
                        val enabled = flat != null && flat.contains(packageName)
                        result.success(enabled)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    val filter = IntentFilter("com.kuber.app.PAYMENT_DETECTED")
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        registerReceiver(paymentReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
                    } else {
                        registerReceiver(paymentReceiver, filter)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    try {
                        unregisterReceiver(paymentReceiver)
                    } catch (_: Exception) {}
                    eventSink = null
                }
            })
    }
}
