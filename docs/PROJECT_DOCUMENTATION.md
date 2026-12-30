# Tài liệu kỹ thuật đầy đủ — Meeting Note AI

**Phiên bản tài liệu:** 0.2.0  
**Nền tảng:** iOS & Android (Flutter + Rust FFI + Native Background Services)  
**Trạng thái:** Khung ứng dụng hoàn chỉnh + Lõi Rust/FFI đã biên dịch & kiểm thử thực tế (Việt – Anh)

---

## 1. Tổng quan dự án

### 1.1. Mục tiêu & Bài toán
**Meeting Note AI** là ứng dụng di động dành cho **cuộc họp trực tiếp (in-person)**: người dùng đặt điện thoại lên bàn, bật ghi âm và có thể **tắt màn hình trong suốt 1–3 tiếng họp** mà không bị hệ điều hành ngắt micro hay mất dữ liệu. Sau cuộc họp, ứng dụng:
1. Chuyển giọng nói thành văn bản **100% offline ngay trên điện thoại** (hỗ trợ tiếng Việt và đa ngôn ngữ: Anh, Trung, Nhật, Hàn, Pháp, Đức).
2. **Phân tách người nói offline** (`Người nói 1`, `Người nói 2`...) và cho phép chạm để đổi sang tên thật.
3. Dùng **LLM API theo mô hình BYOK** (*Bring Your Own Key* — Gemini hoặc OpenAI-compatible) để lập **Biên bản tóm tắt cuộc họp** có cấu trúc và **Chat hỏi đáp** trực tiếp trên nội dung cuộc họp.

### 1.2. Các công nghệ nguồn mở cốt lõi & Giấy phép

