package com.dart.camera.testing

import android.content.pm.PackageManager
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * Điểm vào Android của Camera Testing. Giao diện là Dart/Flutter, máy ảnh gốc là
 * Kotlin/CameraX trong [CameraEngine], cầu nối kênh nền tảng là
 * [CameraPlugin].
 */
class MainActivity : FlutterActivity() {
    private var permissionCallback: ((Map<String, Boolean>) -> Unit)? = null

    private val permissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions(),
    ) { result ->
        val callback = permissionCallback
        permissionCallback = null
        callback?.invoke(result)
    }

    private lateinit var cameraEngine: CameraEngine
    private lateinit var cameraPlugin: CameraPlugin

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        cameraEngine = CameraEngine(this)
        cameraPlugin = CameraPlugin(this, cameraEngine)
        cameraPlugin.register(flutterEngine)
    }

    /**
     * Xin một nhóm quyền Android và trả kết quả theo từng quyền.
     * Nếu đã cấp đủ thì trả ngay, không hiện hộp thoại thừa.
     */
    fun requestAndroidPermissions(
        permissions: Array<String>,
        callback: (Map<String, Boolean>) -> Unit,
    ) {
        val current = permissions.associateWith { permission ->
            ContextCompat.checkSelfPermission(this, permission) ==
                PackageManager.PERMISSION_GRANTED
        }
        if (current.values.all { it }) {
            callback(current)
            return
        }
        if (permissionCallback != null) {
            callback(current)
            return
        }
        permissionCallback = callback
        permissionLauncher.launch(permissions)
    }

    override fun onDestroy() {
        if (::cameraEngine.isInitialized) {
            cameraEngine.dispose()
        }
        super.onDestroy()
    }
}
