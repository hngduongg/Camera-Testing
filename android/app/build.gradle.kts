plugins {
    id("com.android.application")
    id("kotlin-android")
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.dart.camera.testing"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.dart.camera.testing"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

    }

    // Preview/development xuất APK theo từng ABI Flutter hỗ trợ thật
    // (armeabi-v7a, arm64-v8a, x86_64) kèm universal. Flutter không có
    // engine Android x86 32-bit, nên không tạo APK x86 giả thiếu engine.
    splits {
        abi {
            isEnable = true
            reset()
            include("armeabi-v7a", "arm64-v8a", "x86_64")
            isUniversalApk = true
        }
    }

    signingConfigs {
        create("testing") {
            // Chỉ đọc từ biến môi trường của dịch vụ build. Không ghi
            // keystore, alias hay mật khẩu vào kho mã nguồn.
            val keystorePath = System.getenv("CAMERA_TESTING_ANDROID_KEYSTORE_PATH")
            if (!keystorePath.isNullOrBlank()) {
                storeFile = file(keystorePath)
            }
            storePassword = System.getenv("CAMERA_TESTING_ANDROID_KEYSTORE_PASSWORD")
            keyAlias = System.getenv("CAMERA_TESTING_ANDROID_KEY_ALIAS")
            keyPassword = System.getenv("CAMERA_TESTING_ANDROID_KEY_PASSWORD")
        }
    }

    buildTypes {
        release {
            // Preview ký bằng khoá test riêng qua CAMERA_TESTING_*.
            // Workflow preview kiểm tra và dừng nếu thiếu secret. Thiếu
            // hẳn ở local thì dùng debug để build thử; có một phần biến
            // thì lỗi rõ, không âm thầm đổi khoá.
            val testingSigningValues = listOf(
                System.getenv("CAMERA_TESTING_ANDROID_KEYSTORE_PATH"),
                System.getenv("CAMERA_TESTING_ANDROID_KEYSTORE_PASSWORD"),
                System.getenv("CAMERA_TESTING_ANDROID_KEY_ALIAS"),
                System.getenv("CAMERA_TESTING_ANDROID_KEY_PASSWORD"),
            )
            signingConfig = when {
                testingSigningValues.all { !it.isNullOrBlank() } ->
                    signingConfigs.getByName("testing")
                testingSigningValues.all { it.isNullOrBlank() } ->
                    signingConfigs.getByName("debug")
                else -> throw GradleException(
                    "Thiếu một phần biến ký test CAMERA_TESTING_ANDROID_*; " +
                        "hãy nhập đủ keystore path/password/alias/key password.",
                )
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.activity:activity-ktx:1.9.3")
    implementation("androidx.exifinterface:exifinterface:1.3.7")

    val cameraXVersion = "1.4.2"
    implementation("androidx.camera:camera-core:$cameraXVersion")
    implementation("androidx.camera:camera-camera2:$cameraXVersion")
    implementation("androidx.camera:camera-lifecycle:$cameraXVersion")
    implementation("androidx.camera:camera-view:$cameraXVersion")
    implementation("androidx.camera:camera-video:$cameraXVersion")
    implementation("androidx.camera:camera-extensions:$cameraXVersion")

    // Quét QR thật bằng mô hình đóng gói trong ứng dụng.
    implementation("com.google.mlkit:barcode-scanning:17.3.0")
}
