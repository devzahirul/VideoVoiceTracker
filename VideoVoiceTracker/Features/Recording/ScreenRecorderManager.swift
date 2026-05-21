import Foundation
import ReplayKit
import AVFoundation

// MARK: - RecordingSession

/// Non-actor helper that owns an AVAssetWriter and receives CMSampleBuffers
/// from RPScreenRecorder's capture handler.
///
/// Marked @unchecked Sendable because it uses NSLock to serialise all
/// mutations — callers may pass it across concurrency domains safely.
private final class RecordingSession: @unchecked Sendable {

    let outputURL: URL

    private let writer:      AVAssetWriter
    private let videoInput:  AVAssetWriterInput
    private let audioInput:  AVAssetWriterInput
    private let lock =       NSLock()
    private var hasStarted = false

    init(outputURL: URL) throws {
        self.outputURL = outputURL
        writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)

        // Video: H.264 at device native resolution × scale factor
        let scale  = UIScreen.main.scale
        let bounds = UIScreen.main.bounds
        let videoSettings: [String: Any] = [
            AVVideoCodecKey:  AVVideoCodecType.h264,
            AVVideoWidthKey:  Int(bounds.width  * scale),
            AVVideoHeightKey: Int(bounds.height * scale),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 4_000_000,          // 4 Mbps — quality/size balance
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true

        // Audio: AAC stereo 128 kbps
        let audioSettings: [String: Any] = [
            AVFormatIDKey:          kAudioFormatMPEG4AAC,
            AVSampleRateKey:        44_100,
            AVNumberOfChannelsKey:  2,
            AVEncoderBitRateKey:    128_000,
        ]
        audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = true

        writer.add(videoInput)
        writer.add(audioInput)
    }

    /// Thread-safe sample-buffer append. Safe to call from the RPScreenRecorder
    /// capture handler which runs on an arbitrary background thread.
    func append(_ sampleBuffer: CMSampleBuffer, type: RPSampleBufferType) {
        lock.lock()
        defer { lock.unlock() }

        guard writer.status == .unknown || writer.status == .writing else { return }

        if !hasStarted {
            writer.startWriting()
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            hasStarted = true
        }

        switch type {
        case .video:
            if videoInput.isReadyForMoreMediaData { videoInput.append(sampleBuffer) }
        case .audioApp:
            if audioInput.isReadyForMoreMediaData { audioInput.append(sampleBuffer) }
        default:
            break  // Ignore microphone — screen recordings use app audio only
        }
    }

    /// Marks inputs as finished and awaits AVAssetWriter completion.
    func finish() async throws {
        videoInput.markAsFinished()
        audioInput.markAsFinished()

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.writer.finishWriting {
                if self.writer.status == .completed {
                    cont.resume()
                } else {
                    let err = self.writer.error
                        ?? RecordingError.writerSetupFailed("Writer finished in unexpected state")
                    cont.resume(throwing: err)
                }
            }
        }
    }

    func cancel() {
        writer.cancelWriting()
    }
}

// MARK: - ScreenRecorderManager

/// Actor that owns the RPScreenRecorder lifecycle and serialises all start/stop state.
///
/// Design: The RPScreenRecorder sample-buffer callback is synchronous and runs on a
/// background thread. Rather than bridging every buffer to the actor (which would
/// serialise each append through the actor's executor and add latency), we hand the
/// non-actor `RecordingSession` helper to the callback directly.  The actor only
/// manages the *lifecycle* transitions (start / stop / cleanup).
actor ScreenRecorderManager {

    private let recorder = RPScreenRecorder.shared()
    private var currentSession: RecordingSession?

    // MARK: - Public Interface

    var isAvailable: Bool { recorder.isAvailable }
    var isRecording:  Bool { recorder.isRecording }

    /// Starts a screen capture session.  Throws `RecordingError.notAvailable` if
    /// ReplayKit is unavailable (e.g. on Simulator with no entitlement).
    func startRecording() async throws {
        guard recorder.isAvailable else { throw RecordingError.notAvailable }
        guard !recorder.isRecording else { throw RecordingError.alreadyRecording }

        cleanupCurrentSession()

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("screen_\(UUID().uuidString).mp4")

        let session = try RecordingSession(outputURL: outputURL)
        currentSession = session

        // Bridge the completionHandler to async/await via a continuation.
        // The capture handler is called on a background thread for each buffer — it
        // bypasses the actor and calls session.append() which has its own NSLock.
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            recorder.startCapture(handler: { [session] sampleBuffer, type, error in
                if let error {
                    // Sample-level errors are non-fatal — log and keep recording.
                    print("[ScreenRecorderManager] Non-fatal sample error: \(error.localizedDescription)")
                    return
                }
                session.append(sampleBuffer, type: type)
            }, completionHandler: { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            })
        }
    }

    /// Stops the current capture and finalises the output file.
    /// Returns the URL to the recorded `.mp4`.
    func stopRecording() async throws -> URL {
        guard recorder.isRecording, let session = currentSession else {
            throw RecordingError.notRecording
        }

        // Stop RPScreenRecorder first, then finalise the writer
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            recorder.stopCapture { error in
                if let error { cont.resume(throwing: error) }
                else         { cont.resume() }
            }
        }

        try await session.finish()
        return session.outputURL
    }

    // MARK: - Private

    private func cleanupCurrentSession() {
        guard let session = currentSession else { return }
        session.cancel()
        try? FileManager.default.removeItem(at: session.outputURL)
        currentSession = nil
    }
}
