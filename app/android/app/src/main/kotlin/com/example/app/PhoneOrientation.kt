package com.example.app

import android.app.Activity
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.view.Surface
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

internal class PhoneOrientation(
    private val activity: Activity,
    messenger: BinaryMessenger
) : EventChannel.StreamHandler, SensorEventListener {
    private val sensorManager = activity.getSystemService(SensorManager::class.java)
    private val channel = EventChannel(messenger, "hexapod/orientation")
    private val deviceMatrix = FloatArray(9)
    private val screenMatrix = FloatArray(9)
    private val angles = FloatArray(3)
    private var sink: EventChannel.EventSink? = null

    init {
        channel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        val sensor = sensorManager?.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
        if (sensor == null || !sensorManager.registerListener(this, sensor, 50_000)) {
            events.error("unavailable", "Game rotation vector sensor unavailable.", null)
            events.endOfStream()
            return
        }
        sink = events
    }

    override fun onSensorChanged(event: SensorEvent) {
        val events = sink ?: return
        SensorManager.getRotationMatrixFromVector(deviceMatrix, event.values)
        val rotation = activity.window.decorView.display?.rotation ?: Surface.ROTATION_0
        val (xAxis, yAxis) = when (rotation) {
            Surface.ROTATION_90 -> SensorManager.AXIS_Y to SensorManager.AXIS_MINUS_X
            Surface.ROTATION_180 -> SensorManager.AXIS_MINUS_X to SensorManager.AXIS_MINUS_Y
            Surface.ROTATION_270 -> SensorManager.AXIS_MINUS_Y to SensorManager.AXIS_X
            else -> SensorManager.AXIS_X to SensorManager.AXIS_Y
        }
        SensorManager.remapCoordinateSystem(deviceMatrix, xAxis, yAxis, screenMatrix)
        SensorManager.getOrientation(screenMatrix, angles)
        events.success(listOf(
            Math.toDegrees(angles[0].toDouble()),
            Math.toDegrees(angles[1].toDouble()),
            Math.toDegrees(angles[2].toDouble()),
            rotation
        ))
    }

    override fun onAccuracyChanged(sensor: Sensor, accuracy: Int) = Unit

    override fun onCancel(arguments: Any?) {
        sink = null
        sensorManager?.unregisterListener(this)
    }

    fun close() {
        onCancel(null)
        channel.setStreamHandler(null)
    }
}
