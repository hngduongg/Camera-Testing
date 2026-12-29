# R8/ProGuard cho bản preview Camera Testing (com.dart.camera.testing).
# Giữ điểm vào Android và toàn bộ cầu nối Flutter vì embedding gọi qua
# AndroidManifest/mã gốc/phản chiếu; phần còn lại để R8 thu nhỏ thật.
-keep class com.dart.camera.testing.MainActivity { *; }
-keep class com.dart.camera.testing.CameraPlugin { *; }
-keep class com.dart.camera.testing.CameraEngine { *; }
-keep class com.dart.camera.testing.CameraPreviewView { *; }
-keep class com.dart.camera.testing.CameraPreviewViewFactory { *; }
-keep class com.dart.camera.testing.MediaService { *; }

-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**

# Kotlin metadata/coroutines được thư viện AndroidX và ML Kit đọc khi chạy.
-keep class kotlin.Metadata { *; }
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod
-dontwarn kotlinx.coroutines.**

# CameraX và ML Kit có consumer rules riêng; giữ các bề mặt công khai
# được đăng ký qua manifest, ServiceLoader và mã gốc của thư viện.
-keep class androidx.camera.** { *; }
-keep interface androidx.camera.** { *; }
-dontwarn androidx.camera.**
-keep class com.google.mlkit.** { *; }
-keep interface com.google.mlkit.** { *; }
-dontwarn com.google.mlkit.**
-keep class com.google.android.gms.internal.mlkit_** { *; }
-dontwarn com.google.android.gms.internal.mlkit_**

# AndroidX Core/FileProvider và Activity Result.
-keep class androidx.core.content.FileProvider { *; }
-keep class androidx.activity.result.** { *; }
-dontwarn androidx.activity.result.**
