import AVFoundation
import Foundation

/// Background-capable 16 kHz mono PCM16 chunked WAV recorder for iOS.
/// Keeps recording when screen is locked (requires UIBackgroundModes = audio)
/// and gracefully pauses/resumes across phone call interruptions.
final class MeetingAudioRecorder {
    private let engine = AVAudioEngine()
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 16_000,
        channels: 1,
        interleaved: true
    )!
    private let writeQueue = DispatchQueue(label: "com.speechtext.app.audioWrite")
    private let chunkDurationSeconds = 60

    private var converter: AVAudioConverter?
    private var outputDir: URL?
    private var currentFile: AVAudioFile?
    private var currentChunkUrl: URL?
    private var chunkFrames: AVAudioFrameCount = 0
    private var totalFrames: Int64 = 0
    private var chunkIndex = 0
    private var lastTickTime: TimeInterval = 0

    private(set) var isRunning = false
    private(set) var isPaused = false
    private(set) var recordedChunks: [String] = []
    var onEvent: (([String: Any]) -> Void)?

    init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func start(outputDirPath: String) throws {
        if isRunning { return }
        let dir = URL(fileURLWithPath: outputDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let session = AVAudioSession.sharedInstance()
        // `.measurement` disables aggressive near-field voice gating so distant table voices stay clear.
        try session.setCategory(
            .playAndRecord,
            mode: .measurement,
            options: [.allowBluetooth, .defaultToSpeaker]
        )
        try session.setActive(true)

        outputDir = dir
        recordedChunks.removeAll()
        chunkIndex = 0
        chunkFrames = 0
        totalFrames = 0
        isPaused = false

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)

        try openNextChunk()

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            guard let self = self else { return }
            self.writeQueue.async {
                self.processBuffer(buffer)
            }
        }

        engine.prepare()
        try engine.start()
        isRunning = true
        emit("recording", amplitude: 0.0)
    }

    func pause() {
        guard isRunning else { return }
        isPaused = true
        emit("paused", amplitude: 0.0)
    }

    func resume() {
        guard isRunning else { return }
        isPaused = false
        emit("recording", amplitude: 0.0)
    }

    func stop() -> [String] {
        guard isRunning else { return recordedChunks }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        writeQueue.sync {
            closeCurrentChunk()
        }
        isRunning = false
        isPaused = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        emit("stopped", amplitude: 0.0)
        return recordedChunks
    }

    func status() -> [String: Any] {
        return [
            "isRunning": isRunning,
            "isPaused": isPaused,
            "elapsedSeconds": Int(totalFrames / 16_000),
            "totalBytes": Int(totalFrames * 2),
            "chunks": recordedChunks,
        ]
    }

    private func openNextChunk() throws {
        guard let dir = outputDir else { return }
        let name = String(format: "chunk_%04d.wav", chunkIndex)
        chunkIndex += 1
        let url = dir.appendingPathComponent(name)
        currentFile = try AVAudioFile(
            forWriting: url,
            settings: targetFormat.settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )
        currentChunkUrl = url
        chunkFrames = 0
    }

    private func closeCurrentChunk() {
        guard let url = currentChunkUrl else { return }
        currentFile = nil
        currentChunkUrl = nil
        if chunkFrames > 0 {
            recordedChunks.append(url.path)
            emit("chunk_saved", amplitude: 0.0, extra: ["chunkPath": url.path])
        } else {
            try? FileManager.default.removeItem(at: url)
        }
        chunkFrames = 0
    }

    private func processBuffer(_ buffer: AVAudioPCMBuffer) {
        guard isRunning, !isPaused, let converter = converter else { return }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let outCap = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else {
            return
        }

        var consumed = false
        var error: NSError?
        converter.convert(to: outBuf, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard error == nil, outBuf.frameLength > 0 else { return }

        do {
            try currentFile?.write(from: outBuf)
            chunkFrames += outBuf.frameLength
            totalFrames += Int64(outBuf.frameLength)

            let now = Date().timeIntervalSince1970
            if now - lastTickTime >= 0.3 {
                lastTickTime = now
                emit("tick", amplitude: computeRms(outBuf))
            }

            if Int(chunkFrames) >= chunkDurationSeconds * 16_000 {
                closeCurrentChunk()
                try openNextChunk()
            }
        } catch {
            emit("error", amplitude: 0.0, extra: ["message": error.localizedDescription])
        }
    }

    private func computeRms(_ buf: AVAudioPCMBuffer) -> Double {
        guard let ptr = buf.int16ChannelData?[0] else { return 0.0 }
        let count = Int(buf.frameLength)
        if count == 0 { return 0.0 }
        var sum = 0.0
        for i in 0..<count {
            let s = Double(ptr[i]) / 32768.0
            sum += s * s
        }
        return min(1.0, sqrt(sum / Double(count)))
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
            return
        }
        switch type {
        case .began:
            if isRunning {
                isPaused = true
                emit("interrupted", amplitude: 0.0)
            }
        case .ended:
            if isRunning {
                try? AVAudioSession.sharedInstance().setActive(true)
                try? engine.start()
                isPaused = false
                emit("recording", amplitude: 0.0)
            }
        @unknown default:
            break
        }
    }

    private func emit(_ type: String, amplitude: Double, extra: [String: Any] = [:]) {
        var payload: [String: Any] = [
            "type": type,
            "isRunning": isRunning,
            "isPaused": isPaused,
            "elapsedSeconds": Int(totalFrames / 16_000),
            "totalBytes": Int(totalFrames * 2),
            "amplitude": amplitude,
            "chunks": recordedChunks,
        ]
        for (k, v) in extra {
            payload[k] = v
        }
        DispatchQueue.main.async { [weak self] in
            self?.onEvent?(payload)
        }
    }
}
