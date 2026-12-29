import AVFoundation
import CoreMedia
import Flutter
import Photos
import UIKit

/// Lỗi nghiệp vụ camera, chuyển thành FlutterError ở tầng channel.
struct CameraEngineError: Error {
    let code: String
    let message: String

    static func unsupported(_ message: String) -> CameraEngineError {
        CameraEngineError(code: "unsupported", message: message)
    }
    static func unavailable(_ message: String) -> CameraEngineError {
        CameraEngineError(code: "unavailable", message: message)
    }
    static func failed(_ message: String) -> CameraEngineError {
        CameraEngineError(code: "camera_error", message: message)
    }
}

/// Engine AVFoundation thật cho app Camera Testing (com.dart.camera.testing).
///
/// Luật không nhãn giả:
/// - Độ phân giải video lấy từ `device.formats` thật, khử trùng lặp.
/// - HDR chỉ báo khi có format `isVideoHDRSupported`; không báo "hdr10"
///   vì API hệ thống không cho phân biệt HDR10 với HDR của iPhone.
/// - Ban đêm: iOS không có API Night mode công khai cho AVCaptureSession
///   nên `supportsNight` luôn false, Dart sẽ gate mờ kèm "không hỗ trợ".
/// - Chân dung chỉ true khi thiết bị có format depth-data thật; khi chụp
///   ở chế độ portrait sẽ bật depth data + portrait effects matte thật
///   (nếu output hỗ trợ) để ảnh mang dữ liệu chiều sâu sửa được trong Photos.
final class CameraEngine: NSObject {
    static let shared = CameraEngine()

    typealias MediaMap = [String: Any]
    typealias MediaResult = Result<MediaMap, CameraEngineError>

    // MARK: - State (chạm trên sessionQueue, trừ eventSink/previewLayer)

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.dart.camera.testing.session")
    private let metadataQueue = DispatchQueue(label: "com.dart.camera.testing.metadata")

    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let metadataOutput = AVCaptureMetadataOutput()

    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var isConfigured = false
    private var wantsRunning = false

    private(set) var facing: String = "back" // "back" | "front"
    private var mode: String = "photo" // photo | video | qr | portrait (night không hỗ trợ)
    private var flashMode: String = "off" // off | auto | on | torch
    private var zoomNormalized: Double = 0
    private var selectedQualityKey: String?
    private var hdrMode: String = "sdr" // sdr | hdr

    private weak var previewLayer: AVCaptureVideoPreviewLayer?

    /// Gửi sự kiện lên Dart; plugin gán vào, luôn gọi trên main queue.
    var eventSink: FlutterEventSink?

    private var photoCompletions: [Int64: (MediaResult) -> Void] = [:]
    private var photoFormats: [Int64: String] = [:]
    private var recordingCompletion: ((MediaResult) -> Void)?
    private var recordingTempURL: URL?

