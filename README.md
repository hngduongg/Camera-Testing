# Camera-Testing

Ứng dụng máy ảnh thử nghiệm tên hiển thị **Camera Testing**, gói
`com.dart.camera.testing`, cài song song với Camera chính
`com.dart.camera`, viết bằng
**Dart × Flutter** cho phần giao diện, **Kotlin** cho phần máy ảnh gốc trên
Android và **Swift** cho phần máy ảnh gốc trên iOS. Giao diện kính lỏng
(liquid glass) hiệu ứng nước: panel kính bo cong làm mờ thật, bong bóng
kính trượt bằng lò xo trên thanh chế độ, kéo ngang theo ngón tay thả ra
hút vào mục gần nhất, nút kính phình nhẹ khi ấn.

> Phiên bản hiện tại: **0.1.0-testing+1** (versionName
> `0.1.0-testing`, versionCode `1`). Đây là bản test clone từ Camera,
> chỉ có hai môi trường build **preview** và **development**; không có
> production workflow, AAB production hay khoá production trong project
> này. Máy phát triển hiện **chưa có Flutter SDK trong PATH**, nên chưa
> chạy `flutter analyze`, chưa build APK/IPA và chưa chạy thử trên máy
> thật. Tài liệu này không tuyên bố ứng dụng đã build hoặc đã chạy thật.

## Tính năng

- Chế độ chụp: **Ban đêm / Chân dung / Ảnh / Video / Quét QR** trên thanh
  chế độ kính lỏng ở đáy màn hình.
- Đèn flash: tắt / tự động / bật / sáng liên tục (torch).
- Hẹn giờ chụp 0 / 3 / 10 giây, có đếm ngược trên màn hình, bấm lại nút
  chụp để huỷ.
- Phóng to 1x / 1.5x / 2x / 3x (ánh xạ sang thang phóng to tuyến tính
  0..1 của ống kính đang dùng).
- Chạm vào khung hình để lấy nét, có vòng lấy nét tại điểm chạm.
- Lưới căn khung chia ba, bật/tắt được.
- Độ phân giải video chọn trong bảng cài đặt, **chỉ liệt kê các mức máy
  thật sự hỗ trợ**, kèm kích thước thật (ví dụ `1080p · 1920×1080`).
- HDR chọn trong bảng cài đặt, **chỉ liệt kê các chế độ máy hỗ trợ**
  (`sdr` / `hdr` / `hdr10`).
- Định dạng ảnh: JPG / PNG / WEBP. Định dạng video: MP4.
- Thư viện trong app: nút ảnh thu nhỏ, dải thư viện cuộn ngang, xem ảnh
  toàn màn hình (phóng to hai ngón tay), video mở bằng trình phát của
  hệ thống.
- Quét QR: khung ngắm bốn góc, thẻ kết quả hiện nội dung và sao chép được.
- Đổi camera trước/sau, nút chụp kính lớn (đỏ khi quay video, hiện thời
  gian quay), trạng thái chưa cấp quyền có nút xin quyền, lỗi từ phần gốc
  hiện thông báo tiếng Việt.

## Không tính năng giả, không nhãn giả

Mọi tính năng đều kiểm tra khả năng thật của máy do phần gốc báo lên
(`getCapabilities`):

- Máy không hỗ trợ Ban đêm / Chân dung / Quét QR thì mục đó trên thanh
  chế độ hiện mờ; chạm vào sẽ báo rõ máy không hỗ trợ, không chụp giả.
- Máy không có đèn flash thì nút flash hiện mờ và báo rõ khi chạm.
- Máy chỉ có một ống kính thì nút đổi camera hiện mờ và báo rõ thiếu
  camera trước hay camera sau.
- Độ phân giải video và HDR chỉ hiện đúng danh sách máy hỗ trợ; máy
  không hỗ trợ HDR thì ghi rõ chỉ có chế độ thường (SDR), không hiện
  lựa chọn HDR giả.
- Nhãn phóng to 1x–3x là các mốc trên thang tuyến tính của ống kính,
  không tuyên bố hệ số quang học mà ống kính không có.

