import 'package:flutter/material.dart';

import 'screens/camera_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CameraApp());
}

/// Ứng dụng máy ảnh thử nghiệm "Camera Testing" (gói `com.dart.camera.testing`).
///
/// Toàn bộ phần giao diện viết bằng Dart/Flutter; phần máy ảnh gốc do
/// Kotlin (Android) và Swift (iOS) đảm nhiệm qua các kênh nền tảng
/// khai báo trong `lib/camera/camera_bridge.dart`.
class CameraApp extends StatelessWidget {
  const CameraApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Camera Testing',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: true,
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: Colors.white,
          surface: Color(0xFF101010),
        ),
      ),
      home: const CameraScreen(),
    );
  }
}
