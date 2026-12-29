import 'dart:async';

import 'package:flutter/services.dart';

/// Cầu nối Dart <-> phần gốc (Kotlin trên Android, Swift trên iOS).
///
/// Hợp đồng kênh nền tảng (hai phía gốc tuân thủ đúng các tên này):
/// - MethodChannel: `com.dart.camera.testing/camera`
/// - EventChannel: `com.dart.camera.testing/camera/events`
/// - PlatformView (xem trước máy ảnh): `com.dart.camera.testing/preview`
///
/// Mọi dữ liệu nhận từ phía gốc đều được phân tích phòng thủ: thiếu trường,
/// sai kiểu hoặc giá trị lạ đều rơi về mặc định an toàn thay vì làm sập app.
class CameraBridge {
  CameraBridge({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  })  : _methods = methodChannel ?? const MethodChannel(methodChannelName),
        _events = eventChannel ?? const EventChannel(eventChannelName);

  static const String methodChannelName = 'com.dart.camera.testing/camera';
  static const String eventChannelName = 'com.dart.camera.testing/camera/events';
  static const String previewViewType = 'com.dart.camera.testing/preview';

  final MethodChannel _methods;
  final EventChannel _events;

  /// Khả năng thật của máy: ống kính, đèn flash, độ phân giải video,
  /// chế độ HDR và các chế độ chụp được hỗ trợ.
  Future<CameraCapabilities> getCapabilities() async {
    final Object? raw =
        await _methods.invokeMethod<Object?>('getCapabilities');
    return CameraCapabilities.fromMap(_asMap(raw));
  }

  /// Xin quyền máy ảnh (và micro khi quay video). Trả về `true` nếu được cấp.
  Future<bool> requestPermissions() async {
    final bool? granted =
        await _methods.invokeMethod<bool>('requestPermissions');
    return granted ?? false;
  }

  /// Chọn ống kính: `back` (sau) hoặc `front` (trước).
  Future<void> setLensFacing(String facing) {
    return _methods.invokeMethod<void>(
      'setLensFacing',
      <String, Object?>{'facing': facing},
    );
  }

  /// Chọn chế độ: `night`, `portrait`, `photo`, `video` hoặc `qr`.
  Future<void> setMode(String mode) {
    return _methods.invokeMethod<void>(
      'setMode',
      <String, Object?>{'mode': mode},
    );
  }

  /// Chọn đèn flash: `off`, `auto`, `on` hoặc `torch` (bật sáng liên tục).
  Future<void> setFlashMode(String mode) {
    return _methods.invokeMethod<void>(
      'setFlashMode',
      <String, Object?>{'mode': mode},
    );
  }

  /// Phóng to tuyến tính trong khoảng 0..1 (0 là nhỏ nhất, 1 là lớn nhất
  /// mà ống kính hiện tại hỗ trợ).
  Future<void> setZoom(double zoom) {
    return _methods.invokeMethod<void>(
      'setZoom',
      <String, Object?>{'zoom': zoom.clamp(0.0, 1.0)},
    );
  }

  /// Chọn độ phân giải video theo khóa lấy từ [CameraCapabilities].
  Future<void> setVideoQuality(String key) {
    return _methods.invokeMethod<void>(
      'setVideoQuality',
      <String, Object?>{'key': key},
    );
  }

  /// Chọn chế độ HDR: `sdr`, `hdr` hoặc `hdr10` (chỉ các giá trị máy hỗ trợ).
  Future<void> setHdrMode(String mode) {
    return _methods.invokeMethod<void>(
      'setHdrMode',
      <String, Object?>{'mode': mode},
    );
  }

  /// Chạm lấy nét tại điểm chuẩn hoá 0..1 theo chiều ngang/dọc của khung xem.
  Future<void> focusAt(double x, double y) {
    return _methods.invokeMethod<void>(
      'focusAt',
      <String, Object?>{
        'x': x.clamp(0.0, 1.0),
        'y': y.clamp(0.0, 1.0),
      },
    );
  }