## Kiến trúc

```
lib/
  main.dart                    Điểm vào ứng dụng, chủ đề tối
  camera/
    camera_bridge.dart         Cầu nối kênh nền tảng + mô hình dữ liệu
  widgets/
    liquid_glass.dart          Panel kính, nút kính, thanh chế độ kính lỏng
  screens/
    camera_screen.dart         Màn hình máy ảnh chính
test/
  widget_test.dart             Kiểm thử giao diện kính lỏng (không cần máy thật)
android/                       Phần gốc Kotlin/CameraX (Android)
  app/src/main/kotlin/com/dart/camera/
    MainActivity.kt            Điểm vào Android, xin quyền hệ thống
    CameraPlugin.kt            Kênh nền tảng Dart <-> Kotlin
    CameraEngine.kt            CameraX: xem trước/chụp/quay/QR/HDR
    CameraPreviewView.kt       PlatformView xem trước CameraX
    MediaService.kt            MediaStore: lưu/đọc/mở ảnh và video
ios/                           Phần gốc Swift (iOS)
```

Phần Dart **không dùng plugin máy ảnh bên ngoài**: chỉ dùng Flutter SDK.
Toàn bộ việc chụp/quay/quét do phần gốc Kotlin/Swift làm, Dart điều khiển
qua hợp đồng kênh nền tảng sau:

| Kênh | Tên |
| --- | --- |
| MethodChannel | `com.dart.camera.testing/camera` |
| EventChannel | `com.dart.camera.testing/camera/events` |
| PlatformView xem trước | `com.dart.camera.testing/preview` |

Các phương thức chính: `getCapabilities`, `requestPermissions`,
`setLensFacing`, `setMode`, `setFlashMode`, `setZoom`, `setVideoQuality`,
`setHdrMode`, `focusAt`, `takePhoto`, `startRecording`, `stopRecording`,
`getRecentMedia`, `openMedia`. Sự kiện gửi lên Dart: `qr` (nội dung mã
quét được), `capabilities` (khả năng máy thay đổi), `error` (lỗi).
Dữ liệu nhận từ phần gốc được phân tích phòng thủ: thiếu trường hoặc sai
kiểu thì rơi về mặc định an toàn thay vì làm sập ứng dụng.

Giao diện kính lỏng dùng `BackdropFilter` với `ImageFilter.blur` thật,
nền bán trong, viền sáng, vệt highlight ở mép trên và bóng đổ mềm.
Bong bóng chế độ trượt bằng lò xo (độ cứng khoảng 260, giảm chấn khoảng
21), kéo giãn ngang khoảng 1.16 khi bắt đầu trượt, phình 1.07 khi kéo
và 1.09 khi ấn, kéo ngang theo ngón tay rồi thả hút vào mục gần nhất;
kéo tới mục máy không hỗ trợ thì bong bóng hút về chỗ cũ và báo lý do.

## Cách build

Cần cài Flutter SDK (Dart `>=3.4.0 <4.0.0`) trước. Sau khi cài:

```sh
flutter pub get
flutter analyze
flutter test
```

### Android preview/development và ABI

Preview là bản release ký khoá test riêng, bật
`isMinifyEnabled = true` (R8), `isShrinkResources = true`, kèm
`proguard-android-optimize.txt` và `android/app/proguard-rules.pro`.
Development là bản debug, không minify/R8.

```sh
# Preview
flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64,android-x64
flutter build apk --release --target-platform android-arm,android-arm64,android-x64

# Development
flutter build apk --debug --split-per-abi --target-platform android-arm,android-arm64,android-x64
flutter build apk --debug --target-platform android-arm,android-arm64,android-x64
```

Artifact Android gồm APK `armeabi-v7a`, `arm64-v8a`, `x86_64` và
universal. Hoàng yêu cầu đủ 4 chip gồm cả `x86`, nhưng Flutter hiện
không có engine Android x86 32-bit; tạo APK x86 bằng cách ép Gradle
splits sẽ thiếu `libflutter.so` và mở lên là sập, nên project **không
giả APK x86**. Đây là giới hạn thật của Flutter, không phải file bị bỏ
sót. Artifact không gồm `mapping.txt`.

