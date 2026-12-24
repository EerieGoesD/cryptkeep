package com.eerie.cryptkeep

import android.annotation.SuppressLint
import android.os.Bundle
import android.provider.Settings
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    // The AppGallery and Amazon builds' purchase code. A no-op class of the same name in
    // every other build (src/standard).
    private val store = StoreBridge(this)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        store.onCreate()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        // The phone's own ID for this app, the same after a reinstall. Only a
        // hash of it leaves the app: the free trial's start is kept under it.
        MethodChannel(messenger, "cryptkeep/device").setMethodCallHandler { call, result ->
            if (call.method == "id") result.success(deviceId()) else result.notImplemented()
        }
        store.register(messenger)
    }

    @SuppressLint("HardwareIds")
    private fun deviceId(): String? =
        Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID)
}
