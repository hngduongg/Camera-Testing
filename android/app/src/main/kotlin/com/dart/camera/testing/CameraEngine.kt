package com.dart.camera.testing

import android.Manifest
import android.annotation.SuppressLint
import android.content.ContentValues
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.hardware.camera2.CameraCharacteristics
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Size
import android.view.Surface
import androidx.camera.camera2.interop.Camera2CameraInfo
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.Camera
import androidx.camera.core.CameraInfo
import androidx.camera.core.CameraSelector
import androidx.camera.core.ExperimentalGetImage
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.Preview
import androidx.camera.core.UseCase
import androidx.camera.extensions.ExtensionMode
import androidx.camera.extensions.ExtensionsManager
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.video.DynamicRange
import androidx.camera.video.MediaStoreOutputOptions
import androidx.camera.video.Quality
import androidx.camera.video.QualitySelector
import androidx.camera.video.Recorder
import androidx.camera.video.Recording
import androidx.camera.video.VideoCapture
import androidx.camera.video.VideoRecordEvent
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.exifinterface.media.ExifInterface
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.common.InputImage
import io.flutter.plugin.common.EventChannel
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class CameraException(
    val code: String,
    override val message: String,
) : Exception(message) {
    companion object {
        fun unsupported(message: String) = CameraException("unsupported", message)
        fun unavailable(message: String) = CameraException("unavailable", message)
        fun failed(message: String) = CameraException("camera_error", message)
    }
}

/**
 * Máy ảnh gốc Android viết bằng Kotlin/CameraX.
 *
 * Chỉ báo khả năng mà CameraX/Camera2/Extensions của máy thật sự hỗ trợ:
 * Ban đêm/Chân dung chỉ bật khi Extensions có NIGHT/BOKEH, HDR chỉ liệt kê
 * dải động Recorder báo hỗ trợ, độ phân giải video kèm kích thước thật lấy
 * từ bảng kích thước của cảm biến. Không hỗ trợ thì trả lỗi tiếng Việt rõ
 * ràng qua kênh nền tảng, không giả lập tính năng.
 */
@OptIn(ExperimentalCamera2Interop::class)
class CameraEngine(private val activity: MainActivity) {
    private val context = activity.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val mainExecutor = ContextCompat.getMainExecutor(context)
    private val backgroundExecutor = Executors.newSingleThreadExecutor()
    private val analysisExecutor = Executors.newSingleThreadExecutor()

    var eventSink: EventChannel.EventSink? = null

    private var provider: ProcessCameraProvider? = null
    private var extensionsManager: ExtensionsManager? = null
    private var initializing = false
    private var initialized = false
    private val initializeCallbacks = mutableListOf<(Result<Unit>) -> Unit>()

    private var previewView: PreviewView? = null
    private var camera: Camera? = null
    private var imageCapture: ImageCapture? = null
    private var videoCapture: VideoCapture<Recorder>? = null

    private var facing: String = "back"
    private var mode: String = "photo"
    private var flashMode: String = "off"
    private var zoomLinear: Double = 0.0
    private var selectedQualityKey: String? = null
    private var hdrMode: String = "sdr"

    private var recording: Recording? = null
    private var recordingName: String = ""
    private var startCallback: ((Result<Boolean>) -> Unit)? = null
    private var stopCallback: ((Result<Map<String, Any?>>) -> Unit)? = null
    private var startReplied = false

    private val barcodeScanner by lazy {
        BarcodeScanning.getClient(
            com.google.mlkit.vision.barcode.BarcodeScannerOptions.Builder()
                .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
                .build(),
        )
    }
    private var lastQrValue: String? = null
    private var lastQrAtMs: Long = 0L
    private var disposed = false

    private data class VideoQualityOption(
        val key: String,
        val label: String,
        val width: Int,
        val height: Int,
        val quality: Quality,
    )

    private data class State(
        val facing: String,
        val mode: String,
        val flashMode: String,
        val zoomLinear: Double,
        val selectedQualityKey: String?,
        val hdrMode: String,
    )

    private fun currentState() = State(
        facing = facing,
        mode = mode,
        flashMode = flashMode,
        zoomLinear = zoomLinear,
        selectedQualityKey = selectedQualityKey,
        hdrMode = hdrMode,
    )

    private fun restoreState(state: State) {
        facing = state.facing
        mode = state.mode
        flashMode = state.flashMode
        zoomLinear = state.zoomLinear
        selectedQualityKey = state.selectedQualityKey
        hdrMode = state.hdrMode
    }

    // ------------------------------------------------------------------ khởi tạo

