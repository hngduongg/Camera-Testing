package com.dart.camera.testing

import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Cầu nối Dart <-> Kotlin theo đúng hợp đồng của app Camera Testing:
 * - MethodChannel `com.dart.camera.testing/camera`
 * - EventChannel `com.dart.camera.testing/camera/events`
 * - PlatformView `com.dart.camera.testing/preview`
 */
class CameraPlugin(
    private val activity: MainActivity,
    private val engine: CameraEngine,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    fun register(flutterEngine: FlutterEngine) {
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler(this)
        EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(this)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            PREVIEW_VIEW,
            CameraPreviewViewFactory(engine),
        )
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
        fun stringArg(name: String): String? = args[name] as? String
        fun doubleArg(name: String): Double? = (args[name] as? Number)?.toDouble()
        fun intArg(name: String): Int? = (args[name] as? Number)?.toInt()
        fun boolArg(name: String): Boolean = args[name] as? Boolean ?: false

        fun <T> reply(outcome: Result<T>) {
            outcome.fold(
                onSuccess = { value -> result.success(value) },
                onFailure = { error ->
                    val cameraError = error as? CameraException
                    result.error(
                        cameraError?.code ?: "camera_error",
                        cameraError?.message ?: "Lỗi máy ảnh: ${error.message}",
                        null,
                    )
                },
            )
        }

        when (call.method) {
            "getCapabilities" -> engine.capabilities { reply(it) }

            "requestPermissions" -> engine.requestPermissions { reply(it) }

            "setLensFacing" -> {
                val facing = stringArg("facing")
                if (facing == null) {
                    result.error("invalid_argument", "Thiếu tham số facing.", null)
                } else {
                    engine.setLensFacing(facing) { reply(it) }
                }
            }

            "setMode" -> {
                val mode = stringArg("mode")
                if (mode == null) {
                    result.error("invalid_argument", "Thiếu tham số mode.", null)
                } else {
                    engine.setMode(mode) { reply(it) }
                }
            }

            "setFlashMode" -> {
                val mode = stringArg("mode")
                if (mode == null) {
                    result.error("invalid_argument", "Thiếu tham số mode.", null)
                } else {
                    engine.setFlashMode(mode) { reply(it) }
                }
            }

            "setZoom" -> {
                val zoom = doubleArg("zoom")
                if (zoom == null) {
                    result.error("invalid_argument", "Thiếu tham số zoom.", null)
                } else {
                    engine.setZoom(zoom) { reply(it) }
                }
            }

            "setVideoQuality" -> {
                val key = stringArg("key")
                if (key == null) {
                    result.error("invalid_argument", "Thiếu tham số key.", null)
                } else {
                    engine.setVideoQuality(key) { reply(it) }
                }
            }

            "setHdrMode" -> {
                val mode = stringArg("mode")
                if (mode == null) {
                    result.error("invalid_argument", "Thiếu tham số mode.", null)
                } else {
                    engine.setHdrMode(mode) { reply(it) }
                }
            }

            "focusAt" -> {
                val x = doubleArg("x")
                val y = doubleArg("y")
                if (x == null || y == null) {
                    result.error(
                        "invalid_argument",
                        "Thiếu tham số x/y để lấy nét.",
                        null,
                    )
                } else {
                    engine.focusAt(x, y) { reply(it) }
                }
            }

            "takePhoto" -> engine.takePhoto(stringArg("format") ?: "jpg") { reply(it) }

            "startRecording" ->
                engine.startRecording(stringArg("format") ?: "mp4") { reply(it) }

            "stopRecording" -> engine.stopRecording { reply(it) }

            "getRecentMedia" -> {
                MediaService.recentMedia(
                    context = activity,
                    limit = intArg("limit") ?: 30,
                ) { items -> result.success(items) }
            }

            "openMedia" -> {
                val opened = MediaService.openMedia(
                    activity = activity,
                    uriText = stringArg("uri"),
                    path = stringArg("path"),
                    isVideo = boolArg("isVideo"),
                )
                result.success(opened)
            }

            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        engine.eventSink = events
        engine.capabilities { outcome ->
            outcome.onSuccess { capabilities ->
                events?.success(
                    mapOf(
                        "type" to "capabilities",
                        "capabilities" to capabilities,
                    ),
                )
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        engine.eventSink = null
    }

    companion object {
        const val METHOD_CHANNEL = "com.dart.camera.testing/camera"
        const val EVENT_CHANNEL = "com.dart.camera.testing/camera/events"
        const val PREVIEW_VIEW = "com.dart.camera.testing/preview"
    }
}