    private var lastQrValue: String?
    private var lastQrDate = Date.distantPast

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sessionWasInterrupted(_:)),
            name: AVCaptureSession.wasInterruptedNotification,
            object: session
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sessionRuntimeError(_:)),
            name: AVCaptureSession.runtimeErrorNotification,
            object: session
        )
    }

    // MARK: - Thiết bị

    private func device(for facing: String) -> AVCaptureDevice? {
        let position: AVCaptureDevice.Position = facing == "front" ? .front : .back
        // Ưu tiên ống kính chính; dual/true-depth vẫn là camera thật cùng phía.
        let types: [AVCaptureDevice.DeviceType] = facing == "front"
            ? [.builtInTrueDepthCamera, .builtInWideAngleCamera]
            : [.builtInWideAngleCamera, .builtInDualCamera]
        for type in types {
            if let device = AVCaptureDevice.default(type, for: .video, position: position) {
                return device
            }
        }
        return nil
    }

    private var currentDevice: AVCaptureDevice? {
        videoInput?.device ?? device(for: facing)
    }

    private func hasCamera(_ facing: String) -> Bool {
        device(for: facing) != nil
    }

    // MARK: - Cấu hình session

    /// Cấu hình một lần trên sessionQueue. Trả false nếu chưa có quyền/không có camera.
    @discardableResult
    private func configureSessionIfNeeded() -> Bool {
        if isConfigured { return true }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            return false
        }
        guard let device = device(for: facing) ?? device(for: facing == "front" ? "back" : "front") else {
            return false
        }
        facing = device.position == .front ? "front" : "back"

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { return false }
            session.addInput(input)
            videoInput = input
        } catch {
            return false
        }

        addAudioInputIfAuthorized()

        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.isHighResolutionCaptureEnabled = true
        }
        if session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
            if let connection = movieOutput.connection(with: .video),
               connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = .auto
            }
        }
        if session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(self, queue: metadataQueue)
            updateMetadataTypes()
        }

        if selectedQualityKey == nil {
            selectedQualityKey = defaultQualityKey(for: device)
        }
        applyModeConfigurationLocked()
        isConfigured = true
        return true
    }

    private func addAudioInputIfAuthorized() {
        guard audioInput == nil,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let mic = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: mic),
              session.canAddInput(input) else { return }
        session.addInput(input)
        audioInput = input
    }

    private func updateMetadataTypes() {
        // Chỉ đặt loại metadata sau khi output đã gắn với input video,
        // nếu không AVFoundation sẽ ném exception.
        if metadataOutput.availableMetadataObjectTypes.contains(.qr) {
            metadataOutput.metadataObjectTypes = [.qr]
        }
    }

    /// Áp preset/format theo mode hiện tại. Gọi trong beginConfiguration
    /// hoặc tự bọc nếu `wrap` = true. Chạy trên sessionQueue.
    private func applyModeConfigurationLocked() {
        guard let device = currentDevice else { return }
        switch mode {
        case "video":
            session.sessionPreset = .inputPriority
            if let key = selectedQualityKey,
               let format = bestFormat(for: device, qualityKey: key, requireHdr: hdrMode == "hdr") {
                setActiveFormat(device, format)
            }
            applyHdrLocked(device)
        case "portrait":
            // Portrait cần format có depth-data thật.
            if let format = bestDepthFormat(for: device) {
                session.sessionPreset = .inputPriority
                setActiveFormat(device, format)
            } else if session.canSetSessionPreset(.photo) {
                session.sessionPreset = .photo
            }
        case "qr":
            if session.canSetSessionPreset(.high) {
                session.sessionPreset = .high
            } else if session.canSetSessionPreset(.photo) {
                session.sessionPreset = .photo
            }
        default: // photo
            if session.canSetSessionPreset(.photo) {
                session.sessionPreset = .photo
            } else if session.canSetSessionPreset(.high) {
                session.sessionPreset = .high
            }
        }
        updateMetadataTypes()
        applyZoomLocked(device)
        applyTorchLocked(device)
        updateConnectionOrientations()
    }

    private func setActiveFormat(_ device: AVCaptureDevice, _ format: AVCaptureDevice.Format) {
        guard device.activeFormat != format else {
            applyFrameRateLocked(device, format)
            return
        }
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            device.unlockForConfiguration()
        } catch {
            return
        }
        applyFrameRateLocked(device, format)
    }

    /// Ghim fps 30 nếu format hỗ trợ (tránh format slow-motion ghi hình chậm),
    /// không thì 24/60 tuỳ dải fps thật của format.
    private func applyFrameRateLocked(_ device: AVCaptureDevice, _ format: AVCaptureDevice.Format) {
        let ranges = format.videoSupportedFrameRateRanges
        let preferred: [Double] = [30, 24, 60]
        guard let fps = preferred.first(where: { candidate in
            ranges.contains { $0.minFrameRate <= candidate && candidate <= $0.maxFrameRate }
        }) else { return }
        do {
            try device.lockForConfiguration()
            let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            // Không ghim được fps thì để mặc định của format, vẫn quay thật.
        }
    }

    private func updateConnectionOrientations() {
        let orientation = currentVideoOrientation()
        for output in [photoOutput, movieOutput, metadataOutput] as [AVCaptureOutput] {
            guard let connection = output.connection(with: .video) else { continue }
            if connection.isVideoOrientationSupported {
                connection.videoOrientation = orientation
            }
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = facing == "front"
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let layer = self.previewLayer,
                  let connection = layer.connection else { return }
            if connection.isVideoOrientationSupported {
                connection.videoOrientation = orientation
            }
            // Preview camera trước luôn soi gương cho dễ ngắm.
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = self.facing == "front"
            }
        }
    }

    private func currentVideoOrientation() -> AVCaptureVideoOrientation {
        switch UIDevice.current.orientation {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeRight
        case .landscapeRight: return .landscapeLeft
        default: return .portrait
        }
    }

    // MARK: - Vòng đời preview

    func attachPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        layer.session = session
        layer.videoGravity = .resizeAspectFill
        startSession()
    }

    func startSession() {
        wantsRunning = true
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.configureSessionIfNeeded() else { return }
            self.updateConnectionOrientations()
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stopSession() {
        wantsRunning = false
        sessionQueue.async { [weak self] in
            guard let self, !self.movieOutput.isRecording else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    @objc private func sessionWasInterrupted(_ notification: Notification) {
        emitError("Máy ảnh bị gián đoạn (cuộc gọi hoặc ứng dụng khác đang dùng).")
    }

    @objc private func sessionRuntimeError(_ notification: Notification) {
        let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError
        emitError("Máy ảnh gặp lỗi: \(error?.localizedDescription ?? "không rõ nguyên nhân").")
        // Thử chạy lại nếu preview vẫn đang hiện.
        if wantsRunning {
            startSession()
        }
    }

    // MARK: - Sự kiện lên Dart

    private func emit(_ event: [String: Any]) {
        DispatchQueue.main.async { [weak self] in
            self?.eventSink?(event)
        }
    }

    private func emitError(_ message: String) {
        emit(["type": "error", "message": message])
    }

    private func emitCapabilities() {
        let capabilities = capabilitiesMap()
        emit(["type": "capabilities", "capabilities": capabilities])
    }

    // MARK: - Capabilities (số liệu thật từ thiết bị)

    private struct VideoQuality {
        let width: Int
        let height: Int
        var key: String { "\(width)x\(height)" }
        var label: String {
            switch height {
            case 2160: return "2160p (4K)"
            case 1440: return "1440p (2K)"
            case 1080: return "1080p (Full HD)"
            case 720: return "720p (HD)"
            default: return "\(height)p"
            }
        }
    }

    /// Các độ phân giải video thật: duyệt formats, lọc fps quay thường
    /// (>= 24), khử trùng lặp theo kích thước, xếp cao xuống thấp.
    private func videoQualities(for device: AVCaptureDevice) -> [VideoQuality] {
        var seen = Set<String>()
        var result: [VideoQuality] = []
        for format in device.formats {
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let width = Int(dims.width)
            let height = Int(dims.height)
            guard width > 0, height >= 480 else { continue }
            let maxFps = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            guard maxFps >= 24 else { continue }
            let quality = VideoQuality(width: width, height: height)
            if seen.insert(quality.key).inserted {
                result.append(quality)
            }
        }
        return result.sorted {
            $0.height != $1.height ? $0.height > $1.height : $0.width > $1.width
        }
    }

    private func defaultQualityKey(for device: AVCaptureDevice) -> String? {
        let qualities = videoQualities(for: device)
        if let fullHd = qualities.first(where: { $0.height == 1080 }) {
            return fullHd.key
        }
        if let atMost1080 = qualities.first(where: { $0.height <= 1080 }) {
            return atMost1080.key
        }
        return qualities.first?.key
    }

    /// Chọn format tốt nhất cho một độ phân giải: ưu tiên fps 30/60
    /// (không lấy slow-motion), không binned, và HDR nếu đang bật HDR.
    private func bestFormat(
        for device: AVCaptureDevice,
        qualityKey: String,
        requireHdr: Bool
    ) -> AVCaptureDevice.Format? {
        let parts = qualityKey.split(separator: "x").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        let candidates = device.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard Int(dims.width) == parts[0], Int(dims.height) == parts[1] else { return false }
            if requireHdr && !format.isVideoHDRSupported { return false }
            let maxFps = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            return maxFps >= 24
        }
        return candidates.max { score($0) < score($1) }
    }

    private func score(_ format: AVCaptureDevice.Format) -> Int {
        var value = 0
        let ranges = format.videoSupportedFrameRateRanges
        let supports: (Double) -> Bool = { fps in
            ranges.contains { $0.minFrameRate <= fps && fps <= $0.maxFrameRate }
        }
        if supports(30) { value += 40 }
        if supports(60) { value += 20 }
        if !format.isVideoBinned { value += 10 }
        if format.isVideoHDRSupported { value += 5 }
        // Format chỉ quay slow-motion (fps tối thiểu cao) bị trừ nặng.
        if let minFps = ranges.map(\.minFrameRate).min(), minFps > 60 { value -= 100 }
        return value
    }

    private func bestDepthFormat(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        device.formats
            .filter { $0.isDepthDataDeliverySupported }
            .max { lhs, rhs in
                let l = CMVideoFormatDescriptionGetDimensions(lhs.formatDescription)
                let r = CMVideoFormatDescriptionGetDimensions(rhs.formatDescription)
                return Int(l.width) * Int(l.height) < Int(r.width) * Int(r.height)
            }
    }

    private func supportsPortrait(device: AVCaptureDevice?) -> Bool {
        guard let device else { return false }
        // Chỉ true khi có format depth-data thật để chụp chân dung có chiều sâu.
        return device.formats.contains { $0.isDepthDataDeliverySupported }
    }

    func capabilitiesMap() -> [String: Any] {
        // Đọc trạng thái thiết bị; không cần session chạy.
        let device = currentDevice
        let qualities: [[String: Any]] = device.map { dev in
            videoQualities(for: dev).map {
                ["key": $0.key, "label": $0.label, "width": $0.width, "height": $0.height]
            }
        } ?? []
        let hasHdr = device?.formats.contains { $0.isVideoHDRSupported } ?? false
        // Không báo "hdr10": API không phân biệt được, báo là giả.
        let hdrModes = hasHdr ? ["sdr", "hdr"] : ["sdr"]
        return [
            "hasFrontCamera": hasCamera("front"),
            "hasBackCamera": hasCamera("back"),
            "hasFlash": device?.hasFlash ?? false,
            "supportedVideoQualities": qualities,
            "supportedHdrModes": hdrModes,
            // iOS không có API Night mode công khai -> trung thực báo false.
            "supportsNight": false,
            "supportsPortrait": supportsPortrait(device: device),
            "supportsQr": device != nil,
        ]
    }

    // MARK: - Quyền

    func requestPermissions(completion: @escaping (Bool) -> Void) {
        let group = DispatchGroup()
        var cameraGranted = false
        var micGranted = false

        group.enter()
        AVCaptureDevice.requestAccess(for: .video) { granted in
            cameraGranted = granted
            group.leave()
        }
        group.enter()
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            micGranted = granted
            group.leave()
        }
        group.notify(queue: .main) { [weak self] in
            if cameraGranted {
                self?.sessionQueue.async { [weak self] in
                    guard let self else { return }
                    if self.isConfigured {
                        self.session.beginConfiguration()
                        self.addAudioInputIfAuthorized()
                        self.session.commitConfiguration()
                    } else {
                        self.configureSessionIfNeeded()
                    }
                    if self.wantsRunning, !self.session.isRunning {
                        self.session.startRunning()
                    }
                    self.emitCapabilities()
                }
            }
            completion(cameraGranted && micGranted)
        }
    }

    // MARK: - Điều khiển (ném CameraEngineError khi không làm thật được)

    private func runOnSessionQueue<T>(_ work: @escaping () throws -> T) throws -> T {
        var result: Result<T, Error>!
        sessionQueue.sync {
            result = Result(catching: work)
        }
        return try result.get()
    }

    func setLensFacing(_ newFacing: String) throws {
        guard newFacing == "front" || newFacing == "back" else {
            throw CameraEngineError.failed("Hướng ống kính không hợp lệ: \(newFacing).")
        }
        try runOnSessionQueue {
            guard !self.movieOutput.isRecording else {
                throw CameraEngineError.failed("Đang quay video, không đổi ống kính được.")
            }
            guard let device = self.device(for: newFacing) else {
                throw CameraEngineError.unavailable(
                    newFacing == "front" ? "Máy không có camera trước." : "Máy không có camera sau."
                )
            }
            guard self.configureSessionIfNeeded() else {
                throw CameraEngineError.unavailable("Chưa có quyền máy ảnh hoặc không mở được máy ảnh.")
            }
            if self.facing == newFacing, self.videoInput?.device == device {
                return
            }
            let newInput = try AVCaptureDeviceInput(device: device)
            self.session.beginConfiguration()
            if let old = self.videoInput {
                self.session.removeInput(old)
            }
            guard self.session.canAddInput(newInput) else {
                // Khôi phục input cũ nếu không thêm được input mới.
                if let old = self.videoInput, self.session.canAddInput(old) {
                    self.session.addInput(old)
                }
                self.session.commitConfiguration()
                throw CameraEngineError.failed("Không đổi được ống kính.")
            }
            self.session.addInput(newInput)
            self.videoInput = newInput
            self.facing = newFacing
            // Chất lượng/HDR/zoom của ống kính mới có thể khác: chọn lại mặc định
            // nếu key cũ không tồn tại trên ống kính này.
            let keys = self.videoQualities(for: device).map(\.key)
            if let key = self.selectedQualityKey, !keys.contains(key) {
                self.selectedQualityKey = self.defaultQualityKey(for: device)
            }
            if self.hdrMode == "hdr",
               !device.formats.contains(where: { $0.isVideoHDRSupported }) {
                self.hdrMode = "sdr"
            }
            self.applyModeConfigurationLocked()
            self.session.commitConfiguration()
            self.emitCapabilities()
        }
    }

    func setMode(_ newMode: String) throws {
        try runOnSessionQueue {
            switch newMode {
            case "night":
                throw CameraEngineError.unsupported(
                    "Ban đêm không được hỗ trợ trên iOS (hệ thống không mở API này)."
                )
            case "portrait":
                guard self.supportsPortrait(device: self.currentDevice) else {
                    throw CameraEngineError.unsupported(
                        "Máy này không có dữ liệu chiều sâu nên không chụp chân dung được."
                    )
                }
            case "photo", "video", "qr":
                break
            default:
                throw CameraEngineError.failed("Chế độ không hợp lệ: \(newMode).")
            }
            guard !self.movieOutput.isRecording else {
                throw CameraEngineError.failed("Đang quay video, không đổi chế độ được.")
            }
            self.mode = newMode
            guard self.configureSessionIfNeeded() else { return }
            self.session.beginConfiguration()
            self.applyModeConfigurationLocked()
            self.session.commitConfiguration()
        }
    }

    func setFlashMode(_ newMode: String) throws {
        guard ["off", "auto", "on", "torch"].contains(newMode) else {
            throw CameraEngineError.failed("Chế độ đèn không hợp lệ: \(newMode).")
        }
        try runOnSessionQueue {
            if newMode == "torch" {
                guard let device = self.currentDevice, device.hasTorch else {
                    throw CameraEngineError.unsupported("Máy này không có đèn pin (torch).")
                }
            }
            if newMode == "on" || newMode == "auto" {
                guard let device = self.currentDevice, device.hasFlash else {
                    throw CameraEngineError.unsupported("Ống kính này không có đèn flash.")
                }
            }
            self.flashMode = newMode
            if let device = self.currentDevice {
                self.applyTorchLocked(device)
            }
        }
    }

    private func applyTorchLocked(_ device: AVCaptureDevice) {
        guard device.hasTorch else { return }
        let target: AVCaptureDevice.TorchMode = flashMode == "torch" ? .on : .off
        guard device.torchMode != target else { return }
        do {
            try device.lockForConfiguration()
            device.torchMode = target
            device.unlockForConfiguration()
        } catch {
            // Không bật/tắt được torch thì giữ nguyên trạng thái thật của máy.
        }
    }

    func setZoom(_ normalized: Double) throws {
        try runOnSessionQueue {
            self.zoomNormalized = min(max(normalized, 0), 1)
            guard self.configureSessionIfNeeded(), let device = self.currentDevice else {
                throw CameraEngineError.unavailable("Máy ảnh chưa sẵn sàng để phóng to.")
            }
            self.applyZoomLocked(device)
        }
    }

    /// Ánh xạ 0..1 theo thang logarit vào khoảng zoom thật của thiết bị.
    private func applyZoomLocked(_ device: AVCaptureDevice) {
        let minZoom = max(device.minAvailableVideoZoomFactor, 1)
        let maxZoom = max(device.maxAvailableVideoZoomFactor, minZoom)
        let factor = minZoom * pow(maxZoom / minZoom, CGFloat(zoomNormalized))
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = min(max(factor, minZoom), maxZoom)
            device.unlockForConfiguration()
        } catch {
            // Giữ nguyên zoom hiện tại nếu không khoá được cấu hình.
        }
    }

    func setVideoQuality(_ key: String) throws {
        try runOnSessionQueue {
            guard !self.movieOutput.isRecording else {
                throw CameraEngineError.failed("Đang quay video, không đổi chất lượng được.")
            }
            guard self.configureSessionIfNeeded(), let device = self.currentDevice else {
                throw CameraEngineError.unavailable("Máy ảnh chưa sẵn sàng.")
            }
            guard self.bestFormat(for: device, qualityKey: key, requireHdr: false) != nil else {
                throw CameraEngineError.unsupported("Máy không hỗ trợ độ phân giải \(key).")
            }
            if self.hdrMode == "hdr",
               self.bestFormat(for: device, qualityKey: key, requireHdr: true) == nil {
                throw CameraEngineError.unsupported(
                    "Độ phân giải \(key) không quay HDR được trên máy này. Tắt HDR trước rồi chọn lại."
                )
            }
            self.selectedQualityKey = key
            if self.mode == "video" {
                self.session.beginConfiguration()
                self.applyModeConfigurationLocked()
                self.session.commitConfiguration()
            }
        }
    }

    func setHdrMode(_ newMode: String) throws {
        try runOnSessionQueue {
            switch newMode {
            case "sdr":
                self.hdrMode = "sdr"
            case "hdr":
                guard let device = self.currentDevice,
                      device.formats.contains(where: { $0.isVideoHDRSupported }) else {
                    throw CameraEngineError.unsupported("Máy này không quay HDR được.")
                }
                if let key = self.selectedQualityKey,
                   self.bestFormat(for: device, qualityKey: key, requireHdr: true) == nil {
                    throw CameraEngineError.unsupported(
                        "Độ phân giải đang chọn không quay HDR được. Chọn độ phân giải khác trước."
                    )
                }
                self.hdrMode = "hdr"
            case "hdr10":
                throw CameraEngineError.unsupported(
                    "HDR10 không được báo trên iOS vì hệ thống không cho phân biệt định dạng này."
                )
            default:
                throw CameraEngineError.failed("Chế độ HDR không hợp lệ: \(newMode).")
            }
            guard self.configureSessionIfNeeded(), let device = self.currentDevice else { return }
            if self.mode == "video" {
                self.session.beginConfiguration()
                self.applyModeConfigurationLocked()
                self.session.commitConfiguration()
            } else {
                self.applyHdrLocked(device)
            }
        }
    }

    private func applyHdrLocked(_ device: AVCaptureDevice) {
        guard device.activeFormat.isVideoHDRSupported else { return }
        do {
            try device.lockForConfiguration()
            device.automaticallyAdjustsVideoHDREnabled = false
            device.isVideoHDREnabled = hdrMode == "hdr"
            device.unlockForConfiguration()
        } catch {
            // Giữ nguyên trạng thái HDR thật của máy.
        }
    }

    /// x, y chuẩn hoá 0..1 theo khung preview (gốc trên-trái).
    /// Gọi từ main queue (tầng channel) để đổi điểm qua preview layer.
    func focusAt(x: Double, y: Double) throws {
        let clampedX = min(max(x, 0), 1)
        let clampedY = min(max(y, 0), 1)
        // AVCaptureVideoPreviewLayer tự đổi điểm preview sang toạ độ cảm
        // biến, kể cả khi preview soi gương camera trước.
        let devicePoint: CGPoint
        if let layer = previewLayer, layer.bounds.width > 0, layer.bounds.height > 0 {
            devicePoint = layer.captureDevicePointConverted(
                fromLayerPoint: CGPoint(
                    x: clampedX * layer.bounds.width,
                    y: clampedY * layer.bounds.height
                )
            )
        } else {
            devicePoint = CGPoint(x: clampedY, y: clampedX)
        }
        try runOnSessionQueue {
            guard self.configureSessionIfNeeded(), let device = self.currentDevice else {
                throw CameraEngineError.unavailable("Máy ảnh chưa sẵn sàng để lấy nét.")
            }
            let point = devicePoint
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported,
                   device.isFocusModeSupported(.autoFocus) {
                    device.focusPointOfInterest = point
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported,
                   device.isExposureModeSupported(.autoExpose) {
                    device.exposurePointOfInterest = point
                    device.exposureMode = .autoExpose
                }
                device.unlockForConfiguration()
            } catch {
                throw CameraEngineError.failed("Không lấy nét được tại điểm đã chạm.")
            }
        }
    }

    // MARK: - Chụp ảnh

    func takePhoto(format: String, completion: @escaping (MediaResult) -> Void) {
        let normalized = format.lowercased()
        guard ["jpg", "jpeg", "png", "webp"].contains(normalized) else {
            completion(.failure(.failed("Định dạng ảnh không hợp lệ: \(format).")))
            return
        }
        if normalized == "webp" {
            // AVFoundation/UIImage không ghi WebP thật được trên iOS.
            completion(.failure(.unsupported(
                "iOS không ghi được ảnh WebP. Chọn JPG hoặc PNG."
            )))
            return
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.configureSessionIfNeeded(), let device = self.currentDevice else {
                completion(.failure(.unavailable(
                    "Chưa có quyền máy ảnh hoặc không mở được máy ảnh."
                )))
                return
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            self.updateConnectionOrientations()

            let settings = AVCapturePhotoSettings(
                format: [AVVideoCodecKey: AVVideoCodecType.jpeg]
            )
            if device.hasFlash {
                switch self.flashMode {
                case "on": settings.flashMode = .on
                case "auto": settings.flashMode = .auto
                default: settings.flashMode = .off
                }
            }
            if self.mode == "portrait" {
                // Bật dữ liệu chiều sâu thật; chỉ đặt khi output báo hỗ trợ
                // để tránh exception của AVFoundation.
                if self.photoOutput.isDepthDataDeliverySupported {
                    self.photoOutput.isDepthDataDeliveryEnabled = true
                    settings.isDepthDataDeliveryEnabled = true
                }
                if self.photoOutput.isPortraitEffectsMatteDeliverySupported {
                    self.photoOutput.isPortraitEffectsMatteDeliveryEnabled = true
                    settings.isPortraitEffectsMatteDeliveryEnabled = true
                }
                if !settings.isDepthDataDeliveryEnabled {
                    completion(.failure(.unsupported(
                        "Ống kính hiện tại không chụp chân dung có chiều sâu được."
                    )))
                    return
                }
            } else {
                if self.photoOutput.isDepthDataDeliverySupported {
                    self.photoOutput.isDepthDataDeliveryEnabled = false
                }
                if self.photoOutput.isPortraitEffectsMatteDeliverySupported {
                    self.photoOutput.isPortraitEffectsMatteDeliveryEnabled = false
                }
            }

            self.photoCompletions[settings.uniqueID] = completion
            self.photoFormats[settings.uniqueID] = normalized == "jpeg" ? "jpg" : normalized
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    // MARK: - Quay video

    func startRecording(format: String, completion: @escaping (Result<Bool, CameraEngineError>) -> Void) {
        guard format.lowercased() == "mp4" else {
            completion(.failure(.unsupported("iOS chỉ quay được MP4 trong ứng dụng này.")))
            return
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard !self.movieOutput.isRecording else {
                completion(.failure(.failed("Đang quay video rồi.")))
                return
            }
            guard self.configureSessionIfNeeded() else {
                completion(.failure(.unavailable(
                    "Chưa có quyền máy ảnh hoặc không mở được máy ảnh."
                )))
                return
            }
            // Đảm bảo format/preset quay video đã áp trước khi ghi.
            self.session.beginConfiguration()
            let previousMode = self.mode
            if previousMode != "video" {
                self.mode = "video"
            }
            self.applyModeConfigurationLocked()
            self.session.commitConfiguration()

            if !self.session.isRunning {
                self.session.startRunning()
            }
            self.updateConnectionOrientations()
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("camera-\(UUID().uuidString).mp4")
            self.recordingTempURL = url
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
            completion(.success(true))
        }
    }

    func stopRecording(completion: @escaping (MediaResult) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.movieOutput.isRecording else {
                completion(.failure(.failed("Chưa có video nào đang quay.")))
                return
            }
            self.recordingCompletion = completion
            self.movieOutput.stopRecording()
        }
    }

    // MARK: - Lưu file + thư viện ảnh

    private func mediaDirectory() throws -> URL {
        let documents = try FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let directory = documents.appendingPathComponent("Camera Testing", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        return directory
    }

    private func timestampName(prefix: String, ext: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
        return "\(prefix)_\(formatter.string(from: Date())).\(ext)"
    }

    /// Lưu vào Photos (xin quyền addOnly khi cần). Trả localIdentifier nếu
    /// lưu thành công; không lưu được vẫn trả file local cho Dart dùng.
    private func saveToPhotoLibrary(
        fileURL: URL,
        isVideo: Bool,
        completion: @escaping (String?) -> Void
    ) {
        let performSave = {
            var placeholderId: String?
            PHPhotoLibrary.shared().performChanges {
                let request = isVideo
                    ? PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
                    : PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
                placeholderId = request?.placeholderForCreatedAsset?.localIdentifier
            } completionHandler: { success, _ in
                completion(success ? placeholderId : nil)
            }
        }
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited:
            performSave()
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                if status == .authorized || status == .limited {
                    performSave()
                } else {
                    completion(nil)
                }
            }
        default:
            completion(nil)
        }
    }

    private func finishMedia(
        fileURL: URL,
        name: String,
        isVideo: Bool,
        completion: @escaping (MediaResult) -> Void
    ) {
        saveToPhotoLibrary(fileURL: fileURL, isVideo: isVideo) { localIdentifier in
            completion(.success([
                "path": fileURL.path,
                "uri": localIdentifier ?? fileURL.absoluteString,
                "isVideo": isVideo,
                "name": name,
            ]))
        }
    }
}

