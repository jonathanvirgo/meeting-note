# Meeting Note AI (Flutter + tinyasr + BYOK LLM)

Ứng dụng di động (iOS & Android) hỗ trợ **ghi âm cuộc họp trực tiếp ngay cả khi tắt màn hình**, chuyển giọng nói tiếng Việt thành văn bản **100% offline trên thiết bị** bằng [`dkaraush/tinyasr`](https://github.com/dkaraush/tinyasr) (~39 MB), **phân tách người nói offline** bằng [`sherpa_onnx`](https://pub.dev/packages/sherpa_onnx) (~31 MB, chạm để đổi tên người nói), và **tóm tắt + chat hỏi đáp AI với cuộc họp** bằng LLM API (Gemini / OpenAI-compatible, BYOK).

> **Tài liệu kỹ thuật đầy đủ (kiến trúc, sơ đồ luồng, C ABI, schema SQLite, bảo mật, build & roadmap):** xem [docs/PROJECT_DOCUMENTATION.md](docs/PROJECT_DOCUMENTATION.md).

## Cấu trúc dự án

```text
speech-text/
├── native/
│   ├── tinyasr/              # Mã nguồn Rust từ dkaraush/tinyasr (sparse checkout, không tải 2GB models)
│   └── tinyasr_ffi/          # Wrapper C ABI (cdylib + staticlib) cho Flutter dart:ffi + CLI test
├── packages/
│   └── tinyasr_flutter/      # Flutter FFI plugin (dart:ffi + Isolate worker, Android/iOS/Linux)
├── app/                      # Ứng dụng Flutter (iOS + Android)
│   ├── android/...           # ForegroundService ghi âm nền WAV 16 kHz/60s + PARTIAL_WAKE_LOCK
│   ├── ios/Runner/...        # AVAudioSession + AVAudioEngine ghi âm nền + xử lý cuộc gọi đến
│   └── lib/                  # UI Material 3, SQLite, Model Downloader, BYOK LLM Summarizer
├── scripts/
│   ├── download_models.sh    # Tải & giải nén vi.tzf, silero_vad.onnx, tinypar.tpar (~39 MB)
│   ├── build_linux.sh        # Build libtinyasr_ffi.so + tinyasr_test để kiểm thử trên Linux
│   ├── build_android.sh      # Build libtinyasr_ffi.so (arm64-v8a, armeabi-v7a, x86_64) qua cargo-ndk
│   └── build_ios.sh          # Build TinyAsrFfi.xcframework trên macOS (Xcode)
└── models/                   # Chứa model đã tải (gitignored)
```

## 1. Kiểm thử nhanh lõi `tinyasr` tiếng Việt trên Linux

```bash
./scripts/download_models.sh
./scripts/build_linux.sh

./native/tinyasr_ffi/target/release/tinyasr_test \
  ./models \
  ./models/sample_vi.wav \
  vi \
  "Cuộc họp triển khai Flutter"
```

## 2. Build file `.apk` tự động qua GitHub Actions (Không cần cài Flutter/Android NDK)

1. Push toàn bộ dự án lên GitHub repository của bạn (public hoặc private).
2. Vào tab **Actions → Build Android APK** (tự động chạy khi push nhánh `main`/`master`, hoặc bấm **Run workflow** thủ công).
3. Khi chạy xong (~5–8 phút lần đầu), mở mục **Artifacts → `meeting-note-ai-apks`** để tải `app-arm64-v8a-release.apk` cài trực tiếp lên điện thoại Android!
   * Nếu muốn tạo bản phát hành chính thức: `git tag v0.2.0 && git push origin v0.2.0` → APK tự động được đính kèm vào **GitHub Releases**.

## 3. Chạy local trên máy cá nhân (nếu đã cài Flutter SDK)

Do khung dự án được khởi tạo trên máy chưa cài Flutter SDK, sau khi cài Flutter SDK hãy tạo phần Gradle / Xcode project runner rồi giữ lại các file native đã viết sẵn:

```bash
# Lưu trạng thái hiện tại trước (nếu chưa commit)
git add . && git commit -m "Initial scaffold"

# Sinh bộ Gradle / Xcode runner tiêu chuẩn của Flutter
cd app
flutter create --platforms=android,ios --org com.speechtext .

# Khôi phục các file cấu hình ghi âm nền nếu flutter create ghi đè
git checkout -- \
  app/android/app/src/main/AndroidManifest.xml \
  app/android/app/src/main/kotlin/com/speechtext/app/MainActivity.kt \
  app/ios/Runner/Info.plist \
  app/ios/Runner/AppDelegate.swift

flutter pub get
```

> **Trên Xcode (iOS)**: Mở `app/ios/Runner.xcworkspace`, thêm `MeetingAudioRecorder.swift` vào target `Runner` và kiểm tra **Signing & Capabilities → Background Modes → Audio, AirPlay, and Picture in Picture**.

## 3. Build thư viện native `tinyasr_ffi` cho Mobile

### Android (trên Linux / macOS / Windows)

```bash
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
cargo install cargo-ndk
export ANDROID_NDK_HOME="$HOME/Android/Sdk/ndk/<version>"

./scripts/build_android.sh
```

Thư viện `.so` sẽ được xuất tự động vào `packages/tinyasr_flutter/android/src/main/jniLibs/`.

### iOS (chạy trên macOS có Xcode)

```bash
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
./scripts/build_ios.sh
```

Framework sẽ được xuất vào `packages/tinyasr_flutter/ios/Frameworks/TinyAsrFfi.xcframework`.

## 4. Chạy ứng dụng

```bash
cd app
flutter run
```

Lần đầu mở app:
1. Nhấn **Tải ngay** ở banner để tải bộ model tiếng Việt offline (~39 MB).
2. Vào biểu tượng **Cài đặt** (góc trên phải) để nhập **Gemini API Key** hoặc **OpenAI-compatible API Key** (lưu mã hóa cục bộ bằng `flutter_secure_storage`).
3. Nhấn **Ghi âm cuộc họp**, nhập tiêu đề / tên người tham gia (tự động đưa vào `tinyasr` Context Biasing), bật ghi âm và có thể **tắt màn hình điện thoại** trong suốt cuộc họp.