| Thành phần | Công nghệ / Dự án | Giấy phép | Vai trò trong dự án |
| :--- | :--- | :--- | :--- |
| Giao diện & App | Flutter (Dart 3, Material 3, Riverpod) | BSD-3-Clause | Ứng dụng đa nền tảng iOS & Android |
| Speech-to-Text & LID | [`dkaraush/tinyasr`](https://github.com/dkaraush/tinyasr) (Zipformer INT4 + Silero VAD + `tinypar` + `tinylid`) | Apache-2.0 (cả code & models) | Nhận dạng giọng nói & nhận diện 78 ngôn ngữ siêu nhẹ (~35–39 MB/model, RAM ~120 MB) |
| Phân tách người nói | [`sherpa_onnx`](https://pub.dev/packages/sherpa_onnx) (Pyannote 3.0 + 3D-Speaker ERes2Net) | Apache-2.0 | Tách khoảng thời gian phát biểu theo từng người nói offline (~31 MB) |
| Lưu trữ cục bộ | SQLite (`sqflite`) + `flutter_secure_storage` | BSD / MIT | Lưu cuộc họp, bản ghi, lịch sử chat; mã hóa API Key trong Keychain/Keystore |
| Tóm tắt & Hỏi đáp | Gemini API / OpenAI-compatible API | BYOK | Tóm tắt biên bản, hỏi đáp trích dẫn mốc thời gian, dự phòng Gemini Audio |

---

## 2. Kiến trúc hệ thống

### 2.1. Sơ đồ kiến trúc 4 lớp

```mermaid
flowchart TD
    subgraph UI["1. Lớp Giao diện & Trạng thái (Flutter + Riverpod)"]
        Home["HomeScreen\n(Danh sách họp & tải model)"]
        Rec["RecordingScreen\n(Ghi âm, chọn ngôn ngữ, Bookmark, Context)"]
        Detail["MeetingDetailScreen\n(3 Tab: Tóm tắt | Bản ghi + Người nói | Hỏi đáp AI)"]
        Settings["SettingsScreen\n(Quản lý gói ngôn ngữ, Diarization, BYOK API)"]
    end

    subgraph Native["2. Lớp Ghi âm nền Native (Tắt màn hình bền bỉ)"]
        AndroidSvc["Android: MeetingRecordingService.kt\n(ForegroundService + microphone + PARTIAL_WAKE_LOCK)"]
        IosRec["iOS: MeetingAudioRecorder.swift\n(AVAudioSession + AVAudioEngine + Interruption Handling)"]
        WavChunks["File Audio cuốn chiếu\nchunk_0000.wav, chunk_0001.wav (16 kHz mono PCM16, 60s/file)"]
    end

    subgraph OnDeviceAI["3. Lớp AI Offline trên thiết bị (Background Isolates)"]
        TinyAsrFFI["tinyasr_flutter (dart:ffi -> libtinyasr_ffi)\n• tinyasr: STT full-context (~2-3 MiB RAM audio)\n• tinylid: Nhận diện ngôn ngữ theo lượt\n• Context Biasing (tên người họp, thuật ngữ)"]
        Sherpa["DiarizationService (sherpa_onnx)\n• Pyannote Segmentation 3.0\n• 3D-Speaker Embedding + Fast Clustering"]
        Align["alignWordsToSpeakers()\nGhép timestamp từ <-> khoảng người nói -> TranscriptTurn"]
    end

    subgraph StorageCloud["4. Lưu trữ cục bộ & Cloud LLM (BYOK)"]
        DB["SQLite v3 (meetings.db)\n• meetings\n• meeting_chat_messages"]
        SecStore["Secure Storage\n(Keystore / Keychain)"]
        LLM["LlmSummarizerService\n• Gemini API (Summary, Chat, Audio fallback)\n• OpenAI-compatible (OpenAI, OpenRouter, Ollama...)"]
    end

    Rec --> AndroidSvc
    Rec --> IosRec
    AndroidSvc --> WavChunks
    IosRec --> WavChunks

    WavChunks --> TinyAsrFFI
    WavChunks --> Sherpa
    TinyAsrFFI --> Align
    Sherpa --> Align

    Align --> DB
    Detail --> DB
    Home --> DB
    Settings --> SecStore

    DB --> LLM
    SecStore --> LLM
    LLM --> DB
```

### 2.2. Luồng xử lý End-to-End một cuộc họp

```mermaid
sequenceDiagram
    actor User as Người dùng
    participant UI as Flutter UI
    participant Native as Native Recorder (iOS/Android)
    participant Diar as sherpa_onnx (Isolate)
    participant ASR as tinyasr + tinylid (Isolate)
    participant DB as SQLite
    participant LLM as Gemini / OpenAI API

    User->>UI: Nhập tiêu đề, người tham gia, chọn ngôn ngữ & bấm Ghi âm
    UI->>Native: MethodChannel.start(outputDir)
    Note over User,Native: Người dùng tắt màn hình điện thoại (họp 1–3 tiếng)
    loop Mỗi 60 giây
        Native-->>Native: Đóng gói chunk_XXXX.wav (16 kHz mono PCM16)
    end
    User->>UI: Mở máy & bấm Kết thúc
    UI->>Native: MethodChannel.stop()
    Native-->>UI: Danh sách đường dẫn chunk WAV
    UI->>DB: Lưu Meeting (status = recorded)

    alt Chế độ Tự động đa ngôn ngữ (auto)
        UI->>Diar: Tách người nói trên các chunk WAV
        Diar-->>UI: Danh sách SpeakerSegment [start, end, speakerId]
        UI->>ASR: tinylid nhận diện ngôn ngữ từng lượt -> gọi đúng model .tzf
        ASR-->>UI: Danh sách TranscriptWord kèm timestamp toàn cục
    else Chế độ Đơn ngữ offline (vi / en / ja / ko / zh)
        UI->>ASR: Tách chữ toàn bộ chunk WAV (+ Context Biasing)
        ASR-->>UI: Danh sách TranscriptWord
        opt Đã tải model phân tách người nói
            UI->>Diar: Tách người nói trên các chunk WAV
            Diar-->>UI: SpeakerSegment -> alignWordsToSpeakers()
        end
    else Chế độ Gemini Audio (online)
        UI->>LLM: Gửi từng chunk WAV inline base64
        LLM-->>UI: Transcript đa ngôn ngữ nguyên văn
    end

    UI->>DB: Lưu transcript + words + speakerSegments
    UI->>LLM: Gửi bản ghi có tên người nói + mốc thời gian để tóm tắt
    LLM-->>UI: Biên bản Markdown (Tổng quan, Quyết định, Action Items)
    UI->>DB: Lưu summaryMarkdown (status = completed)

    User->>UI: Đổi tên "Người nói 1" -> "Anh Minh" & mở tab Hỏi đáp AI
    UI->>DB: Cập nhật speakerNames
    UI->>LLM: Gửi câu hỏi + ngữ cảnh cuộc họp (có tên mới) + lịch sử chat
    LLM-->>UI: Câu trả lời trích dẫn [MM:SS] & tên người nói
    UI->>DB: Lưu tin nhắn vào meeting_chat_messages
```

---

## 3. Cấu trúc thư mục dự án

```text
speech-text/
├── .github/
│   └── workflows/
│       └── build-apk.yml                # GitHub Actions tự động build Android .apk (arm64-v8a, armeabi-v7a)
├── .gitignore                           # Loại trừ models/, native/tinyasr/, build artifacts
├── README.md                            # Hướng dẫn khởi chạy nhanh
├── docs/
│   └── PROJECT_DOCUMENTATION.md         # Tài liệu kỹ thuật đầy đủ (file này)
├── scripts/
│   ├── fetch_tinyasr.sh                 # Sparse-clone mã nguồn dkaraush/tinyasr (~355 KiB)
│   ├── download_models.sh               # Tải model tiếng Việt + tinylid + ngôn ngữ tùy chọn về máy local
│   ├── build_linux.sh                   # Build libtinyasr_ffi.so & CLI tinyasr_test trên Linux
│   ├── build_android.sh                 # Build libtinyasr_ffi.so cho Android qua cargo-ndk
│   └── build_ios.sh                     # Build TinyAsrFfi.xcframework trên macOS (Xcode)
├── native/
│   ├── tinyasr/                         # (gitignored) Mã nguồn Rust dkaraush/tinyasr tải bởi fetch_tinyasr.sh
│   └── tinyasr_ffi/                     # Crate Rust wrapper xuất C ABI (cdylib + staticlib)
│       ├── Cargo.toml
│       ├── include/tinyasr_ffi.h        # Header C ABI (18 hàm ta_*)
│       └── src/
│           ├── lib.rs                   # Triển khai C ABI (tinyasr + tinylid + đọc WAV/PCM16)
│           └── bin/tinyasr_test.rs      # CLI test nhanh trên Linux
├── packages/
│   └── tinyasr_flutter/                 # Flutter FFI plugin đa nền tảng
│       ├── pubspec.yaml
│       ├── android/
│       │   ├── build.gradle             # Cấu hình jniLibs & minSdk 24
│       │   └── src/main/AndroidManifest.xml
│       ├── ios/
│       │   └── tinyasr_flutter.podspec  # Link TinyAsrFfi.xcframework (-force_load tránh strip symbol)
│       └── lib/
│           ├── tinyasr_flutter.dart     # Barrel export
│           └── src/
│               ├── tinyasr_bindings.dart # Binding dart:ffi khớp 1-1 với tinyasr_ffi.h
│               ├── tinyasr_engine.dart   # API đồng bộ TinyAsrEngine & TinyLidEngine
│               └── tinyasr_isolate.dart  # Worker chạy nền Isolate (đơn ngữ & đa ngôn ngữ)
└── app/                                 # Ứng dụng Flutter chính
    ├── pubspec.yaml
    ├── android/app/src/main/
    │   ├── AndroidManifest.xml          # Quyền micro, ForegroundService, WakeLock, Notification
    │   └── kotlin/com/speechtext/app/
    │       ├── MainActivity.kt          # MethodChannel & EventChannel bridge
    │       └── MeetingRecordingService.kt # ForegroundService ghi WAV 16 kHz/60s + thông báo Pause/Stop
    ├── ios/Runner/
    │   ├── Info.plist                   # NSMicrophoneUsageDescription + UIBackgroundModes: audio
    │   ├── AppDelegate.swift            # MethodChannel & EventChannel bridge
    │   └── MeetingAudioRecorder.swift   # AVAudioSession + AVAudioEngine ghi WAV 16 kHz/60s + interruption
    └── lib/
        ├── main.dart                    # Entry point Material 3 + ProviderScope
        ├── models/
        │   └── meeting.dart             # Meeting, TranscriptWord, SpeakerSegment, TranscriptTurn,
        │                                # MeetingChatMessage, LlmSettings, alignWordsToSpeakers()
        ├── providers/
        │   └── meeting_providers.dart   # Riverpod Notifiers: meetingsProvider, llmSettingsProvider,
        │                                # meetingChatProvider
        ├── services/
        │   ├── background_recorder_service.dart # Wrapper Dart cho native recorder iOS/Android
        │   ├── database_service.dart            # SQLite v3 (meetings + meeting_chat_messages)
        │   ├── diarization_service.dart         # sherpa_onnx OfflineSpeakerDiarization trong Isolate
        │   ├── llm_summarizer_service.dart      # Gemini / OpenAI-compatible (Summary, Chat, Gemini Audio)
        │   └── model_manager_service.dart       # Tải & giải nén gói ngôn ngữ, tinylid, diarization
        └── screens/
            ├── home_screen.dart                 # Danh sách cuộc họp & banner tải model lần đầu
            ├── recording_screen.dart            # Màn hình ghi âm, chọn ngôn ngữ, nhập Context, Bookmark
            ├── meeting_detail_screen.dart       # 3 Tab: Tóm tắt AI | Bản ghi (đổi tên người nói) | Hỏi đáp AI
            └── settings_screen.dart             # Cài đặt BYOK LLM + Quản lý tải model offline
```

---

## 4. Chi tiết kỹ thuật các phân hệ

### 4.1. Ghi âm nền tắt màn hình (Native Android & iOS)

#### Quy chuẩn âm thanh & lưu trữ an toàn
* **Định dạng cố định:** WAV PCM 16-bit signed, mono, **16.000 Hz** (~1,92 MB/phút; ~115 MB/giờ). Khớp trực tiếp đầu vào của cả `tinyasr`, `tinylid` và `sherpa_onnx` mà không cần resample lại.
* **Cơ chế chia đoạn (Chunking 60 giây):** Tự động đóng file `chunk_0000.wav`, `chunk_0001.wav`... và ghi header RIFF/WAVE đầy đủ sau mỗi 60 giây. Nếu điện thoại hết pin đột ngột hoặc ứng dụng gặp sự cố, toàn bộ các phút đã đóng file trước đó vẫn an toàn tuyệt đối.
* **Tối ưu phòng họp trực tiếp:**
  * Android dùng `MediaRecorder.AudioSource.MIC` (tránh `VOICE_COMMUNICATION` vì bộ lọc thoại cuộc gọi sẽ nén mất giọng người ngồi xa bàn).
  * iOS dùng `AVAudioSession` category `.playAndRecord`, mode `.default` kèm `.allowBluetooth` và `.defaultToSpeaker`, tự động tạm dừng khi có cuộc gọi đến (`AVAudioSession.interruptionNotification`) và ghi tiếp khi kết thúc cuộc gọi.

#### Giao thức Bridge Flutter ↔ Native

| Kênh | Tên kênh | Phương thức / Sự kiện | Mô tả |
| :--- | :--- | :--- | :--- |
| `MethodChannel` | `com.speechtext.app/recorder` | `start({outputDir})` | Khởi chạy ghi âm nền vào thư mục cuộc họp |
| `MethodChannel` | `com.speechtext.app/recorder` | `pause()` / `resume()` | Tạm dừng / tiếp tục ghi âm (không đóng session) |
| `MethodChannel` | `com.speechtext.app/recorder` | `stop()` → `List<String>` | Dừng ghi, đóng chunk cuối và trả danh sách đường dẫn WAV |
| `MethodChannel` | `com.speechtext.app/recorder` | `status()` → `Map` | Trạng thái hiện tại (`isRunning`, `isPaused`, `elapsedSeconds`, `chunks`) |
| `EventChannel` | `com.speechtext.app/recorder_events` | `tick`, `chunk_saved`, `paused`, `recording`, `interrupted`, `stopped`, `error` | Phát sự kiện biên độ RMS (mỗi 300 ms), thời gian và danh sách chunk đã lưu |

---

### 4.2. Lõi nhận dạng giọng nói & nhận diện ngôn ngữ (`tinyasr_ffi`)

#### Danh sách 18 hàm C ABI (`native/tinyasr_ffi/include/tinyasr_ffi.h`)

| Nhóm | Hàm C ABI | Chức năng |
| :--- | :--- | :--- |
| Phiên bản | `ta_version()` | Trả phiên bản định dạng thư viện/model (`10`) |
| Model ASR | `ta_models_load(asr, vad, para, threads, err, len)` | Nạp stream từ ổ cứng `.tzf` + `silero_vad.onnx` + `tinypar.tpar` |
| Model ASR | `ta_models_langs(m)`, `ta_string_free(s)`, `ta_models_free(m)` | Lấy mã ngôn ngữ model hỗ trợ và giải phóng bộ nhớ |
| Phiên tách chữ | `ta_file_new(m, lang, beam, err, len)` | Tạo job full-context với cửa sổ trượt ~2–3 MiB RAM audio |
| Context Biasing | `ta_file_set_context(job, title, desc, caption, score)` | Tăng trọng số nhận dạng tên riêng/thuật ngữ (title = 2.0, caption = 1.3, desc = 1.0) |
| Đẩy audio | `ta_file_push_f32`, `ta_file_push_pcm16`, `ta_file_push_wav_file` | Nhận float32, PCM16 hoặc đọc thẳng file WAV 16 kHz từ đĩa |
| Lấy kết quả | `ta_file_finish`, `ta_file_next`, `ta_file_progress`, `ta_file_position`, `ta_file_free` | Đọc mảng JSON `[{"text","start","end","join"?}]` và tiến trình `0..1` |
| Nhận diện ngôn ngữ | `ta_lid_load`, `ta_lid_detect_f32`, `ta_lid_free` | Nạp `tinylid.bin` + Silero VAD để nhận diện ngôn ngữ trong danh sách ứng viên |

#### Danh mục model tải on-demand trong ứng dụng

| Tên gói / Model | File nguồn | Dung lượng tải | Vai trò |
| :--- | :--- | :--- | :--- |
| Tiếng Việt (mặc định) | `vi.tzf.gz` | ~35 MB | ASR tiếng Việt INT4 Zipformer |
| Silero VAD | `silero_vad.onnx.gz` | ~2 MB | Phát hiện đoạn có tiếng nói, lọc im lặng/nhiễu |
| Paragraph Splitter | `tinypar.tpar.gz` | ~0.7 MB | Tự động xuống dòng & tách đoạn văn cho transcript dài |
| Spoken Language ID | `tinylid.bin.gz` | ~4 MB | Nhận diện 78 ngôn ngữ (dùng cho chế độ đa ngôn ngữ) |
| Tiếng Anh (+ ES/IT/PT) | `en-es-it-pt.tzf.gz` | ~32 MB | Gói ASR cho họp quốc tế bằng tiếng Anh |
| Tiếng Trung | `zh.tzf.gz` | ~37 MB | Gói ASR tiếng Trung (Mandarin) |
| Tiếng Nhật | `ja.tzf.gz` | ~39 MB | Gói ASR tiếng Nhật |
| Tiếng Hàn | `ko.tzf.gz` | ~38 MB | Gói ASR tiếng Hàn |
| Tiếng Pháp / Đức | `fr-de.tzf.gz` | ~32 MB | Gói ASR tiếng Pháp & Đức |
| Speaker Diarization | `pyannote-segmentation-3-0` + `3dspeaker_eres2net` | ~31 MB | Phân tách người nói offline (`sherpa_onnx`) |

#### 3 chế độ xử lý ngôn ngữ
1. **Đơn ngữ offline (`vi`, `en`, `zh`, `ja`, `ko`, `fr`, `de`):** Nhanh nhất, chạy thẳng `TinyAsrWorker` trên toàn bộ chunk WAV.
2. **Tự động đa ngôn ngữ offline (`auto`):** Chạy `DiarizationService` trước để lấy từng lượt phát biểu (nếu chưa tải diarization thì chia cửa sổ 20 giây) → chạy `tinylid` nhận diện ngôn ngữ của từng lượt → nạp/cache model `.tzf` tương ứng và tách chữ → cộng bù `segment.start` để giữ chính xác timestamp toàn cuộc họp.
3. **Gemini Audio đa ngôn ngữ (`gemini_audio` — Online):** Dành cho cuộc họp có hiện tượng pha trộn ngôn ngữ dày đặc ngay trong cùng một câu (code-switching nặng). Gửi từng chunk WAV 60s (~1.9 MB) lên Gemini Multimodal API và giữ nguyên ngôn ngữ gốc từng đoạn nói.

---

### 4.3. Phân tách người nói offline & Ghép từ

* `DiarizationService` chạy trong **Isolate riêng** với `sherpa_onnx.OfflineSpeakerDiarization`:
  * `minDurationOn = 0.3s`, `minDurationOff = 0.5s`, `clusterThreshold = 0.55`, `numClusters = -1` (tự động ước lượng số người nói).
* **Thuật toán `alignWordsToSpeakers(words, segments)`** (trong `app/lib/models/meeting.dart`):
  1. Với mỗi từ `TranscriptWord(start, end)` của `tinyasr`, tìm `SpeakerSegment` có khoảng chồng lấn thời gian lớn nhất.
  2. Nếu từ nằm sát biên đoạn im lặng (không chồng lấn trực tiếp), gán cho đoạn người nói gần nhất trong bán kính `1.5s`, hoặc kế thừa người nói liền trước.
  3. Gộp các từ liên tiếp cùng `speakerId` thành một `TranscriptTurn(speakerId, start, end, text)`.
* **Đổi tên người nói:** Bản đồ `speakerNames: Map<String, String>` (VD: `{"speaker_0": "Anh Minh", "speaker_1": "Chị Lan"}`) được lưu vào SQLite. Mọi màn hình (Bản ghi, Tóm tắt lại, Chat AI) lập tức sử dụng tên mới.

---

### 4.4. Tóm tắt biên bản & Hỏi đáp AI (BYOK)

* Hỗ trợ 2 chuẩn API trong `LlmSummarizerService`:
  * **Gemini API** (`generativelanguage.googleapis.com/v1beta/models/{model}:generateContent`, mặc định `gemini-2.5-flash`).
  * **OpenAI-compatible** (`{baseUrl}/chat/completions`, tương thích OpenAI, OpenRouter, Groq, Ollama/LM Studio local).
* **Biên bản tóm tắt chuẩn Markdown gồm 5 phần:** Tóm tắt tổng quan, Nội dung thảo luận chính (kèm tên người nói), Quyết định đã thống nhất, Bảng/Checklist Action Items (Việc làm | Người phụ trách | Thời hạn), và Các điểm mở/rủi ro.
* **Chat hỏi đáp với cuộc họp:**
  * Truyền `systemPrompt` chứa tiêu đề, người tham gia, các mốc Bookmark, bản tóm tắt hiện có và toàn bộ transcript dạng `[MM:SS] Tên người nói: ...`.
  * Giữ tối đa **12 tin nhắn gần nhất** để tiết kiệm token mà vẫn mạch lạc khi hỏi nối tiếp.
  * Ràng buộc prompt chống bịa đặt: bắt buộc trích dẫn `[MM:SS]` + tên người nói, và trả lời rõ nếu thông tin không có trong cuộc họp.

---

## 5. Thiết kế cơ sở dữ liệu cục bộ (SQLite v3)

File cơ sở dữ liệu: `meetings.db` (tự động migrate v1 → v2 → v3 trong `DatabaseService`).

```mermaid
erDiagram
    MEETINGS ||--o{ MEETING_CHAT_MESSAGES : "has"
    MEETINGS {
        TEXT id PK "UUID v4"
        TEXT title "Tiêu đề cuộc họp"
        INTEGER created_at "Epoch milliseconds"
        TEXT participants "Danh sách người tham gia (dùng cho Context Biasing & gợi ý đổi tên)"
        TEXT context_notes "Từ khóa / thuật ngữ chuyên ngành"
        TEXT language_mode "vi | en | zh | ja | ko | fr | de | auto | gemini_audio"
        INTEGER duration_seconds "Tổng thời lượng ghi âm (giây)"
        TEXT status "recording | recorded | transcribing | diarizing | transcribed | summarizing | completed | failed"
        TEXT audio_dir "Thư mục lưu các chunk WAV"
        TEXT chunk_paths_json "JSON array đường dẫn file WAV"
        TEXT bookmarks_json "JSON array [{atSeconds, note}]"
        TEXT transcript_text "Văn bản thuần đầy đủ"
        TEXT words_json "JSON array [{text, start, end, join?}]"
        TEXT speaker_segments_json "JSON array [{start, end, speakerId}]"
        TEXT speaker_names_json "JSON object {speaker_0: TenThat}"
        TEXT summary_markdown "Biên bản tóm tắt dạng Markdown"
        TEXT error_message "Thông báo lỗi gần nhất (nullable)"
    }
    MEETING_CHAT_MESSAGES {
        TEXT id PK "UUID v4"
        TEXT meeting_id FK "Tham chiếu meetings.id (indexed)"
        TEXT role "user | assistant"
        TEXT content "Nội dung tin nhắn (Markdown cho assistant)"
        INTEGER created_at "Epoch milliseconds"
    }
```

---

## 6. Quyền hệ thống, Bảo mật & Quyền riêng tư

### 6.1. Dữ liệu ở đâu?
* **100% cục bộ trên điện thoại:** Toàn bộ file ghi âm WAV, cơ sở dữ liệu SQLite, model `tinyasr`/`tinylid`/`sherpa_onnx`, quá trình tách chữ và phân tách người nói đều chạy hoàn toàn offline trên thiết bị.
* **Dữ liệu gửi ra API ngoài (chỉ tới nhà cung cấp do bạn tự nhập Key):**
  * Khi tóm tắt hoặc chat AI: chỉ gửi **văn bản transcript** (nhẹ, vài chục KB), **không gửi file ghi âm**.
  * Ngoại lệ duy nhất: khi người dùng chủ động chọn chế độ **`Gemini Audio (Online)`**, các chunk WAV mới được gửi lên Gemini API của chính bạn.
* **Bảo vệ API Key:** Lưu bằng `flutter_secure_storage` (mã hóa bằng Android Keystore / iOS Keychain), không ghi vào SQLite hay file text thuần.

### 6.2. Quyền yêu cầu trên di động

| Hệ điều hành | Quyền | Mục đích |
| :--- | :--- | :--- |
| Android | `RECORD_AUDIO` | Thu âm micro 16 kHz |
| Android | `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_MICROPHONE` | Duy trì ghi âm liên tục khi tắt màn hình (bắt buộc trên Android 14+) |
| Android | `WAKE_LOCK` | Giữ CPU không ngủ khi đang ghi (`PARTIAL_WAKE_LOCK`) |
| Android | `POST_NOTIFICATIONS` | Hiển thị thông báo cố định "Đang ghi âm..." có nút Dừng (Android 13+) |
| Android | `INTERNET` | Tải model lần đầu & gọi API LLM tóm tắt/chat |
| iOS | `NSMicrophoneUsageDescription` | Xin quyền micro |
| iOS | `UIBackgroundModes: audio` | Giữ `AVAudioEngine` tiếp tục ghi khi khóa màn hình |

---

## 7. Hướng dẫn Build, Kiểm thử & CI/CD

### 7.1. Kiểm thử nhanh lõi Rust/C ABI trên máy Linux

```bash
./scripts/fetch_tinyasr.sh
./scripts/download_models.sh en        # Tải vi.tzf, silero_vad, tinypar, tinylid + tiếng Anh
./scripts/build_linux.sh               # Xuất libtinyasr_ffi.so (1.5 MB) & tinyasr_test

./native/tinyasr_ffi/target/release/tinyasr_test \
  ./models \
  ./models/sample_vi.wav \
  vi \
  "Cuộc họp triển khai Flutter"
```

**Kết quả kiểm thử thực tế đã xác nhận trên máy phát triển:**
* Nạp model tiếng Việt (`vi.tzf` + VAD + `tinypar`): **565 ms**.
* Tách chữ audio tiếng Việt 8.93s: **1.29s (~6.9× realtime trên CPU)**, chính xác 100% có dấu câu và nhận dạng đúng từ khóa `"flutter"` nhờ Context Biasing.
* Kiểm thử song ngữ tự động với `tinylid`: nhận diện `vi` (`p = 0.967`) và `en` (`p = 0.876`), định tuyến đúng model tương ứng qua C ABI `libtinyasr_ffi.so`.

### 7.2. Tự động build file `.apk` bằng GitHub Actions (Khuyên dùng)

File workflow đã sẵn sàng tại `.github/workflows/build-apk.yml`. Không cần cài Flutter hay Android NDK trên máy cá nhân:

```bash
git add .
git commit -m "Initial commit"
git branch -M main
git remote add origin https://github.com/<username>/<ten-repo>.git
git push -u origin main
```

* Workflow chạy trên `ubuntu-latest`: tự sparse-clone `tinyasr`, biên dịch `libtinyasr_ffi.so` (`arm64-v8a` & `armeabi-v7a`) bằng `cargo-ndk`, sinh Gradle runner giữ nguyên toàn bộ file native ghi âm nền, cấu hình `minSdk = 24` / `compileSdk = 35`, và chạy `flutter build apk --release --split-per-abi`.
* Tải file cài đặt tại **GitHub → Actions → Build Android APK → Artifacts → `meeting-note-ai-apks`** (chọn `app-arm64-v8a-release.apk` cho hầu hết máy Android hiện đại).
* Khi gắn tag phiên bản (`git tag v0.2.0 && git push origin v0.2.0`), workflow tự động tạo **GitHub Release** đính kèm sẵn các file `.apk`.

### 7.3. Build thủ công trên máy cá nhân (Android & iOS)

1. **Tạo runner chuẩn của Flutter (chỉ làm 1 lần sau khi cài Flutter SDK):**
   ```bash
   cd app
   flutter create --platforms=android,ios --org com.speechtext .
   git checkout -- \
     android/app/src/main/AndroidManifest.xml \
     android/app/src/main/kotlin/com/speechtext/app/MainActivity.kt \
     ios/Runner/Info.plist \
     ios/Runner/AppDelegate.swift
   flutter pub get
   ```
2. **Build thư viện native `tinyasr_ffi`:**
   * Android: `./scripts/build_android.sh` (yêu cầu `cargo-ndk` và `ANDROID_NDK_HOME`).
   * iOS (chỉ chạy trên macOS có Xcode): `./scripts/build_ios.sh` → sinh `TinyAsrFfi.xcframework`. Mở `app/ios/Runner.xcworkspace`, thêm `MeetingAudioRecorder.swift` vào target `Runner` và bật *Background Modes → Audio*.

---

## 8. Xử lý sự cố thường gặp (Troubleshooting)

| Vấn đề | Nguyên nhân | Cách khắc phục |
| :--- | :--- | :--- |
| Ghi âm bị dừng sau 10–15 phút khi tắt màn hình trên Xiaomi / Oppo / Samsung | Trình quản lý pin riêng của hãng (MIUI/ColorOS/OneUI) tự tắt Foreground Service | Vào *Cài đặt pin của ứng dụng → Không hạn chế (Unrestricted)* và khóa app trong màn hình đa nhiệm |
| Lỗi build Android `uses-sdk:minSdkVersion 21 cannot be smaller than 24` | Template mặc định của Flutter dùng `minSdk 21`, trong khi `tinyasr_flutter` / `sherpa_onnx` cần `24` | Đặt `minSdk = 24` trong `app/android/app/build.gradle` (đã tự động xử lý trong GitHub Actions) |
| Model tiếng Việt nhận sai tên người / thuật ngữ tiếng Anh | Tên riêng hiếm không có sẵn hoặc xác suất thấp trong beam search | Nhập đầy đủ **Người tham gia** và **Từ khóa chuyên ngành** trước khi ghi để kích hoạt `ta_file_set_context` |
| Cuộc họp nói xen kẽ Việt–Anh trong cùng 1 câu bị sót chữ ở chế độ offline | `tinyasr` giải mã 1 ngôn ngữ mỗi lượt nói | Mở menu góc phải màn hình chi tiết cuộc họp → chọn **Tách chữ bằng Gemini Audio (online)** |
| Chưa tạo được tóm tắt / chat báo lỗi API | Chưa nhập API Key hoặc sai tên model | Vào **Cài đặt** nhập Gemini API Key (model `gemini-2.5-flash`) hoặc OpenAI-compatible Key + Base URL |

---

## 9. Lộ trình phát triển tiếp theo (Roadmap)

* **Audio ↔ Transcript Sync:** Bấm vào bất kỳ lượt phát biểu hoặc trích dẫn `[MM:SS]` nào để phát lại đúng giây đó từ file ghi âm, kèm tua 1.5×/2×.
* **Hybrid Notes & Chụp ảnh bảng trắng:** Cho phép ghi chú nhanh và chụp ảnh bảng/slide gắn vào mốc thời gian, gửi ảnh multimodal kèm transcript cho Gemini khi tóm tắt.
* **Custom Templates:** Bộ mẫu tóm tắt 1 chạm cho từng loại cuộc họp (Sales, Sprint/Kỹ thuật, Phỏng vấn HR, 1-on-1).
* **Tìm kiếm xuyên suốt nhiều cuộc họp:** SQLite FTS5 + hỏi đáp đa cuộc họp (*"Tháng trước team đã chốt gì về ngân sách?"*).
* **Nén lưu trữ thông minh:** Tự nén các chunk WAV (~115 MB/giờ) sang M4A/Opus (~15 MB/giờ) sau khi hoàn tất tách chữ và phân tách người nói.
* **Tiện ích hệ sinh thái:** iOS Live Activity trên màn hình khóa, đồng bộ Google/Apple Calendar (tự điền tên cuộc họp & người tham gia), và xuất 1 chạm sang Markdown (Obsidian) / Notion.
