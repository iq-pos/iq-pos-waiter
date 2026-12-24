package com.example.pos_subterminal_app

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var appUpdateChannel: AppUpdateChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val appUpdate = AppUpdateChannel(applicationContext)
        appUpdate.activity = this
        appUpdateChannel = appUpdate

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            AppUpdateChannel.METHOD_CHANNEL
        ).setMethodCallHandler(appUpdate)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            ExternalLinksChannel.METHOD_CHANNEL
        ).setMethodCallHandler(ExternalLinksChannel(applicationContext))
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        appUpdateChannel?.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        appUpdateChannel?.activity = null
        appUpdateChannel = null
        super.onDestroy()
    }
}