// MARK: - AVCapturePhotoCaptureDelegate

extension CameraEngine: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        let id = photo.resolvedSettings.uniqueID
        sessionQueue.async { [weak self] in
            guard let self,
                  let completion = self.photoCompletions.removeValue(forKey: id) else { return }
            let format = self.photoFormats.removeValue(forKey: id) ?? "jpg"
            if let error {
                completion(.failure(.failed("Chụp ảnh thất bại: \(error.localizedDescription)")))
                return
            }
            guard let jpegData = photo.fileDataRepresentation() else {
                completion(.failure(.failed("Không đọc được dữ liệu ảnh vừa chụp.")))
                return
            }
            do {
                let data: Data
                if format == "png" {
                    // Transcode thật JPG -> PNG bằng UIImage.
                    guard let image = UIImage(data: jpegData),
                          let pngData = image.pngData() else {
                        completion(.failure(.failed("Không chuyển được ảnh sang PNG.")))
                        return
                    }
                    data = pngData
                } else {
                    data = jpegData
                }
                let name = self.timestampName(prefix: "IMG", ext: format)
                let url = try self.mediaDirectory().appendingPathComponent(name)
                try data.write(to: url, options: .atomic)
                self.finishMedia(fileURL: url, name: name, isVideo: false, completion: completion)
            } catch {
                completion(.failure(.failed("Không lưu được ảnh: \(error.localizedDescription)")))
            }
        }
    }
}

