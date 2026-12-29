import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../camera/camera_bridge.dart';
import '../widgets/liquid_glass.dart';

/// Màn hình máy ảnh chính: xem trước toàn màn hình, thanh trên kính,
/// viên thuốc phóng to, thanh chế độ kính lỏng, nút chụp kính lớn,
/// bảng cài đặt kính mờ, dải thư viện và khung quét QR.
///
/// Mọi tính năng đều kiểm tra khả năng thật của máy qua
/// [CameraCapabilities]: chế độ/độ phân giải/HDR máy không hỗ trợ thì
/// hiện mờ kèm thông báo, không hiện nhãn giả.
class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key, this.bridge});

  /// Cho phép tiêm cầu nối giả khi kiểm thử; mặc định dùng kênh thật.
  final CameraBridge? bridge;

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> {
  static const List<double> _zoomOptions = <double>[1, 1.5, 2, 3];
  static const List<String> _photoFormats = <String>['jpg', 'png', 'webp'];
  static const Map<String, String> _hdrLabels = <String, String>{
    'sdr': 'Thường (SDR)',
    'hdr': 'HDR',
    'hdr10': 'HDR10',
  };
  static const Map<String, String> _flashLabels = <String, String>{
    'off': 'Tắt',
    'auto': 'Tự động',
    'on': 'Bật',
    'torch': 'Sáng liên tục',
  };

  late final CameraBridge _bridge = widget.bridge ?? CameraBridge();
  StreamSubscription<CameraEvent>? _eventSub;

  CameraCapabilities _caps = const CameraCapabilities();
  bool? _permissionGranted; // null: đang kiểm tra.
  String _lensFacing = 'back';
  String _mode = 'photo';
  String _flashMode = 'off';
  int _timerSeconds = 0;
  bool _showGrid = false;
  bool _showSettings = false;
  bool _showGallery = false;
  double _zoomLabel = 1;
  String? _videoQualityKey;
  String _hdrMode = 'sdr';
  String _photoFormat = 'jpg';

  List<MediaItem> _recentMedia = const <MediaItem>[];
  String? _qrValue;
  Offset? _focusPoint;
  int _focusSerial = 0;
  Timer? _focusTimer;
  int? _countdown;
  Timer? _countdownTimer;
  bool _recording = false;
  int _recordSeconds = 0;
  Timer? _recordTimer;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _eventSub = _bridge.events.listen(
      _onCameraEvent,
      onError: (Object error) {
        if (mounted) {
          _showMessage('Không nhận được sự kiện từ máy ảnh.');
        }
      },
    );
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    unawaited(_eventSub?.cancel());
    _focusTimer?.cancel();
    _countdownTimer?.cancel();
    _recordTimer?.cancel();
    super.dispose();
  }

  // ---------------------------------------------------------------- khởi tạo

  Future<void> _bootstrap() async {
    setState(() => _permissionGranted = null);
    // Đọc khả năng máy trước nếu phía gốc cho phép; lỗi ở bước này chưa
    // kết luận được gì vì có thể chỉ do chưa cấp quyền.
    try {
      final CameraCapabilities caps = await _bridge.getCapabilities();
      if (mounted) {
        setState(() => _caps = caps);
      }
    } on PlatformException {
      // Bỏ qua, xin quyền xong sẽ đọc lại.
    } on MissingPluginException {
      // Bỏ qua, bước xin quyền sẽ báo rõ.
    }

    bool granted = false;
    try {
      granted = await _bridge.requestPermissions();
    } on PlatformException catch (error) {
      _showPlatformError(error, 'Không xin được quyền máy ảnh');
    } on MissingPluginException {
      _showMessage('Phần máy ảnh gốc chưa sẵn sàng trên thiết bị này.');
    }
    if (!mounted) {
      return;
    }
    setState(() => _permissionGranted = granted);
    if (!granted) {
      return;
    }

    try {
      final CameraCapabilities caps = await _bridge.getCapabilities();
      if (mounted) {
        setState(() => _caps = caps);
      }
    } on PlatformException catch (error) {
      _showPlatformError(error, 'Không đọc được khả năng của máy ảnh');
    }
    _reconcileWithCapabilities();
    await _applyInitialSettings();
    await _refreshRecentMedia();
  }

  /// Đưa lựa chọn hiện tại về giá trị máy thật sự hỗ trợ.
  void _reconcileWithCapabilities() {
    if (!_caps.supportsMode(_mode)) {
      _mode = 'photo';
    }
    if (_lensFacing == 'front' && !_caps.hasFrontCamera) {
      _lensFacing = 'back';
    }
    if (_lensFacing == 'back' && !_caps.hasBackCamera && _caps.hasFrontCamera) {
      _lensFacing = 'front';
    }
    if (!_caps.hasFlash) {
      _flashMode = 'off';
    }
    final bool qualityKnown = _caps.supportedVideoQualities
        .any((VideoQuality q) => q.key == _videoQualityKey);
    if (!qualityKnown) {
      _videoQualityKey = _defaultVideoQualityKey();
    }
    if (!_caps.supportedHdrModes.contains(_hdrMode)) {
      _hdrMode = _caps.supportedHdrModes.first;
    }
  }

  String? _defaultVideoQualityKey() {
    if (_caps.supportedVideoQualities.isEmpty) {
      return null;
    }
    for (final VideoQuality quality in _caps.supportedVideoQualities) {
      if (quality.height == 1080) {
        return quality.key;
      }
    }
    return _caps.supportedVideoQualities.first.key;
  }

  Future<void> _applyInitialSettings() async {
    await _guard(() async {
      await _bridge.setLensFacing(_lensFacing);
      await _bridge.setMode(_mode);
      await _bridge.setFlashMode(_flashMode);
      await _bridge.setZoom(_linearZoom(_zoomLabel));
      final String? qualityKey = _videoQualityKey;
      if (qualityKey != null) {
        await _bridge.setVideoQuality(qualityKey);
      }
      await _bridge.setHdrMode(_hdrMode);
    }, 'Không áp dụng được cài đặt máy ảnh');
  }

  Future<void> _refreshRecentMedia() async {
    try {
      final List<MediaItem> media = await _bridge.getRecentMedia(limit: 30);
      if (mounted) {
        setState(() => _recentMedia = media);
      }
    } on PlatformException catch (error) {
      _showPlatformError(error, 'Không đọc được thư viện ảnh');
    } on MissingPluginException {
      // Thư viện rỗng, không chặn chụp ảnh.
    }
  }

  void _onCameraEvent(CameraEvent event) {
    if (!mounted) {
      return;
    }
    if (event.isQr) {
      setState(() => _qrValue = event.qrValue);
    } else if (event.isCapabilities) {
      setState(() {
        _caps = event.capabilities!;
        _reconcileWithCapabilities();
      });
    } else if (event.isError) {
      final String message = event.message ?? '';
      _showMessage(
        message.isEmpty ? 'Máy ảnh báo lỗi không rõ nguyên nhân.' : message,
      );
    }
  }

  // ------------------------------------------------------------- tiện ích

  /// Ánh xạ nhãn phóng to 1x–3x sang thang tuyến tính 0..1 của phía gốc.
  double _linearZoom(double label) => ((label - 1) / 2).clamp(0.0, 1.0);

  Future<void> _guard(
    Future<void> Function() action,
    String failurePrefix,
  ) async {
    try {
      await action();
    } on PlatformException catch (error) {
      _showPlatformError(error, failurePrefix);
    } on MissingPluginException {
      _showMessage('Phần máy ảnh gốc chưa sẵn sàng trên thiết bị này.');
    }
  }

  void _showPlatformError(PlatformException error, String prefix) {
    final String detail = (error.message ?? '').trim();
    _showMessage(detail.isEmpty ? '$prefix.' : '$prefix: $detail');
  }

  void _showMessage(String message) {
    if (!mounted) {
      return;
    }
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  // ------------------------------------------------------------- thao tác

  void _cycleFlash() {
    if (!_caps.hasFlash) {
      _showMessage('Máy này không có đèn flash.');
      return;
    }
    const List<String> order = <String>['off', 'auto', 'on', 'torch'];
    final String next = order[(order.indexOf(_flashMode) + 1) % order.length];
    setState(() => _flashMode = next);
    unawaited(_guard(
      () => _bridge.setFlashMode(next),
      'Không đổi được chế độ đèn flash',
    ));
    _showMessage('Đèn flash: ${_flashLabels[next]}');
  }

  void _cycleTimer() {
    const List<int> order = <int>[0, 3, 10];
    final int next = order[(order.indexOf(_timerSeconds) + 1) % order.length];
    setState(() => _timerSeconds = next);
    _showMessage(
      next == 0 ? 'Đã tắt hẹn giờ chụp.' : 'Hẹn giờ chụp $next giây.',
    );
  }

  void _selectZoom(double label) {
    setState(() => _zoomLabel = label);
    unawaited(_guard(
      () => _bridge.setZoom(_linearZoom(label)),
      'Không phóng to được',
    ));
  }

  void _selectMode(String mode) {
    if (_recording) {
      _showMessage('Đang quay video, hãy dừng quay trước khi đổi chế độ.');
      return;
    }
    setState(() {
      _mode = mode;
      if (mode != 'qr') {
        _qrValue = null;
      }
    });
    unawaited(_guard(
      () => _bridge.setMode(mode),
      'Không đổi được chế độ chụp',
    ));
  }

  void _onDisabledMode(LiquidModeItem item) {
    _showMessage(
      item.disabledReason ??
          'Máy này không hỗ trợ chế độ ${item.label}.',
    );
  }

  void _flipCamera() {
    if (_recording) {
      _showMessage('Đang quay video, hãy dừng quay trước khi đổi camera.');
      return;
    }
    if (!_caps.canSwitchLens) {
      _showMessage(
        _caps.hasBackCamera
            ? 'Máy này không có camera trước.'
            : 'Máy này không có camera sau.',
      );
      return;
    }
    final String next = _lensFacing == 'back' ? 'front' : 'back';
    setState(() => _lensFacing = next);
    unawaited(_guard(
      () => _bridge.setLensFacing(next),
      'Không đổi được camera',
    ));
  }

  void _onPreviewTap(TapDownDetails details, Size size) {
    if (_permissionGranted != true || size.isEmpty) {
      return;
    }
    final Offset local = details.localPosition;
    setState(() {
      _focusPoint = local;
      _focusSerial++;
    });
    _focusTimer?.cancel();
    _focusTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) {
        setState(() => _focusPoint = null);
      }
    });
    unawaited(_guard(
      () => _bridge.focusAt(local.dx / size.width, local.dy / size.height),
      'Không lấy nét được tại điểm đã chạm',
    ));
  }

  void _onShutterPressed() {
    if (_permissionGranted != true || _busy) {
      return;
    }
    if (_mode == 'qr') {
      _showMessage('Đưa mã QR vào khung, app sẽ tự nhận diện.');
      return;
    }
    if (_mode == 'video') {
      unawaited(_recording ? _stopRecording() : _startRecording());
      return;
    }
    if (_countdown != null) {
      _countdownTimer?.cancel();
      setState(() => _countdown = null);
      _showMessage('Đã huỷ hẹn giờ chụp.');
      return;
    }
    if (_timerSeconds > 0) {
      setState(() => _countdown = _timerSeconds);
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) {
          return;
        }
        final int remaining = (_countdown ?? 1) - 1;
        if (remaining <= 0) {
          _countdownTimer?.cancel();
          setState(() => _countdown = null);
          unawaited(_takePhoto());
        } else {
          setState(() => _countdown = remaining);
        }
      });
      return;
    }
    unawaited(_takePhoto());
  }

  Future<void> _takePhoto() async {
    setState(() => _busy = true);
    try {
      final MediaItem item = await _bridge.takePhoto(_photoFormat);
      if (!mounted) {
        return;
      }
      setState(() {
        _recentMedia = <MediaItem>[
          item,
          ..._recentMedia.where((MediaItem e) => e != item),
        ];
      });
      _showMessage('Đã lưu ảnh ${item.name}.');
      unawaited(_refreshRecentMedia());
    } on PlatformException catch (error) {
      _showPlatformError(error, 'Chụp ảnh thất bại');
    } on MissingPluginException {
      _showMessage('Phần máy ảnh gốc chưa sẵn sàng trên thiết bị này.');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _startRecording() async {
    setState(() => _busy = true);
    try {
      final bool started = await _bridge.startRecording();
      if (!mounted) {
        return;
      }
      if (!started) {
        _showMessage('Không bắt đầu quay được. Hãy thử lại.');
        return;
      }
      setState(() {
        _recording = true;
        _recordSeconds = 0;
      });
      _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) {
          setState(() => _recordSeconds++);
        }
      });
    } on PlatformException catch (error) {
      _showPlatformError(error, 'Không bắt đầu quay được');
    } on MissingPluginException {
      _showMessage('Phần máy ảnh gốc chưa sẵn sàng trên thiết bị này.');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _stopRecording() async {
    setState(() => _busy = true);
    try {
      final MediaItem item = await _bridge.stopRecording();
      _recordTimer?.cancel();
      if (!mounted) {
        return;
      }
      setState(() {
        _recording = false;
        _recentMedia = <MediaItem>[
          item,
          ..._recentMedia.where((MediaItem e) => e != item),
        ];
      });
      _showMessage('Đã lưu video ${item.name}.');
      unawaited(_refreshRecentMedia());
    } on PlatformException catch (error) {
      _showPlatformError(error, 'Dừng quay thất bại');
    } on MissingPluginException {
      _showMessage('Phần máy ảnh gốc chưa sẵn sàng trên thiết bị này.');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _copyQrValue() async {
    final String? value = _qrValue;
    if (value == null || value.isEmpty) {
      return;
    }
    await Clipboard.setData(ClipboardData(text: value));
    _showMessage('Đã sao chép nội dung mã QR.');
  }

  void _openMediaViewer(MediaItem item) {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (BuildContext context) => _MediaViewerScreen(
            item: item,
            onOpenWithSystemPlayer: () async {
              bool opened = false;
              try {
                opened = await _bridge.openMedia(item);
              } on PlatformException catch (error) {
                _showPlatformError(error, 'Không mở được tệp');
                return;
              }
              if (!opened) {
                _showMessage('Không có ứng dụng nào mở được tệp này.');
              }
            },
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- giao diện

  List<LiquidModeItem> get _modeItems => <LiquidModeItem>[
        LiquidModeItem(
          key: 'night',
          label: 'Ban đêm',
          icon: Icons.nightlight_outlined,
          enabled: _caps.supportsNight,
          disabledReason: 'Máy này không hỗ trợ chế độ Ban đêm.',
        ),
        LiquidModeItem(
          key: 'portrait',
          label: 'Chân dung',
          icon: Icons.face_outlined,
          enabled: _caps.supportsPortrait,
          disabledReason: 'Máy này không hỗ trợ chế độ Chân dung.',
        ),
        const LiquidModeItem(
          key: 'photo',
          label: 'Ảnh',
          icon: Icons.photo_camera_outlined,
        ),
        const LiquidModeItem(
          key: 'video',
          label: 'Video',
          icon: Icons.videocam_outlined,
        ),
        LiquidModeItem(
          key: 'qr',
          label: 'Quét QR',
          icon: Icons.qr_code_outlined,
          enabled: _caps.supportsQr,
          disabledReason: 'Máy này không hỗ trợ quét mã QR.',
        ),
      ];

  IconData get _flashIcon {
    switch (_flashMode) {
      case 'auto':
        return Icons.flash_auto_outlined;
      case 'on':
        return Icons.flash_on_outlined;
      case 'torch':
        return Icons.flashlight_on_outlined;
      default:
        return Icons.flash_off_outlined;
    }
  }

  Widget _buildPreview() {
    if (_permissionGranted != true) {
      return const ColoredBox(color: Colors.black);
    }
    if (Platform.isAndroid) {
      return const AndroidView(viewType: CameraBridge.previewViewType);
    }
    if (Platform.isIOS) {
      return const UiKitView(viewType: CameraBridge.previewViewType);
    }
    return const ColoredBox(
      color: Colors.black,
      child: Center(
        child: Text(
          'Xem trước máy ảnh chỉ có trên Android và iOS.',
          style: TextStyle(color: Colors.white70),
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return GlassPanel(
      borderRadius: 999,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          GlassIconButton(
            icon: _flashIcon,
            semanticLabel:
                'Đèn flash, hiện tại ${_flashLabels[_flashMode]}',
            dimmed: !_caps.hasFlash,
            selected: _flashMode != 'off' && _caps.hasFlash,
            onPressed: _cycleFlash,
          ),
          GlassIconButton(
            icon: Icons.timer_outlined,
            semanticLabel: _timerSeconds == 0
                ? 'Hẹn giờ chụp đang tắt'
                : 'Hẹn giờ chụp $_timerSeconds giây',
            selected: _timerSeconds > 0,
            badgeText: _timerSeconds > 0 ? '${_timerSeconds}s' : null,
            onPressed: _cycleTimer,
          ),
          GlassIconButton(
            icon: Icons.grid_view_outlined,
            semanticLabel: _showGrid ? 'Tắt lưới căn khung' : 'Bật lưới căn khung',
            selected: _showGrid,
            onPressed: () => setState(() => _showGrid = !_showGrid),
          ),
          GlassIconButton(
            icon: Icons.tune_outlined,
            semanticLabel: 'Cài đặt chụp',
            selected: _showSettings,
            onPressed: () =>
                setState(() => _showSettings = !_showSettings),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsPanel() {
    return GlassPanel(
      strong: true,
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 380),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Expanded(
                    child: Text(
                      'Cài đặt chụp',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    tooltip: 'Đóng cài đặt',
                    onPressed: () => setState(() => _showSettings = false),
                  ),
                ],
              ),
              const _SettingsHeading('Độ phân giải video'),
              if (_caps.supportedVideoQualities.isEmpty)
                const _UnsupportedNote(
                  'Máy chưa báo độ phân giải video nào được hỗ trợ.',
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _caps.supportedVideoQualities
                      .map((VideoQuality quality) {
                    final String sub = quality.sizeLabel;
                    return _SettingChip(
                      label: sub.isEmpty
                          ? quality.label
                          : '${quality.label} · $sub',
                      selected: quality.key == _videoQualityKey,
                      onTap: () {
                        setState(() => _videoQualityKey = quality.key);
                        unawaited(_guard(
                          () => _bridge.setVideoQuality(quality.key),
                          'Không đổi được độ phân giải video',
                        ));
                      },
                    );
                  }).toList(growable: false),
                ),
              const _SettingsHeading('HDR'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _caps.supportedHdrModes.map((String mode) {
                  return _SettingChip(
                    label: _hdrLabels[mode] ?? mode.toUpperCase(),
                    selected: mode == _hdrMode,
                    onTap: () {
                      setState(() => _hdrMode = mode);
                      unawaited(_guard(
                        () => _bridge.setHdrMode(mode),
                        'Không đổi được chế độ HDR',
                      ));
                    },
                  );
                }).toList(growable: false),
              ),
              if (_caps.supportedHdrModes.length == 1 &&
                  _caps.supportedHdrModes.first == 'sdr')
                const _UnsupportedNote(
                  'Máy này không hỗ trợ HDR, chỉ chụp/quay thường (SDR).',
                ),
              const _SettingsHeading('Định dạng ảnh'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _photoFormats.map((String format) {
                  return _SettingChip(
                    label: format.toUpperCase(),
                    selected: format == _photoFormat,
                    onTap: () => setState(() => _photoFormat = format),
                  );
                }).toList(growable: false),
              ),
              const _SettingsHeading('Định dạng video'),
              const Wrap(
                spacing: 8,
                children: <Widget>[
                  _SettingChip(label: 'MP4', selected: true, onTap: null),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildZoomPill() {
    return GlassPanel(
      borderRadius: 999,
      padding: const EdgeInsets.all(4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: _zoomOptions.map((double label) {
          final bool selected = label == _zoomLabel;
          final String text =
              label == label.roundToDouble() ? '${label.toInt()}x' : '${label}x';
          return Semantics(
            button: true,
            selected: selected,
            label: 'Phóng to $text',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _selectZoom(label),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                padding:
                    const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: selected
                      ? const Color(0xE6FFFFFF)
                      : Colors.transparent,
                ),
                child: Text(
                  text,
                  style: TextStyle(
                    color: selected ? Colors.black : Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          );
        }).toList(growable: false),
      ),
    );
  }

  Widget _buildShutter() {
    final bool isVideo = _mode == 'video';
    final bool isQr = _mode == 'qr';
    final Color innerColor = isVideo
        ? const Color(0xFFE53935)
        : (isQr ? const Color(0x66FFFFFF) : Colors.white);
    return Semantics(
      button: true,
      label: isVideo
          ? (_recording ? 'Dừng quay video' : 'Bắt đầu quay video')
          : (isQr ? 'Đang quét mã QR' : 'Chụp ảnh'),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _onShutterPressed,
        child: Container(
          width: 78,
          height: 78,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 4),
            boxShadow: const <BoxShadow>[
              BoxShadow(
                color: Color(0x40000000),
                offset: Offset(0, 8),
                blurRadius: 22,
              ),
            ],
          ),
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              width: _recording ? 30 : 62,
              height: _recording ? 30 : 62,
              decoration: BoxDecoration(
                color: innerColor,
                borderRadius:
                    BorderRadius.circular(_recording ? 8 : 999),
              ),
              child: isQr
                  ? const Icon(
                      Icons.qr_code_outlined,
                      color: Colors.white,
                      size: 30,
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildThumbnailButton() {
    final MediaItem? latest =
        _recentMedia.isEmpty ? null : _recentMedia.first;
    return Semantics(
      button: true,
      label: 'Thư viện ảnh và video',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (_recentMedia.isEmpty) {
            _showMessage('Chưa có ảnh hay video nào. Hãy chụp thử một tấm.');
            return;
          }
          setState(() => _showGallery = !_showGallery);
        },
        child: Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0x99FFFFFF), width: 1.5),
            color: const Color(0x33000000),
          ),
          child: ClipOval(
            child: latest == null
                ? const Icon(
                    Icons.photo_library_outlined,
                    color: Colors.white,
                    size: 24,
                  )
                : _MediaThumbnail(item: latest),
          ),
        ),
      ),
    );
  }

  Widget _buildGalleryStrip() {
    return GlassPanel(
      strong: true,
      padding: const EdgeInsets.all(10),
      child: SizedBox(
        height: 76,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: _recentMedia.length,
          separatorBuilder: (BuildContext context, int index) =>
              const SizedBox(width: 8),
          itemBuilder: (BuildContext context, int index) {
            final MediaItem item = _recentMedia[index];
            return Semantics(
              button: true,
              label: item.isVideo
                  ? 'Video ${item.name}'
                  : 'Ảnh ${item.name}',
              child: GestureDetector(
                onTap: () => _openMediaViewer(item),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: SizedBox(
                    width: 76,
                    height: 76,
                    child: _MediaThumbnail(item: item),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildQrResultCard() {
    return GlassPanel(
      strong: true,
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      child: Row(
        children: <Widget>[
          const Icon(Icons.qr_code_outlined, color: Colors.white, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: SelectableText(
              _qrValue ?? '',
              maxLines: 3,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.content_copy_outlined,
                color: Colors.white),
            tooltip: 'Sao chép nội dung mã QR',
            onPressed: () => unawaited(_copyQrValue()),
          ),
          IconButton(
            icon: const Icon(Icons.close, color: Colors.white),
            tooltip: 'Đóng kết quả quét',
            onPressed: () => setState(() => _qrValue = null),
          ),
        ],
      ),
    );
  }

  Widget _buildPermissionOverlay() {
    final bool checking = _permissionGranted == null;
    return ColoredBox(
      color: const Color(0xB3000000),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: GlassPanel(
            strong: true,
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  checking
                      ? Icons.photo_camera_outlined
                      : Icons.no_photography_outlined,
                  color: Colors.white,
                  size: 44,
                ),
                const SizedBox(height: 14),
                Text(
                  checking
                      ? 'Đang kiểm tra quyền máy ảnh…'
                      : 'Chưa cấp quyền máy ảnh',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  checking
                      ? 'Chờ một chút nhé.'
                      : 'Camera Testing cần quyền máy ảnh để chụp ảnh, quay video '
                          'và quét mã QR. Ảnh và video chỉ lưu trên máy này.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xCCFFFFFF),
                    fontSize: 14,
                    height: 1.4,
                  ),
                ),
                if (!checking) ...<Widget>[
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: () => unawaited(_bootstrap()),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 13,
                      ),
                    ),
                    child: const Text('Cấp quyền máy ảnh'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  String get _recordElapsedLabel {
    final int minutes = _recordSeconds ~/ 60;
    final int seconds = _recordSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final Size size = constraints.biggest;
          return Stack(
            fit: StackFit.expand,
            children: <Widget>[
              // Xem trước toàn màn hình, chạm để lấy nét.
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (TapDownDetails details) =>
                    _onPreviewTap(details, size),
                child: _buildPreview(),
              ),
              if (_showGrid && _permissionGranted == true)
                const IgnorePointer(child: CustomPaint(painter: _GridPainter())),
              if (_mode == 'qr' && _permissionGranted == true)
                const IgnorePointer(
                  child: Center(child: _QrFrame()),
                ),
              if (_focusPoint != null)
                Positioned(
                  left: _focusPoint!.dx - 36,
                  top: _focusPoint!.dy - 36,
                  child: IgnorePointer(
                    child: _FocusRing(key: ValueKey<int>(_focusSerial)),
                  ),
                ),
              // Thanh trên kính.
              Positioned(
                top: 0,
                left: 16,
                right: 16,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: _buildTopBar(),
                  ),
                ),
              ),
              if (_recording)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 76),
                      child: Center(
                        child: GlassPanel(
                          borderRadius: 999,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 7,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Container(
                                width: 10,
                                height: 10,
                                decoration: const BoxDecoration(
                                  color: Color(0xFFE53935),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                _recordElapsedLabel,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (_showSettings)
                Positioned(
                  top: 0,
                  left: 16,
                  right: 16,
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 82),
                      child: _buildSettingsPanel(),
                    ),
                  ),
                ),
              if (_countdown != null)
                IgnorePointer(
                  child: Center(
                    child: Text(
                      '$_countdown',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 96,
                        fontWeight: FontWeight.w800,
                        shadows: <Shadow>[
                          Shadow(color: Color(0x80000000), blurRadius: 24),
                        ],
                      ),
                    ),
                  ),
                ),
              if (_mode == 'qr' &&
                  _qrValue != null &&
                  _qrValue!.isNotEmpty)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 232,
                  child: _buildQrResultCard(),
                ),
              if (_showGallery && _recentMedia.isNotEmpty)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 232,
                  child: _buildGalleryStrip(),
                ),
              // Cụm điều khiển dưới: phóng to, chụp, thanh chế độ.
              Positioned(
                left: 16,
                right: 16,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _buildZoomPill(),
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: <Widget>[
                            _buildThumbnailButton(),
                            _buildShutter(),
                            GlassIconButton(
                              icon: Icons.cameraswitch_outlined,
                              semanticLabel: _lensFacing == 'back'
                                  ? 'Đổi sang camera trước'
                                  : 'Đổi sang camera sau',
                              dimmed: !_caps.canSwitchLens,
                              size: 52,
                              onPressed: _flipCamera,
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        LiquidModeBar(
                          items: _modeItems,
                          selectedKey: _mode,
                          onChanged: _selectMode,
                          onDisabledTap: _onDisabledMode,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (_permissionGranted != true) _buildPermissionOverlay(),
            ],
          );
        },
      ),
    );
  }
}

/// Tiêu đề một mục trong bảng cài đặt.
class _SettingsHeading extends StatelessWidget {
  const _SettingsHeading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Text(
        text,
        style: const TextStyle(
          color: Color(0xE6FFFFFF),
          fontSize: 13,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

/// Dòng báo máy không hỗ trợ, thay cho lựa chọn giả.
class _UnsupportedNote extends StatelessWidget {
  const _UnsupportedNote(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Icon(
            Icons.info_outline,
            color: Color(0xB3FFFFFF),
            size: 16,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                color: Color(0xB3FFFFFF),
                fontSize: 13,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Viên thuốc lựa chọn trong bảng cài đặt kính.
class _SettingChip extends StatelessWidget {
  const _SettingChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: selected
                ? const Color(0xF2FFFFFF)
                : const Color(0x26FFFFFF),
            border: Border.all(
              color: selected
                  ? const Color(0xFFFFFFFF)
                  : const Color(0x4DFFFFFF),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? Colors.black : Colors.white,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}

/// Ảnh thu nhỏ của một tệp; video hiện biểu tượng phát trên nền tối
/// (không giả khung hình khi chưa đọc được ảnh bìa thật).
class _MediaThumbnail extends StatelessWidget {
  const _MediaThumbnail({required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    if (item.isVideo || item.path.isEmpty) {
      return ColoredBox(
        color: const Color(0xFF1C1E1A),
        child: Icon(
          item.isVideo
              ? Icons.play_circle_outline
              : Icons.image_outlined,
          color: Colors.white,
          size: 28,
        ),
      );
    }
    return Image.file(
      File(item.path),
      fit: BoxFit.cover,
      errorBuilder:
          (BuildContext context, Object error, StackTrace? stackTrace) {
        return const ColoredBox(
          color: Color(0xFF1C1E1A),
          child: Icon(Icons.image_outlined, color: Colors.white, size: 28),
        );
      },
    );
  }
}

/// Vòng lấy nét hiện tại điểm chạm rồi mờ dần.
class _FocusRing extends StatelessWidget {
  const _FocusRing({super.key});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 1.25, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      builder: (BuildContext context, double scale, Widget? child) {
        return Transform.scale(scale: scale, child: child);
      },
      child: Container(
        width: 72,
        height: 72,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFFFD54F), width: 1.8),
        ),
        child: const Center(
          child: SizedBox(
            width: 5,
            height: 5,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Color(0xFFFFD54F),
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Khung ngắm mã QR với bốn góc sáng.
class _QrFrame extends StatelessWidget {
  const _QrFrame();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 248,
      height: 248,
      child: CustomPaint(painter: _QrFramePainter()),
    );
  }
}

class _QrFramePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    const double len = 42;
    const double r = 18;
    final double w = size.width;
    final double h = size.height;
    // Bốn góc bo cong.
    canvas.drawPath(
      Path()
        ..moveTo(0, len)
        ..lineTo(0, r)
        ..quadraticBezierTo(0, 0, r, 0)
        ..lineTo(len, 0),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(w - len, 0)
        ..lineTo(w - r, 0)
        ..quadraticBezierTo(w, 0, w, r)
        ..lineTo(w, len),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(w, h - len)
        ..lineTo(w, h - r)
        ..quadraticBezierTo(w, h, w - r, h)
        ..lineTo(w - len, h),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(len, h)
        ..lineTo(r, h)
        ..quadraticBezierTo(0, h, 0, h - r)
        ..lineTo(0, h - len),
      paint,
    );
  }

  @override
  bool shouldRepaint(_QrFramePainter oldDelegate) => false;
}

/// Lưới căn khung chia ba.
class _GridPainter extends CustomPainter {
  const _GridPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = const Color(0x59FFFFFF)
      ..strokeWidth = 1;
    for (int i = 1; i <= 2; i++) {
      final double x = size.width * i / 3;
      final double y = size.height * i / 3;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(_GridPainter oldDelegate) => false;
}

/// Xem ảnh toàn màn hình (phóng to bằng hai ngón tay); video mở bằng
/// trình phát của hệ thống qua phía gốc.
class _MediaViewerScreen extends StatelessWidget {
  const _MediaViewerScreen({
    required this.item,
    required this.onOpenWithSystemPlayer,
  });

  final MediaItem item;
  final Future<void> Function() onOpenWithSystemPlayer;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(
          item.name.isEmpty ? (item.isVideo ? 'Video' : 'Ảnh') : item.name,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: item.isVideo
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Icon(
                      Icons.movie_outlined,
                      color: Colors.white,
                      size: 64,
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Video sẽ mở bằng trình phát của hệ thống.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xCCFFFFFF)),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed: () => unawaited(onOpenWithSystemPlayer()),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                      ),
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Phát video'),
                    ),
                  ],
                ),
              ),
            )
          : InteractiveViewer(
              minScale: 1,
              maxScale: 5,
              child: Center(
                child: item.path.isEmpty
                    ? const Text(
                        'Không đọc được tệp ảnh này.',
                        style: TextStyle(color: Colors.white70),
                      )
                    : Image.file(
                        File(item.path),
                        fit: BoxFit.contain,
                        errorBuilder: (
                          BuildContext context,
                          Object error,
                          StackTrace? stackTrace,
                        ) {
                          return const Text(
                            'Không đọc được tệp ảnh này.',
                            style: TextStyle(color: Colors.white70),
                          );
                        },
                      ),
              ),
            ),
    );
  }
}