    private fun initialize(callback: (Result<Unit>) -> Unit) {
        if (disposed) {
            callback(Result.failure(CameraException.unavailable("Máy ảnh đã đóng.")))
            return
        }
        if (initialized && provider != null) {
            callback(Result.success(Unit))
            return
        }
        initializeCallbacks += callback
        if (initializing) return
        initializing = true

        val providerFuture = ProcessCameraProvider.getInstance(context)
        providerFuture.addListener({
            try {
                val cameraProvider = providerFuture.get()
                provider = cameraProvider
                val extensionsFuture =
                    ExtensionsManager.getInstanceAsync(context, cameraProvider)
                extensionsFuture.addListener({
                    try {
                        extensionsManager = extensionsFuture.get()
                        finishInitialize(Result.success(Unit))
                    } catch (error: Throwable) {
                        // Không có Extensions thì Ban đêm/Chân dung báo không
                        // hỗ trợ; các chế độ còn lại vẫn dùng CameraX thường.
                        extensionsManager = null
                        finishInitialize(Result.success(Unit))
                    }
                }, mainExecutor)
            } catch (error: Throwable) {
                finishInitialize(
                    Result.failure(
                        CameraException.failed(
                            "Không mở được máy ảnh: ${error.message ?: "lỗi không rõ"}",
                        ),
                    ),
                )
            }
        }, mainExecutor)
    }

    private fun finishInitialize(result: Result<Unit>) {
        initializing = false
        if (result.isSuccess) initialized = true
        val callbacks = initializeCallbacks.toList()
        initializeCallbacks.clear()
        callbacks.forEach { it(result) }
        if (result.isSuccess) {
            emitCapabilities()
            bindIfReady { /* Lỗi bind ban đầu được gửi qua sự kiện error. */ }
        }
    }

    fun attachPreview(view: PreviewView) {
        previewView = view
        initialize {
            bindIfReady { }
        }
    }

    fun detachPreview(view: PreviewView) {
        if (previewView !== view) return
        previewView = null
        if (recording == null) {
            provider?.unbindAll()
            camera = null
            imageCapture = null
            videoCapture = null
        }
    }

    fun dispose() {
        disposed = true
        try {
            recording?.stop()
        } catch (_: Throwable) {
            // Đang đóng ứng dụng, không còn nơi nhận lỗi.
        }
        recording = null
        startCallback = null
        stopCallback = null
        provider?.unbindAll()
        try {
            barcodeScanner.close()
        } catch (_: Throwable) {
            // Scanner chưa từng mở thì bỏ qua.
        }
        backgroundExecutor.shutdown()
        analysisExecutor.shutdown()
        eventSink = null
    }

    // ------------------------------------------------------------------ khả năng máy

    fun capabilities(callback: (Result<Map<String, Any?>>) -> Unit) {
        initialize { result ->
            result.fold(
                onSuccess = { callback(Result.success(capabilitiesMap())) },
                onFailure = { callback(Result.failure(it)) },
            )
        }
    }

    private fun cameraInfos(): List<CameraInfo> =
        provider?.availableCameraInfos.orEmpty()

    private fun lensFacingOf(info: CameraInfo): Int? {
        return try {
            Camera2CameraInfo.from(info)
                .getCameraCharacteristic(CameraCharacteristics.LENS_FACING)
        } catch (_: Throwable) {
            null
        }
    }

    private fun hasCamera(facingName: String): Boolean {
        val wanted = if (facingName == "front") {
            CameraCharacteristics.LENS_FACING_FRONT
        } else {
            CameraCharacteristics.LENS_FACING_BACK
        }
        return cameraInfos().any { lensFacingOf(it) == wanted }
    }

    private fun cameraInfoFor(facingName: String): CameraInfo? {
        val wanted = if (facingName == "front") {
            CameraCharacteristics.LENS_FACING_FRONT
        } else {
            CameraCharacteristics.LENS_FACING_BACK
        }
        return cameraInfos().firstOrNull { lensFacingOf(it) == wanted }
            ?: cameraInfos().firstOrNull()
    }

    private fun selectorFor(facingName: String): CameraSelector {
        return CameraSelector.Builder()
            .requireLensFacing(
                if (facingName == "front") {
                    CameraSelector.LENS_FACING_FRONT
                } else {
                    CameraSelector.LENS_FACING_BACK
                },
            )
            .build()
    }

    private fun extensionAvailable(facingName: String, extensionMode: Int): Boolean {
        val manager = extensionsManager ?: return false
        if (!hasCamera(facingName)) return false
        return try {
            manager.isExtensionAvailable(selectorFor(facingName), extensionMode)
        } catch (_: Throwable) {
            false
        }
    }

    private fun videoQualityOptions(info: CameraInfo?): List<VideoQualityOption> {
        if (info == null) return emptyList()
        val dynamicRange = dynamicRangeFor(hdrMode, info) ?: DynamicRange.SDR
        val supported = try {
            Recorder.getVideoCapabilities(info).getSupportedQualities(dynamicRange)
        } catch (_: Throwable) {
            emptyList()
        }
        if (supported.isEmpty()) return emptyList()

        val sizes: List<Size> = try {
            val map = Camera2CameraInfo.from(info).getCameraCharacteristic(
                CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP,
            )
            val recorderSizes = map?.getOutputSizes(MediaRecorder::class.java)
                ?.toList().orEmpty()
            if (recorderSizes.isNotEmpty()) {
                recorderSizes
            } else {
                map?.getOutputSizes(android.graphics.SurfaceTexture::class.java)
                    ?.toList().orEmpty()
            }
        } catch (_: Throwable) {
            emptyList()
        }
        if (sizes.isEmpty()) return emptyList()

        val targets = listOf(
            Triple(Quality.UHD, 3840, 2160),
            Triple(Quality.FHD, 1920, 1080),
            Triple(Quality.HD, 1280, 720),
            Triple(Quality.SD, 720, 480),
        )
        val options = mutableListOf<VideoQualityOption>()
        for ((quality, targetWidth, targetHeight) in targets) {
            if (quality !in supported) continue
            val size = sizes
                .filter { it.height == targetHeight && it.width in targetHeight..targetWidth }
                .maxByOrNull { it.width }
                ?: continue
            options += VideoQualityOption(
                key = "${size.width}x${size.height}",
                label = "${size.height}p",
                width = size.width,
                height = size.height,
                quality = quality,
            )
        }
        return options
    }

