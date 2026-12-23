package com.example.like_tv

import android.content.res.Configuration
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "libretv/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "isTV") {
                    val type = resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK
                    result.success(type == Configuration.UI_MODE_TYPE_TELEVISION ||
                        packageManager.hasSystemFeature("android.software.leanback"))
                } else result.notImplemented()
            }
    }
}
