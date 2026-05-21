import SwiftUI
import Observation

// MARK: - DubbingViewModel

/// @MainActor @Observable coordinator for the five-stage AI dubbing pipeline.
///
/// Each pipeline stage updates `phase`, which drives both the step-progress UI
/// and the overall ProgressView. Cancellation via `cancel()` propagates through
/// Swift Concurrency's cooperative mechanism — all awaited actor methods check
/// `Task.isCancelled` automatically on suspension points.
@Observable
@MainActor
final class DubbingViewModel {

    // MARK: - Published state

    var phase:          ProcessingPhase = .idle
    var transcript:     String = ""
    var translatedText: String = ""
    var processingError: Error?

    /// Per-step export progress [0, 1] for the merge step's determinate indicator.
    var mergeProgress: Float = 0

    // MARK: - Dependencies

    private let engine:  MediaProcessingEngine
    private let network: AIDubbingNetworkManager

    // MARK: - Private

    private var pipelineTask: Task<Void, Never>?

    // MARK: - Init

    init(engine: MediaProcessingEngine, network: AIDubbingNetworkManager) {
        self.engine  = engine
        self.network = network
    }

    // MARK: - Public Methods

    /// Starts the full dubbing pipeline for the given trimmed video.
    /// Cancels any currently-running pipeline before starting a new one.
    func startDubbing(trimmedVideoURL: URL, language: SupportedLanguage) {
        pipelineTask?.cancel()
        transcript      = ""
        translatedText  = ""
        processingError = nil
        mergeProgress   = 0

        pipelineTask = Task { [weak self] in
            guard let self else { return }
            await self.runPipeline(videoURL: trimmedVideoURL, language: language)
        }
    }

    func cancel() {
        pipelineTask?.cancel()
        pipelineTask = nil
        phase = .idle
    }

    // MARK: - Pipeline

    /// Sequential five-stage pipeline.  Stages 1–4 have a hard data dependency
    /// (each stage's output feeds the next), so they run in series.  A future
    /// multi-language variant would parallelise stages 3–4 via TaskGroup.
    private func runPipeline(videoURL: URL, language: SupportedLanguage) async {
        do {
            // ── Stage 1: Extract audio ────────────────────────────────────
            phase = .extractingAudio
            let audioURL = try await engine.extractAudio(from: videoURL)
            try Task.checkCancellation()

            // ── Stage 2: Transcribe (Whisper) ─────────────────────────────
            phase = .transcribing
            transcript = try await network.transcribe(audioURL: audioURL)
            try Task.checkCancellation()

            // ── Stage 3: Translate (GPT-4o) ───────────────────────────────
            phase = .translating
            translatedText = try await network.translate(text: transcript, to: language)
            try Task.checkCancellation()

            // ── Stage 4: Generate speech (ElevenLabs) ─────────────────────
            phase = .generatingSpeech
            let dubbedAudioURL = try await network.generateSpeech(
                from: translatedText,
                language: language
            )
            try Task.checkCancellation()

            // ── Stage 5: Merge video + dubbed audio ────────────────────────
            phase = .mergingTracks
            let finalURL = try await engine.mergeVideoWithAudio(
                videoURL: videoURL,
                audioURL: dubbedAudioURL,
                onProgress: { [weak self] progress in
                    // The callback fires on an arbitrary thread — hop to MainActor.
                    Task { @MainActor [weak self] in
                        self?.mergeProgress = progress
                    }
                }
            )
            try Task.checkCancellation()

            // ── Done ────────────────────────────────────────────────────────
            phase = .completed(finalURL)

        } catch is CancellationError {
            phase = .idle

        } catch {
            processingError = error
            phase = .failed(error)
        }
    }
}