### iOS preview/development

Cần máy **macOS** có cài **Xcode**. Preview chỉ tạo IPA ad-hoc khi có
chứng chỉ/profile test thật cho bundle `com.dart.camera.testing`;
thiếu credential thì workflow dừng rõ, không giả IPA. Development là
`Runner.app` simulator debug không ký, đóng gói thành
`Camera-Testing-development-simulator.zip`, không gọi là IPA.

## Workflow build 5 dịch vụ × 2 môi trường

Tất cả workflow chỉ chạy tay, không tự build khi push. Chỉ có
**preview** và **development**; không có production ở bất kỳ dịch vụ
nào trong Camera-Testing. Version giữ nguyên `0.1.0-testing+1` trong
`pubspec.yaml`; workflow không tự tăng version.

| Dịch vụ | Preview | Development | Cách chạy tay / artifact |
| --- | --- | --- | --- |
| GitHub Actions | `.github/workflows/preview.yml` | `.github/workflows/development.yml` | Actions → chọn workflow → Run workflow. Android build xong tự đăng prerelease vào GitHub Releases của `hngduongg/Camera-Testing` (xem mục dưới). |
| Codemagic | workflow `preview` trong `codemagic.yaml` | workflow `development` | Start new build → chọn đúng workflow. Không khai báo `triggering`. Máy `mac_mini_m2`. Artifact chỉ ở Codemagic. |
| Appcircle | `appcircle/android-preview.yml`, `appcircle/ios-preview.yml` | `appcircle/android-development.yml`, `appcircle/ios-development.yml` | Upload từng YAML vào đúng Build profile Android/iOS preview hoặc development của Camera-Testing, tắt auto trigger, rồi bấm Start Build. Appcircle không tự đọc file trong repo. Artifact chỉ ở Appcircle. |
| CircleCI | workflow `preview` trong `.circleci/config.yml` | workflow `development` | Tài khoản đăng nhập email, tổ chức **The First Collection**, để dành dùng từ tốn. Trigger Pipeline, đặt parameter `environment` là `preview` hoặc `development`; mặc định `none` nên push không build. Artifact chỉ ở CircleCI. |
| Expo Workflows | `.eas/workflows/preview.yml` | `.eas/workflows/development.yml` | Chạy tay trên Expo hoặc `eas workflow:run`. Android dùng `builder: gradle`, iOS dùng `builder: xcode`; `auto_increment: false`. Cần tạo/liên kết project trên expo.dev trước. Artifact chỉ ở Expo. |

Codemagic, Appcircle, CircleCI và Expo **không** tự đăng GitHub Release
và không dùng token GitHub bịa trong repo; chúng chỉ xuất artifact của
chính dịch vụ đó.

### GitHub Releases cho preview/development

GitHub Actions preview và development có `permissions: contents: write`.
Sau khi job Android thành công, job release đăng **prerelease** vào mục
Releases của repo `hngduongg/Camera-Testing`:

- Preview: tag `v0.1.0-testing+1-preview`, đính
  `Camera-Testing-preview-armeabi-v7a.apk`,
  `Camera-Testing-preview-arm64-v8a.apk`,
  `Camera-Testing-preview-x86_64.apk`,
  `Camera-Testing-preview-universal.apk`.
- Development: tag `v0.1.0-testing+1-development`, đính bốn APK
  development tương ứng theo ABI và universal.
- Tag được suy ra từ `version` trong `pubspec.yaml`, nên version sau sẽ
  thành `v<version>-preview` hoặc `v<version>-development`.
- Nếu job iOS tạo được file thật thì đính thêm đúng tên:
  `Camera-Testing-preview.ipa` cho preview hoặc
  `Camera-Testing-development-simulator.zip` cho development. Thiếu
  credential iOS preview thì không có IPA giả; Android vẫn đăng
  prerelease với APK đã build thật.
- Không đính `mapping.txt`. Chạy lại cùng version/môi trường sẽ cập nhật
  file trong prerelease cùng tag bằng `--clobber`, không tạo tag trùng.

