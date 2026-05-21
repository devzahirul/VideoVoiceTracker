import Foundation
import AVFoundation

// MARK: - MediaProcessingEngine

/// Actor-isolated engine for all AVFoundation composition and export operations.
///
/// The actor guarantee serialises every AVMutableComposition mutation and every
/// AVAssetExportSession lifecycle call, eliminating any data race on shared state.
/// Temporary files are tracked internally and swept by `cleanup()` or on `deinit`.
actor MediaProcessingEngine {

    // MARK: - Temp-file tracking

    private var managedTempFiles: Set<URL> = []

    deinit {
        for url in managedTempFiles {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Public Interface

    /// Trims `asset` to `trimRange` and writes an H.264/AAC `.mp4` to a managed temp URL.
    ///
    /// - Parameter onProgress: Called on an arbitrary thread with values in [0, 1].
    ///                          Forward updates to `@MainActor` inside the closure.
    func trimVideo(
        asset: AVAsset,
        trimRange: TrimRange,
        onProgress: (@Sendable (Float) -> Void)? = nil
    ) async throws -> URL {

        // Load video and audio tracks concurrently
        async let videoTracksFuture = asset.loadTracks(withMediaType: .video)
        async let audioTracksFuture = asset.loadTracks(withMediaType: .audio)
        let (videoTracks, audioTracks) = try await (videoTracksFuture, audioTracksFuture)

        guard let sourceVideoTrack = videoTracks.first else {
            throw MediaProcessingError.noVideoTrack
        }

        let sourceRange = CMTimeRange(start: trimRange.start, end: trimRange.end)
        let composition = AVMutableComposition()

        // Video track
        guard let compVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw MediaProcessingError.compositionFailed("Could not add video track")
        }
        try compVideoTrack.insertTimeRange(sourceRange, of: sourceVideoTrack, at: .zero)

        // Preserve device orientation — critical for portrait screen recordings
        let preferredTransform = try await sourceVideoTrack.load(.preferredTransform)
        compVideoTrack.preferredTransform = preferredTransform

        // Audio track (optional — some recordings have no app audio)
        if let sourceAudioTrack = audioTracks.first,
           let compAudioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
           ) {
            try compAudioTrack.insertTimeRange(sourceRange, of: sourceAudioTrack, at: .zero)
        }

        let outputURL = makeTempURL(suffix: "_trimmed.mp4")
        try await runExport(
            composition: composition,
            to: outputURL,
            preset: AVAssetExportPresetHighestQuality,
            fileType: .mp4,
            onProgress: onProgress
        )
        return outputURL
    }

    /// Extracts the audio-only stream from `videoURL` and writes it as a `.m4a` temp file.
    func extractAudio(from videoURL: URL) async throws -> URL {
        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            throw MediaProcessingError.fileNotFound(videoURL.lastPathComponent)
        }

        let asset = AVURLAsset(url: videoURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let sourceAudioTrack = audioTracks.first else {
            throw MediaProcessingError.noAudioTrack
        }

        let duration  = try await asset.load(.duration)
        let fullRange = CMTimeRange(start: .zero, duration: duration)

        let composition = AVMutableComposition()
        guard let compAudioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw MediaProcessingError.compositionFailed("Could not add audio track for extraction")
        }
        try compAudioTrack.insertTimeRange(fullRange, of: sourceAudioTrack, at: .zero)

        let outputURL = makeTempURL(suffix: "_audio.m4a")
        try await runExport(
            composition: composition,
            to: outputURL,
            preset: AVAssetExportPresetAppleM4A,
            fileType: .m4a,
            onProgress: nil
        )
        return outputURL
    }

    /// Splices the dubbed audio into the (audio-stripped) trimmed video.
    ///
    /// Duration mismatch is resolved with a three-tier strategy:
    ///   • |drift| ≤ 30 % → time-scale the audio segment to fit video exactly.
    ///   • audio shorter by > 30 % → insert as-is; silence pads the tail.
    ///   • audio longer  by > 30 % → hard-clamp audio to video duration.
    func mergeVideoWithAudio(
        videoURL: URL,
        audioURL: URL,
        onProgress: (@Sendable (Float) -> Void)? = nil
    ) async throws -> URL {

        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            throw MediaProcessingError.fileNotFound(videoURL.lastPathComponent)
        }
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            throw MediaProcessingError.fileNotFound(audioURL.lastPathComponent)
        }

        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)

        // Load all required properties concurrently
        async let videoTracksFuture    = videoAsset.loadTracks(withMediaType: .video)
        async let audioTracksFuture    = audioAsset.loadTracks(withMediaType: .audio)
        async let videoDurationFuture  = videoAsset.load(.duration)
        async let audioDurationFuture  = audioAsset.load(.duration)

        let (vTracks, aTracks, vDuration, aDuration) =
            try await (videoTracksFuture, audioTracksFuture, videoDurationFuture, audioDurationFuture)

        guard let sourceVideoTrack = vTracks.first else {
            throw MediaProcessingError.noVideoTrack
        }
        guard let sourceAudioTrack = aTracks.first else {
            throw MediaProcessingError.noAudioTrack
        }

        let composition = AVMutableComposition()

        // --- Video track (original audio intentionally omitted) ---
        guard let compVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw MediaProcessingError.compositionFailed("Could not add video track to merge composition")
        }
        try compVideoTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: vDuration),
            of: sourceVideoTrack,
            at: .zero
        )
        let preferredTransform = try await sourceVideoTrack.load(.preferredTransform)
        compVideoTrack.preferredTransform = preferredTransform

        // --- Dubbed audio track with drift correction ---
        guard let compAudioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw MediaProcessingError.compositionFailed("Could not add audio track to merge composition")
        }

        try insertAudioHandlingDrift(
            sourceAudioTrack:     sourceAudioTrack,
            compositionAudioTrack: compAudioTrack,
            audioDuration:        aDuration,
            videoDuration:        vDuration
        )

        let outputURL = makeTempURL(suffix: "_dubbed.mp4")
        try await runExport(
            composition: composition,
            to: outputURL,
            preset: AVAssetExportPresetHighestQuality,
            fileType: .mp4,
            onProgress: onProgress
        )
        return outputURL
    }

    /// Deletes all temp files created during the current session.
    func cleanup() {
        for url in managedTempFiles {
            try? FileManager.default.removeItem(at: url)
        }
        managedTempFiles.removeAll()
    }

    // MARK: - Private Helpers

    private func makeTempURL(suffix: String) -> URL {
        let filename = UUID().uuidString + suffix
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        managedTempFiles.insert(url)
        return url
    }

    /// Applies the three-tier drift strategy and populates `compositionAudioTrack`.
    private func insertAudioHandlingDrift(
        sourceAudioTrack:      AVAssetTrack,
        compositionAudioTrack: AVMutableCompositionTrack,
        audioDuration:         CMTime,
        videoDuration:         CMTime
    ) throws {
        let videoSecs = CMTimeGetSeconds(videoDuration)
        let audioSecs = CMTimeGetSeconds(audioDuration)
        guard videoSecs > 0 else { return }

        let driftRatio = audioSecs / videoSecs

        if abs(driftRatio - 1.0) <= 0.30 {
            // ±30%: insert full audio, then time-scale to video duration.
            // scaleTimeRange adjusts playback tempo — the audio codec handles pitch correction.
            let audioRange = CMTimeRange(start: .zero, duration: audioDuration)
            try compositionAudioTrack.insertTimeRange(audioRange, of: sourceAudioTrack, at: .zero)
            compositionAudioTrack.scaleTimeRange(
                CMTimeRange(start: .zero, duration: audioDuration),
                toDuration: videoDuration
            )

        } else if audioDuration < videoDuration {
            // Audio is much shorter: insert as-is, then pad tail with digital silence.
            // insertEmptyTimeRange writes zero-valued samples — listeners hear silence, not a glitch.
            let audioRange   = CMTimeRange(start: .zero, duration: audioDuration)
            let silenceRange = CMTimeRange(
                start:    audioDuration,
                duration: CMTimeSubtract(videoDuration, audioDuration)
            )
            try compositionAudioTrack.insertTimeRange(audioRange, of: sourceAudioTrack, at: .zero)
            compositionAudioTrack.insertEmptyTimeRange(silenceRange)

        } else {
            // Audio is much longer: hard-clamp to video boundary.
            let clampedRange = CMTimeRange(start: .zero, duration: videoDuration)
            try compositionAudioTrack.insertTimeRange(clampedRange, of: sourceAudioTrack, at: .zero)
        }
    }

    /// Exports a composition with full Task-cancellation forwarding to `AVAssetExportSession`.
    ///
    /// Uses `withTaskCancellationHandler` so that cancelling the parent Task immediately
    /// calls `session.cancelExport()` rather than letting the session run to completion.
    private func runExport(
        composition: AVMutableComposition,
        to outputURL: URL,
        preset: String,
        fileType: AVFileType,
        onProgress: (@Sendable (Float) -> Void)?
    ) async throws {
        guard let session = AVAssetExportSession(asset: composition, presetName: preset) else {
            throw MediaProcessingError.exportSessionCreationFailed
        }

        // Remove any stale output file so the session does not fail with "file already exists"
        try? FileManager.default.removeItem(at: outputURL)

        session.outputURL      = outputURL
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = true

        // Spin a low-priority task to forward export progress to callers
        let progressTask: Task<Void, Never>? = onProgress.map { callback in
            Task.detached(priority: .utility) {
                while !Task.isCancelled {
                    callback(session.progress)
                    try? await Task.sleep(nanoseconds: 100_000_000)  // 100 ms poll
                }
            }
        }
        defer { progressTask?.cancel() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                session.exportAsynchronously {
                    switch session.status {
                    case .completed:
                        cont.resume()
                    case .failed:
                        let err = session.error
                            ?? MediaProcessingError.exportFailed("Unknown AVAssetExportSession failure")
                        cont.resume(throwing: err)
                    case .cancelled:
                        cont.resume(throwing: MediaProcessingError.exportCancelled)
                    default:
                        cont.resume(throwing: MediaProcessingError.exportFailed(
                            "Unexpected export status \(session.status.rawValue)"
                        ))
                    }
                }
            }
        } onCancel: {
            session.cancelExport()
        }
    }
}
