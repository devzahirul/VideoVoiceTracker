import Foundation
import AVFoundation

// MARK: - AIDubbingNetworkManager

/// Coordinates the three-stage AI dubbing pipeline:
///   1. Whisper STT  → `transcribe(audioURL:)`
///   2. GPT-4o       → `translate(text:to:)`
///   3. ElevenLabs   → `generateSpeech(from:language:)`
///
/// Each method is implemented in two forms:
///   • **Mock** — simulates live API latency and response structure (active in PoC).
///   • **Live** — production-ready URLRequest/URLSession code (commented out).
///
/// Switching from mock to live requires replacing a single call site per method.
///
/// The class is `final` + `Sendable` (not an actor) because `URLSession` is itself
/// thread-safe and none of the methods share mutable state between invocations.
final class AIDubbingNetworkManager: Sendable {

    // MARK: - Constants

    private let session:    URLSession
    private let maxRetries: Int
    /// Base retry delay — doubles on each attempt: 1 s → 2 s → 4 s
    private let baseRetryDelayNs: UInt64 = 1_000_000_000
    /// Whisper hard upload limit (25 MB)
    private let whisperMaxBytes: Int = 25 * 1_024 * 1_024

    // MARK: - Init

    init(maxRetries: Int = 3) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest  = 30      // per-connect timeout
        config.timeoutIntervalForResource = 300     // whole-transfer limit (5 min for large uploads)
        config.waitsForConnectivity       = true    // retry on transient connectivity loss
        self.session    = URLSession(configuration: config)
        self.maxRetries = maxRetries
    }

    // MARK: - Public Pipeline Methods

    /// Transcribes the audio file at `audioURL` to plain text via Whisper.
    func transcribe(audioURL: URL) async throws -> String {
        let fileSize = (try? audioURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard fileSize <= whisperMaxBytes else {
            throw NetworkError.audioFileTooLarge(fileSize)
        }
        return try await withRetry {
            try await self.mockTranscription(audioURL: audioURL)
            // PRODUCTION: try await self.liveTranscription(audioURL: audioURL)
        }
    }

    /// Translates `text` to the target language via GPT-4o.
    func translate(text: String, to language: SupportedLanguage) async throws -> String {
        return try await withRetry {
            try await self.mockTranslation(text: text, language: language)
            // PRODUCTION: try await self.liveTranslation(text: text, language: language)
        }
    }

    /// Synthesises dubbed speech via ElevenLabs and returns a temp URL to the MP3/M4A file.
    func generateSpeech(from text: String, language: SupportedLanguage) async throws -> URL {
        return try await withRetry {
            try await self.mockTTS(text: text, language: language)
            // PRODUCTION: try await self.liveTTS(text: text, language: language)
        }
    }

    // MARK: - Mock Implementations

    /// Simulates POST https://api.openai.com/v1/audio/transcriptions
    private func mockTranscription(audioURL: URL) async throws -> String {
        try await Task.sleep(nanoseconds: 1_500_000_000)  // 1.5 s simulated latency
        return "Hello, this is a sample screen recording demonstrating the VideoVoiceTracker " +
               "application. The interface shows a clean workflow for video capture, " +
               "AI-powered dubbing, and seamless audio replacement."
    }

    /// Simulates POST https://api.openai.com/v1/chat/completions
    private func mockTranslation(text: String, language: SupportedLanguage) async throws -> String {
        try await Task.sleep(nanoseconds: 1_000_000_000)  // 1.0 s simulated latency
        let translations: [String: String] = [
            "es": "Hola, esto es una grabación de pantalla de muestra que demuestra la aplicación VideoVoiceTracker. La interfaz muestra un flujo de trabajo limpio para la captura de video, el doblaje impulsado por IA y el reemplazo de audio sin interrupciones.",
            "fr": "Bonjour, il s'agit d'un exemple d'enregistrement d'écran illustrant l'application VideoVoiceTracker. L'interface affiche un flux de travail clair pour la capture vidéo, le doublage par IA et le remplacement audio transparent.",
            "de": "Hallo, dies ist eine Beispielbildschirmaufnahme der VideoVoiceTracker-Anwendung. Die Benutzeroberfläche zeigt einen klaren Workflow für die Videoaufnahme, KI-gestütztes Dubbing und nahtlosen Audioaustausch.",
            "ja": "こんにちは。これはVideoVoiceTrackerアプリケーションのサンプル画面録画です。インターフェースはビデオキャプチャ、AI吹き替え、およびシームレスなオーディオ置換のクリーンなワークフローを示しています。",
            "zh": "你好，这是一个演示VideoVoiceTracker应用程序的示例屏幕录制。界面展示了视频捕获、AI配音和无缝音频替换的清晰工作流程。",
            "pt": "Olá, esta é uma gravação de tela de exemplo demonstrando o aplicativo VideoVoiceTracker. A interface mostra um fluxo de trabalho limpo para captura de vídeo, dublagem com IA e substituição de áudio perfeita.",
            "it": "Ciao, questa è una registrazione dello schermo di esempio che dimostra l'applicazione VideoVoiceTracker. L'interfaccia mostra un flusso di lavoro chiaro per l'acquisizione video, il doppiaggio AI e la sostituzione audio senza interruzioni.",
            "ko": "안녕하세요. 이것은 VideoVoiceTracker 애플리케이션을 보여주는 샘플 화면 녹화입니다. 인터페이스는 비디오 캡처, AI 더빙, 그리고 원활한 오디오 교체를 위한 깔끔한 워크플로를 보여줍니다.",
        ]
        return translations[language.id] ?? "[\(language.displayName)] \(text)"
    }

    /// Simulates POST https://api.elevenlabs.io/v1/text-to-speech/{voice_id}
    private func mockTTS(text: String, language: SupportedLanguage) async throws -> URL {
        try await Task.sleep(nanoseconds: 2_000_000_000)  // 2.0 s simulated latency

        // In production: `data` is the binary MP3 stream from ElevenLabs.
        // For the mock: synthesise a 5-second silent M4A so downstream AVFoundation
        // calls receive a valid, parseable audio file.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tts_\(UUID().uuidString).m4a")
        try createSilentM4A(at: tempURL, durationSeconds: 5.0)
        return tempURL
    }

    // MARK: - Live Implementations (production-ready, inactive in PoC)

    /// Actual Whisper API call — multipart/form-data with the audio file.
    private func liveTranscription(audioURL: URL) async throws -> String {
        guard let endpoint = URL(string: "https://api.openai.com/v1/audio/transcriptions") else {
            throw NetworkError.invalidURL("Whisper endpoint")
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(APIConfig.openAIKey)", forHTTPHeaderField: "Authorization")

        let boundary = "VVT-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let audioData = try Data(contentsOf: audioURL)
        var body = Data()
        body.appendMultipart(boundary: boundary, name: "file",
                             filename: audioURL.lastPathComponent, data: audioData, mimeType: "audio/m4a")
        body.appendMultipart(boundary: boundary, name: "model",           value: "whisper-1")
        body.appendMultipart(boundary: boundary, name: "response_format", value: "text")
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)

        guard let text = String(data: data, encoding: .utf8) else {
            throw NetworkError.decodingFailed("Whisper response is not valid UTF-8")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// GPT-4o chat completions call — JSON body, JSON response.
    private func liveTranslation(text: String, language: SupportedLanguage) async throws -> String {
        guard let endpoint = URL(string: "https://api.openai.com/v1/chat/completions") else {
            throw NetworkError.invalidURL("ChatCompletions endpoint")
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(APIConfig.openAIKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json",              forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "model": "gpt-4o",
            "messages": [
                ["role": "system", "content": "You are a professional translator. Return ONLY the translated text with no additional commentary."],
                ["role": "user",   "content": "Translate the following to \(language.displayName):\n\n\(text)"]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)

        // Decode: {"choices":[{"message":{"content":"..."}}]}
        guard
            let json    = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = json["choices"] as? [[String: Any]],
            let msg     = choices.first?["message"] as? [String: Any],
            let content = msg["content"] as? String
        else {
            throw NetworkError.decodingFailed("Unexpected ChatCompletions response shape")
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// ElevenLabs TTS — streams binary audio to a temp file.
    private func liveTTS(text: String, language: SupportedLanguage) async throws -> URL {
        guard let endpoint = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(language.elevenLabsVoiceID)") else {
            throw NetworkError.invalidURL("ElevenLabs TTS endpoint")
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json",       forHTTPHeaderField: "Content-Type")
        request.setValue(APIConfig.elevenLabsKey,  forHTTPHeaderField: "xi-api-key")

        let body: [String: Any] = [
            "text":     text,
            "model_id": "eleven_multilingual_v2",
            "voice_settings": ["stability": 0.5, "similarity_boost": 0.75]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tts_\(UUID().uuidString).mp3")
        try data.write(to: tempURL, options: .atomic)
        return tempURL
    }

    // MARK: - Retry Engine

    /// Generic exponential-backoff retry with per-error discriminant.
    ///
    /// Only `URLError` codes that indicate transient connectivity issues are retried;
    /// semantic errors (e.g. HTTP 401, JSON decode failures) propagate immediately.
    /// Jitter of 0–500 ms prevents thundering-herd after a service outage.
    private func withRetry<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        var lastError: Error = NetworkError.maxRetriesExceeded("No attempts were made")

        for attempt in 0..<maxRetries {
            do {
                return try await operation()
            } catch let urlError as URLError where isRetryable(urlError) {
                lastError = urlError
                let jitter     = UInt64.random(in: 0...500_000_000)      // 0–0.5 s
                let backoff    = baseRetryDelayNs * UInt64(pow(2.0, Double(attempt)))
                try await Task.sleep(nanoseconds: backoff + jitter)
            } catch {
                throw error   // Non-retryable: surface immediately
            }
        }
        throw NetworkError.maxRetriesExceeded(lastError.localizedDescription)
    }

    private func isRetryable(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut,
             .networkConnectionLost,
             .notConnectedToInternet,
             .cannotFindHost,
             .cannotConnectToHost,
             .dnsLookupFailed,
             .internationalRoamingOff,
             .callIsActive,
             .dataNotAllowed:
            return true
        default:
            return false
        }
    }

    private func validateHTTPResponse(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200...299).contains(http.statusCode) else {
            let preview = String(data: data, encoding: .utf8).map { String($0.prefix(300)) } ?? "(binary)"
            throw NetworkError.requestFailed(statusCode: http.statusCode, body: preview)
        }
    }

    // MARK: - Silent Audio Generator (for mock TTS)

    /// Creates a minimal valid M4A file containing `durationSeconds` of silence.
    /// Uses AVAudioFile + a zero-initialized PCM buffer — no audio processing required.
    private func createSilentM4A(at url: URL, durationSeconds: Double) throws {
        let sampleRate: Double = 44_100
        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: sampleRate,
            channels: 1
        ) else {
            throw MediaProcessingError.exportFailed("Could not create AVAudioFormat for silent buffer")
        }

        let frameCount = AVAudioFrameCount(durationSeconds * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw MediaProcessingError.exportFailed("Could not allocate silent PCM buffer")
        }
        buffer.frameLength = frameCount
        // AVAudioPCMBuffer zero-initialises its channel data — this IS silence.

        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}

// MARK: - Data multipart helper

private extension Data {
    mutating func appendMultipart(
        boundary: String,
        name: String,
        filename: String,
        data: Data,
        mimeType: String
    ) {
        append("--\(boundary)\r\n".data(using: .utf8)!)
        append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
        append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
        append(data)
        append("\r\n".data(using: .utf8)!)
    }

    mutating func appendMultipart(boundary: String, name: String, value: String) {
        append("--\(boundary)\r\n".data(using: .utf8)!)
        append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
        append(value.data(using: .utf8)!)
        append("\r\n".data(using: .utf8)!)
    }
}

// MARK: - API Key Resolver

/// Reads API keys injected via Xcode .xcconfig → Info.plist at build time.
/// Never hardcode secrets; the .xcconfig files must be gitignored.
enum APIConfig {
    static var openAIKey: String {
        Bundle.main.infoDictionary?["OPENAI_API_KEY"] as? String ?? ""
    }
    static var elevenLabsKey: String {
        Bundle.main.infoDictionary?["ELEVENLABS_API_KEY"] as? String ?? ""
    }
}