### Secret/credential test Hoàng tự nhập trên từng dịch vụ

Không có giá trị khoá, project ID, team ID, alias hay mật khẩu thật trong
repo. Các tên dưới đây là chỗ Hoàng tự nhập trên dịch vụ:

- **GitHub Actions / CircleCI / Appcircle Android preview:**
  `CAMERA_TESTING_ANDROID_KEYSTORE_BASE64`,
  `CAMERA_TESTING_ANDROID_KEYSTORE_PASSWORD`,
  `CAMERA_TESTING_ANDROID_KEY_ALIAS`,
  `CAMERA_TESTING_ANDROID_KEY_PASSWORD`. CircleCI đặt trong context
  `camera-testing-preview`; Appcircle đặt trong Environment Variables
  của profile Android preview. Thiếu secret thì preview dừng, không ký
  debug thay thế.
- **GitHub Actions / CircleCI iOS preview:**
  `CAMERA_TESTING_IOS_TEAM_ID`,
  `CAMERA_TESTING_IOS_PREVIEW_CERTIFICATE_BASE64`,
  `CAMERA_TESTING_IOS_PREVIEW_CERTIFICATE_PASSWORD`,
  `CAMERA_TESTING_IOS_PREVIEW_PROVISIONING_PROFILE_BASE64`,
  `CAMERA_TESTING_IOS_PREVIEW_PROVISIONING_PROFILE_NAME`. CircleCI đặt
  trong context `camera-testing-preview`.
- **Codemagic:** tạo Android keystore reference
  `camera_testing_keystore`; nhập iOS signing identity ad-hoc cho bundle
  `com.dart.camera.testing`.
- **Appcircle:** ngoài bốn biến Android preview ở trên, nhập chứng
  chỉ/profile iOS test vào Signing Identities của profile iOS preview và
  biến `CAMERA_TESTING_IOS_TEAM_ID` trong Environment Variables.
- **Expo:** tạo/liên kết project trên expo.dev, nhập Android keystore
  test và iOS distribution certificate/provisioning profile cho
  `com.dart.camera.testing` trong Credentials. Preview Android dùng
  `credentials: remote`; development Android debug và development iOS
  simulator không cần credential.

Trạng thái hiện tại: Camera-Testing mới clone và sửa ở local, **chưa
push lên `hngduongg/Camera-Testing`, chưa trigger build cloud, chưa tốn
credit/quota và chưa build thật** trên bất kỳ dịch vụ nào.

## Giới hạn đã biết

- Máy phát triển hiện tại chưa có Flutter SDK trong PATH: chưa
  `flutter analyze`, chưa `flutter test`, chưa build, chưa chạy máy
  thật. Cấu hình shrink/ProGuard/R8 đã bật trong Gradle release nhưng
  chưa được chứng minh bằng một lần build release thật.
- Flutter không hỗ trợ APK Android x86 32-bit thật như đã nêu ở mục ABI;
  artifact Android thật gồm ba ABI Flutter hỗ trợ kèm universal.
- `ios/Runner/GeneratedPluginRegistrant.h/.m` là khung đăng ký plugin do
  Flutter sinh/bắt buộc cho iOS; giữ nguyên để không phá build iOS.
  `ios/Flutter/Generated.xcconfig` cũng là tệp Flutter sinh lại khi build.
- Khoá ký test do Hoàng tự tạo, tự giữ và tự nhập qua secret/credential
  của dịch vụ, không nằm trong kho mã nguồn. Build release local thiếu
  hẳn biến `CAMERA_TESTING_ANDROID_*` sẽ ký debug để thử local; workflow
  preview trên dịch vụ build thì bắt buộc đủ secret khoá test.
- Chất lượng Ban đêm/Chân dung/HDR phụ thuộc phần gốc và phần cứng từng
  máy; máy không hỗ trợ thì ứng dụng báo rõ thay vì giả lập.
- Video phát bằng trình phát của hệ thống, chưa có trình phát nhúng
  trong ứng dụng.
