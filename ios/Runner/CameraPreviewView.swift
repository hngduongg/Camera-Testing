import AVFoundation
import Flutter
import UIKit

/// PlatformView hiển thị AVCaptureVideoPreviewLayer thật.
/// Session chạy khi view vào window, dừng khi view rời window
/// (trừ lúc đang quay, engine tự giữ session).
final class CameraPreviewView: UIView, FlutterPlatformView {
    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    private var previewLayer: AVCaptureVideoPreviewLayer {
        // layerClass ở trên bảo đảm kiểu này.
        layer as! AVCaptureVideoPreviewLayer
    }

    init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        CameraEngine.shared.attachPreviewLayer(previewLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) không được dùng")
    }

    func view() -> UIView {
        self
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow != nil {
            CameraEngine.shared.startSession()
        } else {
            CameraEngine.shared.stopSession()
        }
    }
}

final class CameraPreviewViewFactory: NSObject, FlutterPlatformViewFactory {
    func create(
        withFrame frame: CGRect,
        viewIdentifier viewId: Int64,
        arguments args: Any?
    ) -> FlutterPlatformView {
        CameraPreviewView(frame: frame)
    }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
        FlutterStandardMessageCodec.sharedInstance()
    }
}
