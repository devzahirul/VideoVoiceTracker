import SwiftUI
import AVFoundation
import Observation

// MARK: - VideoTrimmerViewModel

/// @MainActor @Observable ViewModel that drives VideoTrimmerView.
///
/// Owns a single AVPlayer instance whose reference never changes after `load()`,
/// enabling idempotent UIViewControllerRepresentable updates.  All AVFoundation
/// calls that can block (asset loading, thumbnail generation) run on detached tasks.
@Observable
@MainActor
final class VideoTrimmerViewModel {

    // MARK: - Published state (all mutations are @MainActor-safe via @Observable)

    var player:         AVPlayer = AVPlayer()
    var duration:       CMTime   = .zero
    var currentTime:    CMTime   = .zero
    var isPlaying:      Bool     = false

    /// Thumbnail CGImages keyed by slot index 0..<thumbnailCount
    var thumbnails:     [Int: CGImage] = [:]
    var thumbnailCount: Int = 10

    var isLoadingAsset:   Bool  = false
    var isProcessingTrim: Bool  = false
    var trimError:        Error? = nil

    // MARK: - Trim handles (normalised [0, 1])

    /// Left handle position; always < `endFraction`.
    var startFraction: Double = 0.0

    /// Right handle position; always > `startFraction`.
    var endFraction: Double = 1.0

    /// Captured at gesture-start to compute cumulative drag deltas correctly.
    /// Without these, rapid swipes accumulate floating-point error.
    var startFractionAtGestureStart: Double = 0.0
    var endFractionAtGestureStart:   Double = 1.0

    // MARK: - Computed CMTime values

    var startTime: CMTime {
        clamped(seconds: startFraction * CMTimeGetSeconds(duration))
    }

    var endTime: CMTime {
        clamped(seconds: endFraction * CMTimeGetSeconds(duration))
    }

    var trimDuration: CMTime {
        CMTimeSubtract(endTime, startTime)
    }

    // MARK: - Dependencies

    let processingEngine: MediaProcessingEngine

    // MARK: - Private

    private var asset:              AVAsset?
    private var timeObserverToken:  Any?
    private var seekTask:           Task<Void, Never>?
    private var thumbnailTask:      Task<Void, Never>?
    private var imageGenerator:     AVAssetImageGenerator?

    // MARK: - Init / Deinit

    init(processingEngine: MediaProcessingEngine) {
        self.processingEngine = processingEngine
    }

    deinit {
        // Removing the observer requires the original token and must be balanced
        // with the exact player instance that added it.
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
        }
    }

    // MARK: - Public Methods

    /// Loads `videoURL` into the player and generates thumbnails.
    func load(videoURL: URL) async {
        isLoadingAsset = true
        defer { isLoadingAsset = false }

        trimError = nil
        let asset = AVURLAsset(url: videoURL)
        self.asset = asset

        do {
            let d = try await asset.load(.duration)
            duration = d
        } catch {
            trimError = error
            return
        }

        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        startFraction = 0.0
        endFraction   = 1.0

        setupPeriodicTimeObserver()
        await generateThumbnails(count: thumbnailCount)
    }

    // MARK: - Playback

    func togglePlayback() {
        if isPlaying {
            player.pause()
        } else {
            // Rewind to trim start if at or past trim end
            if CMTimeCompare(currentTime, endTime) >= 0 {
                seek(toFraction: startFraction)
            }
            player.play()
        }
        isPlaying = player.rate != 0
    }

    // MARK: - Scrubbing

    /// Debounced seek — cancels any in-flight seek before issuing a new one.
    /// The 16 ms delay coalesces rapid slider updates into one AVPlayer.seek() call.
    func seek(toFraction fraction: Double) {
        seekTask?.cancel()
        let targetTime = clamped(seconds: fraction * CMTimeGetSeconds(duration))
        seekTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 16_000_000)   // ~1 frame @ 60 fps
            guard !Task.isCancelled else { return }
            await self.player.seek(
                to: targetTime,
                toleranceBefore: .zero,
                toleranceAfter:  .zero
            )
        }
    }

    // MARK: - Trim handle updates

    /// Updates the left handle, clamping to prevent overlap with the right handle.
    func updateTrimStart(fraction: Double) {
        startFraction = max(0.0, min(fraction, endFraction - 0.01))
        seek(toFraction: startFraction)
    }

    /// Updates the right handle, clamping to prevent overlap with the left handle.
    func updateTrimEnd(fraction: Double) {
        endFraction = min(1.0, max(fraction, startFraction + 0.01))
        seek(toFraction: endFraction)
    }

    /// Snapshots both fractions at drag-gesture start.
    /// Must be called in `DragGesture.onChanged` before the first translation is applied.
    func captureGestureStart() {
        startFractionAtGestureStart = startFraction
        endFractionAtGestureStart   = endFraction
    }

    // MARK: - Export

    /// Trims the loaded asset to [startTime, endTime] via MediaProcessingEngine.
    func exportTrimmed() async throws -> URL {
        guard let asset else {
            throw MediaProcessingError.exportFailed("No asset loaded")
        }
        guard let trimRange = TrimRange(start: startTime, end: endTime) else {
            throw MediaProcessingError.exportFailed(
                "Trim window must be at least 1 second (got \(String(format: "%.1f", CMTimeGetSeconds(trimDuration))) s)"
            )
        }
        isProcessingTrim = true
        defer { isProcessingTrim = false }

        return try await processingEngine.trimVideo(asset: asset, trimRange: trimRange)
    }

    // MARK: - Thumbnails

    func generateThumbnails(count: Int) async {
        thumbnailTask?.cancel()
        thumbnails.removeAll()
        guard let asset else { return }

        let durationSecs = CMTimeGetSeconds(duration)
        guard durationSecs > 0, count > 1 else { return }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 120, height: 68)   // 16:9 thumbnail
        // Tolerances of 100 ms give the generator flexibility without visible stutter.
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter  = CMTime(seconds: 0.1, preferredTimescale: 600)
        imageGenerator = generator

        thumbnailTask = Task {
            let step = durationSecs / Double(count - 1)
            await withTaskGroup(of: (Int, CGImage?).self) { group in
                for i in 0..<count {
                    let t     = CMTime(seconds: Double(i) * step, preferredTimescale: 600)
                    let index = i
                    group.addTask { [weak generator] in
                        guard !Task.isCancelled, let generator else { return (index, nil) }
                        // AVAssetImageGenerator.image(at:) is the iOS 16+ async API.
                        let image = try? await generator.image(at: t).image
                        return (index, image)
                    }
                }
                for await (index, image) in group {
                    guard !Task.isCancelled else { break }
                    if let image { thumbnails[index] = image }
                }
            }
        }
        await thumbnailTask?.value
    }

    // MARK: - Private Helpers

    private func setupPeriodicTimeObserver() {
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }

        let interval = CMTime(value: 1, timescale: 30)   // 30 Hz UI refresh
        timeObserverToken = player.addPeriodicTimeObserver(
            forInterval: interval,
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            self.currentTime = time
            self.isPlaying   = self.player.rate != 0

            // Auto-pause when playhead reaches trim end
            if CMTimeCompare(time, self.endTime) >= 0, self.isPlaying {
                self.player.pause()
                self.isPlaying = false
            }
        }
    }

    /// Converts seconds to a CMTime with timescale 600, clamped to [0, duration].
    private func clamped(seconds: Double) -> CMTime {
        let s = max(0.0, min(seconds, CMTimeGetSeconds(duration)))
        return CMTime(seconds: s, preferredTimescale: 600)
    }
}
