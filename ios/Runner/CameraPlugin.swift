import Flutter
import Foundation

/// Cầu nối Dart <-> Swift theo hợp đồng native của app Camera Testing:
/// - MethodChannel `com.dart.camera.testing/camera`
/// - EventChannel `com.dart.camera.testing/camera/events`
/// - PlatformView `com.dart.camera.testing/preview`
enum CameraPlugin {
    static func register(with registrar: FlutterPluginRegistrar) {
        let messenger = registrar.messenger()

        registrar.register(
            CameraPreviewViewFactory(),
            withId: "com.dart.camera.testing/preview"
        )

        let methodChannel = FlutterMethodChannel(
            name: "com.dart.camera.testing/camera",
            binaryMessenger: messenger
        )
        methodChannel.setMethodCallHandler { call, result in
            handle(call, result: result)
        }

        let eventChannel = FlutterEventChannel(
            name: "com.dart.camera.testing/camera/events",
            binaryMessenger: messenger
        )
        eventChannel.setStreamHandler(CameraEventStreamHandler())
    }

    // MARK: - Method dispatch

    private static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let engine = CameraEngine.shared
        let args = call.arguments as? [String: Any] ?? [:]

        // Mọi kết quả trả về Dart trên main queue.
        let reply: (Any?) -> Void = { value in
            DispatchQueue.main.async { result(value) }
        }
        let replyError: (CameraEngineError) -> Void = { error in
            reply(FlutterError(code: error.code, message: error.message, details: nil))
        }

        do {
            switch call.method {
            case "getCapabilities":
                reply(engine.capabilitiesMap())

            case "requestPermissions":
                engine.requestPermissions { granted in
                    reply(granted)
                }

            case "setLensFacing":
                guard let facing = args["facing"] as? String else {
                    throw CameraEngineError.failed("Thiếu tham số facing.")
                }
                try engine.setLensFacing(facing)
                reply(nil)

            case "setMode":
                guard let mode = args["mode"] as? String else {
                    throw CameraEngineError.failed("Thiếu tham số mode.")
                }
                try engine.setMode(mode)
                reply(nil)

            case "setFlashMode":
                guard let mode = args["mode"] as? String else {
                    throw CameraEngineError.failed("Thiếu tham số mode.")
                }
                try engine.setFlashMode(mode)
                reply(nil)

            case "setZoom":
                guard let zoom = (args["zoom"] as? NSNumber)?.doubleValue else {
                    throw CameraEngineError.failed("Thiếu tham số zoom.")
                }
                try engine.setZoom(zoom)
                reply(nil)

            case "setVideoQuality":
                guard let key = args["key"] as? String else {
                    throw CameraEngineError.failed("Thiếu tham số key.")
                }
                try engine.setVideoQuality(key)
                reply(nil)

            case "setHdrMode":
                guard let mode = args["mode"] as? String else {
                    throw CameraEngineError.failed("Thiếu tham số mode.")
                }
                try engine.setHdrMode(mode)
                reply(nil)

            case "focusAt":
                guard let x = (args["x"] as? NSNumber)?.doubleValue,
                      let y = (args["y"] as? NSNumber)?.doubleValue else {
                    throw CameraEngineError.failed("Thiếu tham số x/y để lấy nét.")
                }
                try engine.focusAt(x: x, y: y)
                reply(nil)

            case "takePhoto":
                let format = args["format"] as? String ?? "jpg"
                engine.takePhoto(format: format) { outcome in
                    switch outcome {
                    case .success(let media): reply(media)
                    case .failure(let error): replyError(error)
                    }
                }

            case "startRecording":
                let format = args["format"] as? String ?? "mp4"
                engine.startRecording(format: format) { outcome in
                    switch outcome {
                    case .success(let started): reply(started)
                    case .failure(let error): replyError(error)
                    }
                }

            case "stopRecording":
                engine.stopRecording { outcome in
                    switch outcome {
                    case .success(let media): reply(media)
                    case .failure(let error): replyError(error)
                    }
                }

            case "getRecentMedia":
                let limit = (args["limit"] as? NSNumber)?.intValue ?? 20
                MediaService.recentMedia(limit: limit) { items in
                    reply(items)
                }

            case "openMedia":
                MediaService.openMedia(
                    uri: args["uri"] as? String,
                    path: args["path"] as? String,
                    isVideo: (args["isVideo"] as? NSNumber)?.boolValue ?? false
                ) { opened in
                    reply(opened)
                }

            default:
                reply(FlutterMethodNotImplemented)
            }
        } catch let error as CameraEngineError {
            replyError(error)
        } catch {
            reply(FlutterError(
                code: "camera_error",
                message: "Lỗi máy ảnh: \(error.localizedDescription)",
                details: nil
            ))
        }
    }
}

/// StreamHandler cho EventChannel: engine giữ sink, sự kiện gửi trên main queue.
final class CameraEventStreamHandler: NSObject, FlutterStreamHandler {
    func onListen(
        withArguments arguments: Any?,
        eventSink events: @escaping FlutterEventSink
    ) -> FlutterError? {
        CameraEngine.shared.eventSink = events
        // Gửi capabilities hiện tại ngay khi Dart bắt đầu nghe.
        let capabilities = CameraEngine.shared.capabilitiesMap()
        DispatchQueue.main.async {
            events(["type": "capabilities", "capabilities": capabilities])
        }
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        CameraEngine.shared.eventSink = nil
        return nil
    }
}
