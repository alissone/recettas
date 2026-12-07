package com.example.recettas

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // When this APK was compiled (app/build.gradle.kts: BUILD_TIME).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "recettas/build")
            .setMethodCallHandler { call, result ->
                if (call.method == "buildTime") result.success(BuildConfig.BUILD_TIME)
                else result.notImplemented()
            }
    }
}
