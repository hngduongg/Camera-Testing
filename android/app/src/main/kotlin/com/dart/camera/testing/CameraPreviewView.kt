package com.dart.camera.testing

import android.content.Context
import android.graphics.Color
import androidx.camera.view.PreviewView
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * PlatformView xem trước thật của CameraX.
 *
 * Dùng chế độ tương thích (TextureView) để khung xem trước nằm đúng dưới
 * lớp kính lỏng của Flutter trên Android; hình ảnh vẫn do CameraX cấp.
 */
class CameraPreviewView(
    context: Context,
    private val engine: CameraEngine,
) : PlatformView {
    private val previewView: PreviewView = PreviewView(context).apply {
        setBackgroundColor(Color.BLACK)
        scaleType = PreviewView.ScaleType.FILL_CENTER
        implementationMode = PreviewView.ImplementationMode.COMPATIBLE
    }

    init {
        engine.attachPreview(previewView)
    }

    override fun getView(): PreviewView = previewView

    override fun dispose() {
        engine.detachPreview(previewView)
    }
}

class CameraPreviewViewFactory(
    private val engine: CameraEngine,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        return CameraPreviewView(context, engine)
    }
}
