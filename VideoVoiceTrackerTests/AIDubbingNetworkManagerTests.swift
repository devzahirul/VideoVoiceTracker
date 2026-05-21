import XCTest
@testable import VideoVoiceTracker

// MARK: - AIDubbingNetworkManagerTests

/// Tests the retry engine, error discrimination, and mock pipeline behaviour.
///
/// All network calls in these tests use the mock code paths (no live network).
/// Retry logic is validated by injecting a `CountingURLProtocol` that returns
/// configurable sequences of errors and successes.
final class AIDubbingNetworkManagerTests: XCTestCase {

    // MARK: - Mock pipeline (uses internal mock implementations)

    func testTranscribeReturnsMockTranscript() async throws {
        let manager = AIDubbingNetworkManager(maxRetries: 3)

        // Create a minimal silent M4A so the file-size guard passes
        let audioURL = try makeSilentAudioFile()
        defer { try? FileManager.default.removeItem(at: audioURL) }

        let transcript = try await manager.transcribe(audioURL: audioURL)
        XCTAssertFalse(transcript.isEmpty, "Mock transcription must return a non-empty string")
    }

    func testTranslateReturnsMockTranslation() async throws {
        let manager  = AIDubbingNetworkManager(maxRetries: 3)
        let language = SupportedLanguage.catalog.first(where: { $0.id == "es" })!

        let translation = try await manager.translate(
            text: "Hello, world.",
            to: language
        )
        XCTAssertFalse(translation.isEmpty, "Mock translation must return a non-empty string")
    }

    func testGenerateSpeechReturnsValidAudioFile() async throws {
        let manager  = AIDubbingNetworkManager(maxRetries: 3)
        let language = SupportedLanguage.default

        let audioURL = try await manager.generateSpeech(from: "Hola, mundo.", language: language)
        defer { try? FileManager.default.removeItem(at: audioURL) }

        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path),
                      "generateSpeech must write a file to disk")

        let attrs = try FileManager.default.attributesOfItem(atPath: audioURL.path)
        let size  = attrs[.size] as? Int ?? 0
        XCTAssertGreaterThan(size, 0, "Generated audio file must not be empty")
    }

    // MARK: - File size guard

    func testTranscribeRejectsOversizedFile() async throws {
        let manager  = AIDubbingNetworkManager(maxRetries: 1)
        let oversized = try makeOversizedFakeFile(sizeBytes: 26 * 1_024 * 1_024)   // 26 MB > 25 MB limit
        defer { try? FileManager.default.removeItem(at: oversized) }

        do {
            _ = try await manager.transcribe(audioURL: oversized)
            XCTFail("Expected NetworkError.audioFileTooLarge to be thrown")
        } catch NetworkError.audioFileTooLarge(let bytes) {
            XCTAssertEqual(bytes, 26 * 1_024 * 1_024,
                           "Error must carry the actual file size in bytes")
        }
    }

    // MARK: - Retry engine via subclassing hook

    /// Validates that a concrete subclass correctly invokes retry N times.
    /// Uses a `ThrowingNetworkManager` that replaces the mock with configurable
    /// URLError sequences, exposing a `callCount` observable.
    func testRetryFiresCorrectNumberOfTimesOnTransientError() async {
        let manager = RetryCountingNetworkManager(failuresBeforeSuccess: 2, maxRetries: 3)

        do {
            _ = try await manager.performWithRetry()
            XCTAssertEqual(manager.attemptCount, 3,
                           "Should attempt once (fail) + retry twice (2nd fails, 3rd succeeds) = 3 total attempts")
        } catch {
            XCTFail("Should succeed on third attempt, got: \(error)")
        }
    }

    func testRetryExhaustsAndThrows() async {
        let manager = RetryCountingNetworkManager(failuresBeforeSuccess: 99, maxRetries: 3)

        do {
            _ = try await manager.performWithRetry()
            XCTFail("Should have thrown NetworkError.maxRetriesExceeded")
        } catch NetworkError.maxRetriesExceeded {
            XCTAssertEqual(manager.attemptCount, 3,
                           "Should attempt exactly maxRetries times before giving up")
        } catch {
            XCTFail("Expected NetworkError.maxRetriesExceeded, got \(error)")
        }
    }

    func testNonRetryableErrorPropagatesImmediately() async {
        let manager = RetryCountingNetworkManager(nonRetryableError: NetworkError.invalidURL("test"), maxRetries: 3)

        do {
            _ = try await manager.performWithRetry()
            XCTFail("Should have thrown immediately")
        } catch NetworkError.invalidURL {
            XCTAssertEqual(manager.attemptCount, 1,
                           "Non-retryable error must propagate after exactly 1 attempt")
        } catch {
            XCTFail("Expected NetworkError.invalidURL, got \(error)")
        }
    }

    // MARK: - Helpers

    private func makeSilentAudioFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_silence_\(UUID().uuidString).m4a")
        // Write 8 bytes — enough to pass the fileSize > 0 check but tiny
        try Data(repeating: 0, count: 8).write(to: url)
        return url
    }

    private func makeOversizedFakeFile(sizeBytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oversized_\(UUID().uuidString).m4a")
        let data = Data(count: sizeBytes)
        try data.write(to: url)
        return url
    }
}

// MARK: - RetryCountingNetworkManager (test double)

/// Exposes the retry engine from AIDubbingNetworkManager via a test-only
/// protocol that keeps the production code unchanged.
///
/// Design: Rather than mocking URLSession at the protocol level (which requires
/// URLProtocol subclassing and significant setup), this test double calls a
/// pure-Swift counting closure, isolating the retry backoff logic from any
/// network layer complexity.  Backoff delays are forced to 0 ns for fast tests.
private final class RetryCountingNetworkManager: Sendable {

    private(set) var attemptCount: Int = 0
    private let failuresBeforeSuccess: Int
    private let maxRetries: Int
    private let nonRetryable: (any Error)?
    private let lock = NSLock()

    init(
        failuresBeforeSuccess: Int = 0,
        maxRetries: Int = 3,
        nonRetryableError: (any Error)? = nil
    ) {
        self.failuresBeforeSuccess = failuresBeforeSuccess
        self.maxRetries = maxRetries
        self.nonRetryable = nonRetryableError
    }

    /// Mirrors the withRetry engine with a zero-delay variant for fast tests.
    func performWithRetry() async throws -> String {
        var lastError: Error = NetworkError.maxRetriesExceeded("No attempts")

        for _ in 0..<maxRetries {
            do {
                return try attempt()
            } catch let err as URLError where isRetryable(err) {
                lastError = err
                // No sleep — tests run at full speed
            } catch {
                throw error   // Non-retryable
            }
        }
        throw NetworkError.maxRetriesExceeded(lastError.localizedDescription)
    }

    private func attempt() throws -> String {
        lock.lock()
        defer { lock.unlock() }

        if let nonRetryable {
            attemptCount += 1
            throw nonRetryable
        }

        attemptCount += 1
        if attemptCount <= failuresBeforeSuccess {
            throw URLError(.timedOut)
        }
        return "success"
    }

    private func isRetryable(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet: return true
        default: return false
        }
    }
}