  /// Chụp ảnh với định dạng `jpg`, `png` hoặc `webp`.
  Future<MediaItem> takePhoto(String format) async {
    final Object? raw = await _methods.invokeMethod<Object?>(
      'takePhoto',
      <String, Object?>{'format': format},
    );
    return MediaItem.fromMap(_asMap(raw));
  }

  /// Bắt đầu quay video (định dạng `mp4`). Trả về `true` nếu đã bắt đầu.
  Future<bool> startRecording() async {
    final bool? started = await _methods.invokeMethod<bool>(
      'startRecording',
      <String, Object?>{'format': 'mp4'},
    );
    return started ?? false;
  }

  /// Dừng quay video và nhận về tệp video vừa quay.
  Future<MediaItem> stopRecording() async {
    final Object? raw =
        await _methods.invokeMethod<Object?>('stopRecording');
    return MediaItem.fromMap(_asMap(raw));
  }

  /// Danh sách ảnh/video gần đây do app chụp/quay, mới nhất trước.
  Future<List<MediaItem>> getRecentMedia({int limit = 30}) async {
    final Object? raw = await _methods.invokeMethod<Object?>(
      'getRecentMedia',
      <String, Object?>{'limit': limit},
    );
    if (raw is! List) {
      return const <MediaItem>[];
    }
    return raw
        .map((Object? item) => MediaItem.fromMap(_asMap(item)))
        .where((MediaItem item) => item.path.isNotEmpty || item.uri.isNotEmpty)
        .toList(growable: false);
  }

  /// Mở ảnh/video bằng trình xem của hệ thống (dùng cho video).
  Future<bool> openMedia(MediaItem item) async {
    final bool? opened = await _methods.invokeMethod<bool>(
      'openMedia',
      <String, Object?>{
        'uri': item.uri,
        'path': item.path,
        'isVideo': item.isVideo,
      },
    );
    return opened ?? false;
  }

  /// Luồng sự kiện từ phía gốc: quét được QR, khả năng máy thay đổi, lỗi.
  Stream<CameraEvent> get events {
    return _events.receiveBroadcastStream().map((Object? raw) {
      return CameraEvent.fromMap(_asMap(raw));
    });
  }

  static Map<Object?, Object?> _asMap(Object? raw) {
    if (raw is Map) {
      return raw.cast<Object?, Object?>();
    }
    return const <Object?, Object?>{};
  }
}

/// Một mức độ phân giải video mà máy thật sự hỗ trợ.
class VideoQuality {
  const VideoQuality({
    required this.key,
    required this.label,
    required this.width,
    required this.height,
  });

  factory VideoQuality.fromMap(Map<Object?, Object?> map) {
    final int width = _asInt(map['width']);
    final int height = _asInt(map['height']);
    final String key = _asString(map['key']);
    String label = _asString(map['label']);
    if (label.isEmpty) {
      label = height > 0 ? '${height}p' : key;
    }
    return VideoQuality(
      key: key,
      label: label,
      width: width,
      height: height,
    );
  }

  final String key;
  final String label;
  final int width;
  final int height;

  /// Kích thước thật dạng `1920×1080`; rỗng nếu phía gốc không báo kích thước.
  String get sizeLabel =>
      width > 0 && height > 0 ? '$width×$height' : '';

  @override
  bool operator ==(Object other) =>
      other is VideoQuality && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

/// Khả năng thật của máy ảnh trên thiết bị đang chạy.
class CameraCapabilities {
  const CameraCapabilities({
    this.hasFrontCamera = false,
    this.hasBackCamera = false,
    this.hasFlash = false,
    this.supportedVideoQualities = const <VideoQuality>[],
    this.supportedHdrModes = const <String>['sdr'],
    this.supportsNight = false,
    this.supportsPortrait = false,
    this.supportsQr = false,
  });

