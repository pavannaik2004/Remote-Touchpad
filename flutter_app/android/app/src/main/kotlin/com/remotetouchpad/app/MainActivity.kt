package com.remotetouchpad.app

import android.net.wifi.WifiManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    private val CHANNEL = "com.remotetouchpad/multicast_lock"
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquire" -> {
                        try {
                            val wifiManager =
                                applicationContext.getSystemService(WIFI_SERVICE) as WifiManager
                            multicastLock =
                                wifiManager.createMulticastLock("RemoteTouchpadDiscovery")
                            multicastLock?.setReferenceCounted(false)
                            multicastLock?.acquire()
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("LOCK_ERROR", e.message, null)
                        }
                    }
                    "release" -> {
                        multicastLock?.release()
                        multicastLock = null
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