    private fun supportedDynamicRanges(info: CameraInfo?): Set<DynamicRange> {
        if (info == null) return setOf(DynamicRange.SDR)
        return try {
            Recorder.getVideoCapabilities(info).supportedDynamicRanges
                .ifEmpty { setOf(DynamicRange.SDR) }
        } catch (_: Throwable) {
            setOf(DynamicRange.SDR)
        }
    }

    private fun hdrModes(info: CameraInfo?): List<String> {
        val ranges = supportedDynamicRanges(info)
        val modes = mutableListOf("sdr")
        val hasHdr = ranges.any {
            it == DynamicRange.HLG_10_BIT ||
                it == DynamicRange.HDR_UNSPECIFIED_10_BIT ||
                it == DynamicRange.DOLBY_VISION_10_BIT
        }
        val hasHdr10 = ranges.any {
            it == DynamicRange.HDR10_10_BIT ||
                it == DynamicRange.HDR10_PLUS_10_BIT
        }
        if (hasHdr) modes += "hdr"
        if (hasHdr10) modes += "hdr10"
        return modes
    }

    private fun dynamicRangeFor(modeName: String, info: CameraInfo?): DynamicRange? {
        val ranges = supportedDynamicRanges(info)
        val candidates = when (modeName) {
            "sdr" -> listOf(DynamicRange.SDR)
            "hdr" -> listOf(
                DynamicRange.HLG_10_BIT,
                DynamicRange.HDR_UNSPECIFIED_10_BIT,
                DynamicRange.DOLBY_VISION_10_BIT,
            )
            "hdr10" -> listOf(
                DynamicRange.HDR10_10_BIT,
                DynamicRange.HDR10_PLUS_10_BIT,
            )
            else -> emptyList()
        }
        return candidates.firstOrNull { it in ranges }
    }

    private fun capabilitiesMap(): Map<String, Any?> {
        val info = cameraInfoFor(facing)
        val qualities = videoQualityOptions(info).map { option ->
            mapOf<String, Any?>(
                "key" to option.key,
                "label" to option.label,
                "width" to option.width,
                "height" to option.height,
            )
        }
        return mapOf(
            "hasFrontCamera" to hasCamera("front"),
            "hasBackCamera" to hasCamera("back"),
            "hasFlash" to (info?.hasFlashUnit() ?: false),
            "supportedVideoQualities" to qualities,
            "supportedHdrModes" to hdrModes(info),
            "supportsNight" to extensionAvailable(facing, ExtensionMode.NIGHT),
            "supportsPortrait" to extensionAvailable(facing, ExtensionMode.BOKEH),
            "supportsQr" to (info != null),
        )
    }

    private fun emitCapabilities() {
        val sink = eventSink ?: return
        if (provider == null) return
        val payload = mapOf(
            "type" to "capabilities",
            "capabilities" to capabilitiesMap(),
        )
        mainHandler.post { sink.success(payload) }
    }

    private fun emitError(message: String) {
        val sink = eventSink ?: return
        val payload = mapOf("type" to "error", "message" to message)
        mainHandler.post { sink.success(payload) }
    }

    private fun hasPermission(permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) ==
            PackageManager.PERMISSION_GRANTED

    private fun reconcileSelections() {
        val info = cameraInfoFor(facing)
        val options = videoQualityOptions(info)
        if (selectedQualityKey == null ||
            options.none { it.key == selectedQualityKey }
        ) {
            selectedQualityKey = options.firstOrNull { it.height == 1080 }?.key
                ?: options.firstOrNull()?.key
        }
        if (hdrMode !in hdrModes(info)) {
            hdrMode = "sdr"
        }
        if (flashMode != "off" && info?.hasFlashUnit() != true) {
            flashMode = "off"
        }
    }

    // ------------------------------------------------------------------ gắn use-case

    private fun targetRotation(): Int =
        previewView?.display?.rotation ?: Surface.ROTATION_0

    private fun bindIfReady(callback: (Result<Unit>) -> Unit) {
        if (previewView == null || !hasPermission(Manifest.permission.CAMERA)) {
            // Chưa có khung xem trước/quyền: trạng thái đã lưu, gắn khi đủ.
            callback(Result.success(Unit))
            return
        }
        initialize { result ->
            result.fold(
                onSuccess = {
                    try {
                        bindNow()
                        callback(Result.success(Unit))
                    } catch (error: Throwable) {
                        val cameraError = error as? CameraException
                            ?: CameraException.failed(
                                "Không mở được máy ảnh: " +
                                    (error.message ?: "lỗi không rõ"),
                            )
                        emitError(cameraError.message)
                        callback(Result.failure(cameraError))
                    }
                },
                onFailure = { callback(Result.failure(it)) },
            )
        }
    }

