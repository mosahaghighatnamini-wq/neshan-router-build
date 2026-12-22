import Foundation
import AVFoundation

enum STTError: LocalizedError {
    case micDenied
    case missingApiKey
    case emptyAudio
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .micDenied: return "دسترسی میکروفون داده نشده است. از Settings > Privacy > Microphone فعال کنید."
        case .missingApiKey: return "کلید سرویس تبدیل صدا به متن (STT) در تنظیمات وارد نشده است."
        case .emptyAudio: return "صدایی شنیده نشد. دوباره تلاش کنید."
        case .serverError(let msg): return "خطای تبدیل صدا به متن: \(msg)"
        }
    }
}

@MainActor
final class VoiceRecorderService: NSObject, ObservableObject {
    @Published var isRecording: Bool = false
    @Published var audioLevel: Double = 0.0

    private var recorder: AVAudioRecorder?
    private var meterTimer: Timer?
    private var recordingURL: URL?
    private var startTime: Date?
    private var hasHeardSpeech = false
    private var silenceStart: Date?
    private var onAutoStop: ((URL) -> Void)?

    func requestMicPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    func startRecording(onAutoStop: @escaping (URL) -> Void) async throws {
        let granted = await requestMicPermission()
        guard granted else { throw STTError.micDenied }

        stopInternal()

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
        try session.setActive(true)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("neshan_voice_\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]

        let rec = try AVAudioRecorder(url: url, settings: settings)
        rec.isMeteringEnabled = true
        rec.record()

        self.recorder = rec
        self.recordingURL = url
        self.startTime = Date()
        self.hasHeardSpeech = false
        self.silenceStart = nil
        self.onAutoStop = onAutoStop
        self.isRecording = true

        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollMeter()
            }
        }
    }

    func stopManually() -> URL? {
        guard isRecording, let url = recordingURL else { return nil }
        stopInternal()
        return url
    }

    func cancel() {
        stopInternal()
        if let url = recordingURL {
            try? FileManager.default.removeItem(at: url)
        }
        recordingURL = nil
    }

    private func stopInternal() {
        meterTimer?.invalidate()
        meterTimer = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        audioLevel = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func pollMeter() {
        guard let rec = recorder, rec.isRecording, let start = startTime else { return }
        rec.updateMeters()
        let power = rec.averagePower(forChannel: 0) // -160 .. 0 dB
        let normalized = max(0.0, min(1.0, Double((power + 55.0) / 55.0)))
        self.audioLevel = normalized

        let elapsed = Date().timeIntervalSince(start)
        if power > -36 {
            hasHeardSpeech = true
            silenceStart = nil
        } else if hasHeardSpeech {
            if silenceStart == nil {
                silenceStart = Date()
            } else if let s = silenceStart, Date().timeIntervalSince(s) >= 1.7 {
                if let url = stopManually() {
                    onAutoStop?(url)
                }
                return
            }
        } else if elapsed >= 6.5 {
            // No speech detected after 6.5 seconds
            cancel()
            onAutoStop?(URL(fileURLWithPath: ""))
            return
        }

        if elapsed >= 12.0 {
            if let url = stopManually() {
                onAutoStop?(url)
            }
        }
    }

    static func transcribe(
        fileURL: URL,
        provider: STTProvider,
        endpoint: String,
        model: String,
        apiKey: String
    ) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw STTError.missingApiKey }
        guard !fileURL.path.isEmpty, let audioData = try? Data(contentsOf: fileURL), audioData.count > 1000 else {
            throw STTError.emptyAudio
        }
        defer { try? FileManager.default.removeItem(at: fileURL) }

        guard let url = URL(string: endpoint) else {
            throw STTError.serverError("آدرس API نامعتبر است")
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 25

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("model", model)
        appendField("language", "fa")

        // Note: xAI requires 'file' to be the LAST field in multipart form
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"voice.m4a\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/mp4\r\n\r\n".data(using: .utf8)!)
        body.append(audioData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw STTError.serverError("پاسخ نامعتبر از سرور")
        }
        if !(200...299).contains(http.statusCode) {
            let errText = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw STTError.serverError("HTTP \(http.statusCode): \(errText.prefix(160))")
        }

        struct STTResponse: Decodable { let text: String? }
        let decoded = try JSONDecoder().decode(STTResponse.self, from: data)
        let text = (decoded.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw STTError.emptyAudio }
        return text
    }
}