// MARK: - AVCaptureFileOutputRecordingDelegate

extension CameraEngine: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let completion = self.recordingCompletion
            self.recordingCompletion = nil
            self.recordingTempURL = nil
            guard let completion else { return }

            // AVFoundation vẫn có thể báo lỗi kèm file ghi được một phần;
            // chỉ coi là hỏng khi file không tồn tại/rỗng.
            let fileSize = (try? FileManager.default
                .attributesOfItem(atPath: outputFileURL.path)[.size] as? NSNumber)?.intValue ?? 0
            guard fileSize > 0 else {
                completion(.failure(.failed(
                    "Quay video thất bại: \(error?.localizedDescription ?? "không có dữ liệu")."
                )))
                return
            }
            do {
                let name = self.timestampName(prefix: "VID", ext: "mp4")
                let destination = try self.mediaDirectory().appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: outputFileURL, to: destination)
                self.finishMedia(
                    fileURL: destination, name: name, isVideo: true, completion: completion
                )
            } catch {
                completion(.failure(.failed(
                    "Không lưu được video: \(error.localizedDescription)"
                )))
            }
        }
    }
}

// MARK: - AVCaptureMetadataOutputObjectsDelegate (QR)

extension CameraEngine: AVCaptureMetadataOutputObjectsDelegate {
    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard mode == "qr" else { return }
        for object in metadataObjects {
            guard let readable = object as? AVMetadataMachineReadableCodeObject,
                  readable.type == .qr,
                  let value = readable.stringValue, !value.isEmpty else { continue }
            // Chống gửi trùng một mã liên tục khi máy vẫn đang nhìn thấy nó.
            let now = Date()
            if value == lastQrValue, now.timeIntervalSince(lastQrDate) < 1.5 {
                return
            }
            lastQrValue = value
            lastQrDate = now
            emit(["type": "qr", "value": value])
            return
        }
    }
}