    private fun bindNow() {
        val cameraProvider = provider
            ?: throw CameraException.unavailable("Máy ảnh chưa sẵn sàng.")
        val view = previewView
            ?: throw CameraException.unavailable("Chưa có khung xem trước máy ảnh.")
        if (!hasCamera(facing)) {
            throw CameraException.unavailable(
                if (facing == "front") {
                    "Máy không có camera trước."
                } else {
                    "Máy không có camera sau."
                },
            )
        }
        reconcileSelections()

        val preview = Preview.Builder()
            .setTargetRotation(targetRotation())
            .build()
            .also { it.setSurfaceProvider(view.surfaceProvider) }

        val useCases = mutableListOf<UseCase>(preview)
        var newImageCapture: ImageCapture? = null
        var newVideoCapture: VideoCapture<Recorder>? = null

        when (mode) {
            "photo", "night", "portrait" -> {
                newImageCapture = ImageCapture.Builder()
                    .setCaptureMode(ImageCapture.CAPTURE_MODE_MAXIMIZE_QUALITY)
                    .setFlashMode(imageCaptureFlashMode())
                    .setTargetRotation(targetRotation())
                    .build()
                useCases += newImageCapture
            }
            "video" -> {
                val info = cameraInfoFor(facing)
                val option = videoQualityOptions(info)
                    .firstOrNull { it.key == selectedQualityKey }
                    ?: throw CameraException.unsupported(
                        "Máy không báo được độ phân giải video thật cho ống kính này.",
                    )
                val dynamicRange = dynamicRangeFor(hdrMode, info)
                    ?: throw CameraException.unsupported(
                        "Máy không hỗ trợ chế độ HDR đã chọn.",
                    )
                val recorder = Recorder.Builder()
                    .setQualitySelector(QualitySelector.from(option.quality))
                    .build()
                newVideoCapture = VideoCapture.Builder(recorder)
                    .setDynamicRange(dynamicRange)
                    .setTargetRotation(targetRotation())
                    .build()
                useCases += newVideoCapture
            }
            "qr" -> {
                val analysis = ImageAnalysis.Builder()
                    .setBackpressureStrategy(
                        ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST,
                    )
                    .setTargetRotation(targetRotation())
                    .build()
                analysis.setAnalyzer(analysisExecutor) { imageProxy ->
                    analyzeQr(imageProxy)
                }
                useCases += analysis
            }
            else -> throw CameraException.failed("Chế độ không hợp lệ: $mode.")
        }

        val selector = when (mode) {
            "night" -> extensionSelector(ExtensionMode.NIGHT, "Ban đêm")
            "portrait" -> extensionSelector(ExtensionMode.BOKEH, "Chân dung")
            else -> selectorFor(facing)
        }

        cameraProvider.unbindAll()
        val boundCamera = cameraProvider.bindToLifecycle(
            activity,
            selector,
            *useCases.toTypedArray(),
        )
        camera = boundCamera
        imageCapture = newImageCapture
        videoCapture = newVideoCapture
        applyZoomToCamera()
        applyTorchToCamera()
    }

    private fun extensionSelector(extensionMode: Int, label: String): CameraSelector {
        val manager = extensionsManager
        if (manager == null || !extensionAvailable(facing, extensionMode)) {
            throw CameraException.unsupported(
                "Máy này không hỗ trợ chế độ $label.",
            )
        }
        return manager.getExtensionEnabledCameraSelector(
            selectorFor(facing),
            extensionMode,
        )
    }

    private fun imageCaptureFlashMode(): Int = when (flashMode) {
        "auto" -> ImageCapture.FLASH_MODE_AUTO
        "on" -> ImageCapture.FLASH_MODE_ON
        else -> ImageCapture.FLASH_MODE_OFF
    }

    private fun applyZoomToCamera() {
        val boundCamera = camera ?: return
        try {
            boundCamera.cameraControl.setLinearZoom(
                zoomLinear.toFloat().coerceIn(0f, 1f),
            )
        } catch (_: Throwable) {
            // Ống kính cố định không phóng to được; giữ nguyên hình thật.
        }
    }

    private fun applyTorchToCamera() {
        val boundCamera = camera ?: return
        val shouldTorch = flashMode == "torch" ||
            (flashMode == "on" && (mode == "video" || mode == "qr"))
        if (!boundCamera.cameraInfo.hasFlashUnit()) return
        try {
            boundCamera.cameraControl.enableTorch(shouldTorch)
        } catch (_: Throwable) {
            // Không bật/tắt được đèn thì giữ trạng thái thật của máy.
        }
    }

