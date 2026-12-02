package com.example.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var robotWifi: RobotWifi? = null
    private var phoneOrientation: PhoneOrientation? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        robotWifi = RobotWifi(this, messenger)
        phoneOrientation = PhoneOrientation(this, messenger)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        robotWifi?.onRequestPermissionsResult(requestCode)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        robotWifi?.close()
        robotWifi = null
        phoneOrientation?.close()
        phoneOrientation = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