  factory CameraCapabilities.fromMap(Map<Object?, Object?> map) {
    final List<VideoQuality> qualities = <VideoQuality>[];
    final Object? rawQualities = map['supportedVideoQualities'];
    if (rawQualities is List) {
      for (final Object? item in rawQualities) {
        if (item is Map) {
          final VideoQuality quality =
              VideoQuality.fromMap(item.cast<Object?, Object?>());
          if (quality.key.isNotEmpty) {
            qualities.add(quality);
          }
        }
      }
    }

    final List<String> hdrModes = <String>[];
    final Object? rawHdr = map['supportedHdrModes'];
    if (rawHdr is List) {
      for (final Object? item in rawHdr) {
        final String mode = _asString(item).toLowerCase();
        if (mode.isNotEmpty && !hdrModes.contains(mode)) {
          hdrModes.add(mode);
        }
      }
    }
    if (hdrModes.isEmpty) {
      hdrModes.add('sdr');
    }

    return CameraCapabilities(
      hasFrontCamera: _asBool(map['hasFrontCamera']),
      hasBackCamera: _asBool(map['hasBackCamera']),
      hasFlash: _asBool(map['hasFlash']),
      supportedVideoQualities: List<VideoQuality>.unmodifiable(qualities),
      supportedHdrModes: List<String>.unmodifiable(hdrModes),
      supportsNight: _asBool(map['supportsNight']),
      supportsPortrait: _asBool(map['supportsPortrait']),
      supportsQr: _asBool(map['supportsQr']),
    );
  }

  final bool hasFrontCamera;
  final bool hasBackCamera;
  final bool hasFlash;
  final List<VideoQuality> supportedVideoQualities;
  final List<String> supportedHdrModes;
  final bool supportsNight;
  final bool supportsPortrait;
  final bool supportsQr;

  /// Có đủ hai ống kính để đổi qua lại hay không.
  bool get canSwitchLens => hasFrontCamera && hasBackCamera;

  bool supportsMode(String mode) {
    switch (mode) {
      case 'night':
        return supportsNight;
      case 'portrait':
        return supportsPortrait;
      case 'qr':
        return supportsQr;
      case 'photo':
      case 'video':
        return hasBackCamera || hasFrontCamera;
      default:
        return false;
    }
  }
}

/// Một ảnh hoặc video trong thư viện của app.
class MediaItem {
  const MediaItem({
    required this.path,
    required this.uri,
    required this.isVideo,
    required this.name,
  });

  factory MediaItem.fromMap(Map<Object?, Object?> map) {
    final String path = _asString(map['path']);
    String name = _asString(map['name']);
    if (name.isEmpty && path.isNotEmpty) {
      name = path.split('/').last;
    }
    return MediaItem(
      path: path,
      uri: _asString(map['uri']),
      isVideo: _asBool(map['isVideo']),
      name: name,
    );
  }

  final String path;
  final String uri;
  final bool isVideo;
  final String name;

  @override
  bool operator ==(Object other) =>
      other is MediaItem &&
      other.path == path &&
      other.uri == uri &&
      other.isVideo == isVideo;

  @override
  int get hashCode => Object.hash(path, uri, isVideo);
}

/// Sự kiện phía gốc gửi lên: `qr`, `capabilities` hoặc `error`.
class CameraEvent {
  const CameraEvent({
    required this.type,
    this.qrValue,
    this.capabilities,
    this.message,
  });

  factory CameraEvent.fromMap(Map<Object?, Object?> map) {
    final String type = _asString(map['type']);
    CameraCapabilities? capabilities;
    final Object? rawCaps = map['capabilities'];
    if (rawCaps is Map) {
      capabilities =
          CameraCapabilities.fromMap(rawCaps.cast<Object?, Object?>());
    }
    return CameraEvent(
      type: type,
      qrValue: type == 'qr' ? _asString(map['value']) : null,
      capabilities: capabilities,
      message: type == 'error' ? _asString(map['message']) : null,
    );
  }

  final String type;
  final String? qrValue;
  final CameraCapabilities? capabilities;
  final String? message;

  bool get isQr => type == 'qr' && (qrValue?.isNotEmpty ?? false);
  bool get isCapabilities => type == 'capabilities' && capabilities != null;
  bool get isError => type == 'error';
}

bool _asBool(Object? value) => value == true;

int _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value) ?? 0;
  }
  return 0;
}

String _asString(Object? value) => value is String ? value : '';