    /** Đổi trạng thái rồi gắn lại; gắn lỗi thì khôi phục trạng thái cũ. */
    private fun updateState(
        mutate: () -> Unit,
        callback: (Result<Unit>) -> Unit,
    ) {
        val oldState = currentState()
        try {
            mutate()
        } catch (error: Throwable) {
            restoreState(oldState)
            callback(Result.failure(error))
            return
        }
        bindIfReady { result ->
            if (result.isFailure && recording == null) {
                restoreState(oldState)
                bindIfReady { emitCapabilities() }
            } else if (result.isSuccess) {
                emitCapabilities()
            }
            callback(result)
        }
    }

    // ------------------------------------------------------------------ quyền

    fun requestPermissions(callback: (Result<Boolean>) -> Unit) {
        val permissions = mutableListOf(
            Manifest.permission.CAMERA,
            Manifest.permission.RECORD_AUDIO,
        )
        if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.P) {
            permissions += Manifest.permission.WRITE_EXTERNAL_STORAGE
            permissions += Manifest.permission.READ_EXTERNAL_STORAGE
        }
        activity.requestAndroidPermissions(permissions.toTypedArray()) { result ->
            val cameraGranted = result[Manifest.permission.CAMERA] == true ||
                hasPermission(Manifest.permission.CAMERA)
            if (cameraGranted) {
                initialize {
                    bindIfReady { emitCapabilities() }
                }
            }
            callback(Result.success(cameraGranted))
        }
    }

    // ------------------------------------------------------------------ điều khiển

    fun setLensFacing(
        newFacing: String,
        callback: (Result<Unit>) -> Unit,
    ) {
        if (newFacing !in setOf("front", "back")) {
            callback(
                Result.failure(
                    CameraException.failed("Hướng ống kính không hợp lệ: $newFacing."),
                ),
            )
            return
        }
        if (recording != null) {
            callback(
                Result.failure(
                    CameraException.failed("Đang quay video, không đổi ống kính được."),
                ),
            )
            return
        }
        initialize { result ->
            result.fold(
                onSuccess = {
                    if (!hasCamera(newFacing)) {
                        callback(
                            Result.failure(
                                CameraException.unavailable(
                                    if (newFacing == "front") {
                                        "Máy không có camera trước."
                                    } else {
                                        "Máy không có camera sau."
                                    },
                                ),
                            ),
                        )
                    } else if (
                        (mode == "night" &&
                            !extensionAvailable(newFacing, ExtensionMode.NIGHT)) ||
                        (mode == "portrait" &&
                            !extensionAvailable(newFacing, ExtensionMode.BOKEH))
                    ) {
                        callback(
                            Result.failure(
                                CameraException.unsupported(
                                    "Ống kính này không hỗ trợ chế độ đang chọn.",
                                ),
                            ),
                        )
                    } else {
                        updateState({ facing = newFacing }, callback)
                    }
                },
                onFailure = { callback(Result.failure(it)) },
            )
        }
    }

    fun setMode(newMode: String, callback: (Result<Unit>) -> Unit) {
        if (newMode !in setOf("night", "portrait", "photo", "video", "qr")) {
            callback(
                Result.failure(
                    CameraException.failed("Chế độ không hợp lệ: $newMode."),
                ),
            )
            return
        }
        if (recording != null) {
            callback(
                Result.failure(
                    CameraException.failed("Đang quay video, không đổi chế độ được."),
                ),
            )
            return
        }
        initialize { result ->
            result.fold(
                onSuccess = {
                    val unsupportedMessage = when {
                        newMode == "night" &&
                            !extensionAvailable(facing, ExtensionMode.NIGHT) ->
                            "Máy này không hỗ trợ chế độ Ban đêm."
                        newMode == "portrait" &&
                            !extensionAvailable(facing, ExtensionMode.BOKEH) ->
                            "Máy này không hỗ trợ chế độ Chân dung."
                        newMode == "qr" && cameraInfoFor(facing) == null ->
                            "Máy này không hỗ trợ quét mã QR."
                        else -> null
                    }
                    if (unsupportedMessage != null) {
                        callback(
                            Result.failure(
                                CameraException.unsupported(unsupportedMessage),
                            ),
                        )
                    } else {
                        updateState(
                            {
                                mode = newMode
                                if (newMode != "qr") {
                                    lastQrValue = null
                                }
                            },
                            callback,
                        )
                    }
                },
                onFailure = { callback(Result.failure(it)) },
            )
        }
    }

    fun setFlashMode(newMode: String, callback: (Result<Unit>) -> Unit) {
        if (newMode !in setOf("off", "auto", "on", "torch")) {
            callback(
                Result.failure(
                    CameraException.failed("Chế độ đèn không hợp lệ: $newMode."),
                ),
            )
            return
        }
        initialize { result ->
            result.fold(
                onSuccess = {
                    val info = cameraInfoFor(facing)
                    if (newMode != "off" && info?.hasFlashUnit() != true) {
                        callback(
                            Result.failure(
                                CameraException.unsupported(
                                    "Ống kính này không có đèn flash.",
                                ),
                            ),
                        )
                        return@fold
                    }
                    flashMode = newMode
                    imageCapture?.flashMode = imageCaptureFlashMode()
                    applyTorchToCamera()
                    callback(Result.success(Unit))
                },
                onFailure = { callback(Result.failure(it)) },
            )
        }
    }

    fun setZoom(zoom: Double, callback: (Result<Unit>) -> Unit) {
        zoomLinear = zoom.coerceIn(0.0, 1.0)
        val boundCamera = camera
        if (boundCamera == null) {
            callback(Result.success(Unit))
            return
        }
        val future = boundCamera.cameraControl.setLinearZoom(zoomLinear.toFloat())
        future.addListener({
            try {
                future.get()
                callback(Result.success(Unit))
            } catch (error: Throwable) {
                callback(
                    Result.failure(
                        CameraException.failed(
                            "Không phóng to được: ${error.message ?: "lỗi không rõ"}",
                        ),
                    ),
                )
            }
        }, mainExecutor)
    }

    fun setVideoQuality(key: String, callback: (Result<Unit>) -> Unit) {
        if (recording != null) {
            callback(
                Result.failure(
                    CameraException.failed(
                        "Đang quay video, không đổi chất lượng được.",
                    ),
                ),
            )
            return
        }
        initialize { result ->
            result.fold(
                onSuccess = {
                    val option = videoQualityOptions(cameraInfoFor(facing))
                        .firstOrNull { it.key == key }
                    if (option == null) {
                        callback(
                            Result.failure(
                                CameraException.unsupported(
                                    "Máy không hỗ trợ độ phân giải $key.",
                                ),
                            ),
                        )
                    } else if (mode == "video") {
                        updateState({ selectedQualityKey = key }, callback)
                    } else {
                        selectedQualityKey = key
                        callback(Result.success(Unit))
                    }
                },
                onFailure = { callback(Result.failure(it)) },
            )
        }
    }

    fun setHdrMode(newMode: String, callback: (Result<Unit>) -> Unit) {
        if (newMode !in setOf("sdr", "hdr", "hdr10")) {
            callback(
                Result.failure(
                    CameraException.failed("Chế độ HDR không hợp lệ: $newMode."),
                ),
            )
            return
        }
        if (recording != null) {
            callback(
                Result.failure(
                    CameraException.failed("Đang quay video, không đổi HDR được."),
                ),
            )
            return
        }
        initialize { result ->
            result.fold(
                onSuccess = {
                    if (newMode !in hdrModes(cameraInfoFor(facing))) {
                        callback(
                            Result.failure(
                                CameraException.unsupported(
                                    when (newMode) {
                                        "hdr10" -> "Máy này không quay HDR10 được."
                                        "hdr" -> "Máy này không quay HDR được."
                                        else -> "Máy không hỗ trợ chế độ HDR đã chọn."
                                    },
                                ),
                            ),
                        )
                    } else if (mode == "video") {
                        updateState({ hdrMode = newMode }, callback)
                    } else {
                        hdrMode = newMode
                        callback(Result.success(Unit))
                    }
                },
                onFailure = { callback(Result.failure(it)) },
            )
        }
    }

    fun focusAt(x: Double, y: Double, callback: (Result<Unit>) -> Unit) {
        val boundCamera = camera
        val view = previewView
        if (boundCamera == null || view == null || view.width == 0 || view.height == 0) {
            callback(
                Result.failure(
                    CameraException.unavailable("Máy ảnh chưa sẵn sàng để lấy nét."),
                ),
            )
            return
        }
        val point = view.meteringPointFactory.createPoint(
            (x.coerceIn(0.0, 1.0) * view.width).toFloat(),
            (y.coerceIn(0.0, 1.0) * view.height).toFloat(),
        )
        val action = FocusMeteringAction.Builder(
            point,
            FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE,
        )
            .setAutoCancelDuration(3, TimeUnit.SECONDS)
            .build()
        val future = boundCamera.cameraControl.startFocusAndMetering(action)
        future.addListener({
            try {
                future.get()
                callback(Result.success(Unit))
            } catch (error: Throwable) {
                callback(
                    Result.failure(
                        CameraException.failed(
                            "Không lấy nét được: ${error.message ?: "lỗi không rõ"}",
                        ),
                    ),
                )
            }
        }, mainExecutor)
    }

    // ------------------------------------------------------------------ chụp ảnh

    fun takePhoto(
        format: String,
        callback: (Result<Map<String, Any?>>) -> Unit,
    ) {
        val normalized = format.lowercase(Locale.US)
        if (normalized !in setOf("jpg", "png", "webp")) {
            callback(
                Result.failure(
                    CameraException.unsupported(
                        "Định dạng ảnh $format không được hỗ trợ.",
                    ),
                ),
            )
            return
        }
        if (mode !in setOf("photo", "night", "portrait")) {
            callback(
                Result.failure(
                    CameraException.unsupported(
                        "Hãy chuyển sang chế độ Ảnh để chụp ảnh.",
                    ),
                ),
            )
            return
        }
        if (!hasPermission(Manifest.permission.CAMERA)) {
            callback(
                Result.failure(
                    CameraException.unavailable("Chưa cấp quyền máy ảnh."),
                ),
            )
            return
        }
        val capture = imageCapture
        if (capture == null) {
            callback(
                Result.failure(
                    CameraException.unavailable("Máy ảnh chưa sẵn sàng để chụp."),
                ),
            )
            return
        }
        capture.targetRotation = targetRotation()
        capture.flashMode = imageCaptureFlashMode()

        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss_SSS", Locale.US)
            .format(Date())
        val displayName = "IMG_$stamp.$normalized"
        val tempFile = File(context.cacheDir, "capture-$stamp.jpg")
        val outputOptions = ImageCapture.OutputFileOptions.Builder(tempFile).build()

        capture.takePicture(
            outputOptions,
            backgroundExecutor,
            object : ImageCapture.OnImageSavedCallback {
                override fun onImageSaved(
                    outputFileResults: ImageCapture.OutputFileResults,
                ) {
                    try {
                        val processed = processPhoto(tempFile, normalized, stamp)
                        val mimeType = when (normalized) {
                            "png" -> "image/png"
                            "webp" -> "image/webp"
                            else -> "image/jpeg"
                        }
                        val uri = MediaService.savePhoto(
                            context = context,
                            source = processed,
                            displayName = displayName,
                            mimeType = mimeType,
                        )
                        val previewPath = MediaService.createPreviewCopy(
                            context = context,
                            source = processed,
                            baseName = displayName,
                        )
                        if (processed != tempFile) processed.delete()
                        tempFile.delete()
                        val media = mapOf<String, Any?>(
                            "path" to previewPath,
                            "uri" to uri.toString(),
                            "isVideo" to false,
                            "name" to displayName,
                        )
                        mainHandler.post { callback(Result.success(media)) }
                    } catch (error: Throwable) {
                        tempFile.delete()
                        val failure = CameraException.failed(
                            "Không lưu được ảnh: ${error.message ?: "lỗi không rõ"}",
                        )
                        mainHandler.post { callback(Result.failure(failure)) }
                    }
                }

                override fun onError(exception: ImageCaptureException) {
                    tempFile.delete()
                    val failure = CameraException.failed(
                        "Chụp ảnh thất bại: ${exception.message ?: "lỗi không rõ"}",
                    )
                    mainHandler.post { callback(Result.failure(failure)) }
                }
            },
        )
    }

    /**
     * CameraX xuất JPEG kèm hướng EXIF. JPG giữ nguyên byte khi hướng đã
     * đúng; PNG/WEBP hoặc ảnh cần xoay/lật thì giải mã, áp hướng thật rồi
     * nén đúng định dạng đã chọn.
     */
    private fun processPhoto(source: File, format: String, stamp: String): File {
        val orientation = try {
            ExifInterface(source.absolutePath).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
        } catch (_: Throwable) {
            ExifInterface.ORIENTATION_NORMAL
        }
        if (format == "jpg" && orientation == ExifInterface.ORIENTATION_NORMAL) {
            return source
        }
        val decoded = BitmapFactory.decodeFile(source.absolutePath)
            ?: throw IllegalStateException("Không đọc được ảnh vừa chụp.")
        val oriented = applyExifOrientation(decoded, orientation)
        val output = File(context.cacheDir, "processed-$stamp.$format")
        FileOutputStream(output).use { stream ->
            val compressed = when (format) {
                "png" -> oriented.compress(Bitmap.CompressFormat.PNG, 100, stream)
                "webp" -> {
                    @Suppress("DEPRECATION")
                    val webpFormat = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        Bitmap.CompressFormat.WEBP_LOSSY
                    } else {
                        Bitmap.CompressFormat.WEBP
                    }
                    oriented.compress(webpFormat, 92, stream)
                }
                else -> oriented.compress(Bitmap.CompressFormat.JPEG, 95, stream)
            }
            if (!compressed) {
                throw IllegalStateException("Không nén được ảnh $format.")
            }
        }
        if (oriented !== decoded) oriented.recycle()
        decoded.recycle()
        return output
    }

    private fun applyExifOrientation(bitmap: Bitmap, orientation: Int): Bitmap {
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            else -> return bitmap
        }
        return Bitmap.createBitmap(
            bitmap,
            0,
            0,
            bitmap.width,
            bitmap.height,
            matrix,
            true,
        )
    }

    // ------------------------------------------------------------------ quay video

    @SuppressLint("MissingPermission")
    fun startRecording(
        format: String,
        callback: (Result<Boolean>) -> Unit,
    ) {
        if (format.lowercase(Locale.US) != "mp4") {
            callback(
                Result.failure(
                    CameraException.unsupported(
                        "Android chỉ quay được MP4 trong ứng dụng này.",
                    ),
                ),
            )
            return
        }
        if (mode != "video") {
            callback(
                Result.failure(
                    CameraException.unsupported(
                        "Hãy chuyển sang chế độ Video để quay.",
                    ),
                ),
            )
            return
        }
        if (!hasPermission(Manifest.permission.CAMERA)) {
            callback(
                Result.failure(
                    CameraException.unavailable("Chưa cấp quyền máy ảnh."),
                ),
            )
            return
        }
        if (recording != null) {
            callback(
                Result.failure(
                    CameraException.failed("Đang quay video rồi."),
                ),
            )
            return
        }
        val capture = videoCapture
        if (capture == null) {
            callback(
                Result.failure(
                    CameraException.unavailable("Máy ảnh chưa sẵn sàng để quay."),
                ),
            )
            return
        }
        capture.targetRotation = targetRotation()

        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss_SSS", Locale.US)
            .format(Date())
        recordingName = "VID_$stamp.mp4"
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, recordingName)
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            put(MediaStore.Video.Media.DATE_TAKEN, System.currentTimeMillis())
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                put(MediaStore.Video.Media.RELATIVE_PATH, "Movies/Camera Testing")
            }
        }
        val outputOptions = MediaStoreOutputOptions.Builder(
            context.contentResolver,
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
        )
            .setContentValues(values)
            .build()

        startCallback = callback
        startReplied = false
        try {
            var pending = capture.output.prepareRecording(activity, outputOptions)
            if (hasPermission(Manifest.permission.RECORD_AUDIO)) {
                pending = pending.withAudioEnabled()
            }
            recording = pending.start(mainExecutor) { event ->
                handleRecordEvent(event)
            }
        } catch (error: Throwable) {
            recording = null
            startCallback = null
            callback(
                Result.failure(
                    CameraException.failed(
                        "Không bắt đầu quay được: ${error.message ?: "lỗi không rõ"}",
                    ),
                ),
            )
        }
    }

    fun stopRecording(callback: (Result<Map<String, Any?>>) -> Unit) {
        val activeRecording = recording
        if (activeRecording == null) {
            callback(
                Result.failure(
                    CameraException.failed("Hiện không có video nào đang quay."),
                ),
            )
            return
        }
        stopCallback = callback
        try {
            activeRecording.stop()
        } catch (error: Throwable) {
            stopCallback = null
            callback(
                Result.failure(
                    CameraException.failed(
                        "Không dừng quay được: ${error.message ?: "lỗi không rõ"}",
                    ),
                ),
            )
        }
    }

    private fun handleRecordEvent(event: VideoRecordEvent) {
        when (event) {
            is VideoRecordEvent.Start -> {
                if (!startReplied) {
                    startReplied = true
                    val callback = startCallback
                    startCallback = null
                    callback?.invoke(Result.success(true))
                }
            }
            is VideoRecordEvent.Finalize -> {
                val uri: Uri = event.outputResults.outputUri
                val wasRecording = recording != null
                recording = null
                if (!startReplied) {
                    startReplied = true
                    val callback = startCallback
                    startCallback = null
                    callback?.invoke(
                        Result.failure(
                            CameraException.failed(
                                "Không bắt đầu quay được: " +
                                    (event.cause?.message ?: "lỗi không rõ"),
                            ),
                        ),
                    )
                }
                val callback = stopCallback
                stopCallback = null
                if (event.hasError()) {
                    if (uri != Uri.EMPTY) {
                        try {
                            context.contentResolver.delete(uri, null, null)
                        } catch (_: Throwable) {
                            // Tệp lỗi không xoá được thì vẫn báo lỗi quay rõ ràng.
                        }
                    }
                    val failure = CameraException.failed(
                        "Quay video thất bại: " +
                            (event.cause?.message ?: "mã lỗi ${event.error}"),
                    )
                    if (callback != null) {
                        callback(Result.failure(failure))
                    } else if (wasRecording && !disposed) {
                        emitError(failure.message)
                    }
                } else {
                    val name = MediaService.displayName(context, uri)
                        .ifBlank { recordingName }
                    val media = mapOf<String, Any?>(
                        "path" to "",
                        "uri" to uri.toString(),
                        "isVideo" to true,
                        "name" to name,
                    )
                    callback?.invoke(Result.success(media))
                }
                recordingName = ""
            }
            else -> {
                // Sự kiện trạng thái/pause/resume không cần gửi lên Dart.
            }
        }
    }

    // ------------------------------------------------------------------ quét QR

    @OptIn(ExperimentalGetImage::class)
    private fun analyzeQr(imageProxy: androidx.camera.core.ImageProxy) {
        if (mode != "qr" || disposed) {
            imageProxy.close()
            return
        }
        val mediaImage = imageProxy.image
        if (mediaImage == null) {
            imageProxy.close()
            return
        }
        val inputImage = InputImage.fromMediaImage(
            mediaImage,
            imageProxy.imageInfo.rotationDegrees,
        )
        barcodeScanner.process(inputImage)
            .addOnSuccessListener { barcodes ->
                val value = barcodes.firstOrNull { it.rawValue?.isNotBlank() == true }
                    ?.rawValue
                    ?: return@addOnSuccessListener
                val now = System.currentTimeMillis()
                if (value == lastQrValue && now - lastQrAtMs < 2_000L) {
                    return@addOnSuccessListener
                }
                lastQrValue = value
                lastQrAtMs = now
                val sink = eventSink ?: return@addOnSuccessListener
                val payload = mapOf("type" to "qr", "value" to value)
                mainHandler.post { sink.success(payload) }
            }
            .addOnFailureListener {
                // Khung hình mờ/không có mã là chuyện thường khi quét;
                // không spam lỗi lên giao diện cho từng khung.
            }
            .addOnCompleteListener {
                imageProxy.close()
            }
    }
}
