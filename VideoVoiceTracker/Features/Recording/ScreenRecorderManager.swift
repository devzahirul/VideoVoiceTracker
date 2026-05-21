import Foundation
import ReplayKit

// MARK: - ScreenRecorderManager
//
// Extension-based recording architecture:
//
//   ┌─────────────────────┐     App Group UserDefaults     ┌──────────────────────────┐
//   │   Host App          │◀──── state: idle/started/ ─────│  BroadcastUploadExtension │
//   │  (this file)        │      finished/failed            │  (SampleHandler.swift)    │
//   │                     │                                 │                           │
//   │  RPSystemBroadcast  │     App Group container MP4     │  AVAssetWriter            │
//   │  PickerView trigger │◀──── current_recording.mp4 ────│  writes video + audio     │
//   └─────────────────────┘                                 └──────────────────────────┘
//
// Why an extension?
//   RPScreenRecorder.startCapture() records only the HOST app's own screen.
//   Recording the FULL device screen (including other apps, Control Centre,
//   notifications) requires an RPBroadcastSampleHandler running in a Broadcast
//   Upload Extension process.  The extension receives raw CMSampleBuffers for
//   every pixel of every app on screen.
//
// Flow:
//   1. RecordingView embeds RPSystemBroadcastPickerView (a UIButton subclass).
//   2. User taps it → iOS presents the system broadcast picker.
//   3. User selects "VideoVoiceTracker" → iOS starts BroadcastUploadExtension.
//   4. SampleHandler.broadcastStarted() creates the AVAssetWriter, signals .started.
//   5. ScreenRecorderManager.monitorState() yields .started to RecordingView.
//   6. User stops via Control Centre long-press → SampleHandler.broadcastFinished()
//      finalises the writer and signals .finished.
//   7. ScreenRecorderManager.monitorState() yields .finished; host app reads MP4.

actor ScreenRecorderManager {

    // MARK: - Public Interface

    /// An AsyncStream that emits every state change written by the extension.
    /// Yields only on *changes* — equal consecutive states are suppressed.
    /// The stream never finishes naturally; cancel the consuming Task to stop it.
    func monitorState() -> AsyncStream<BroadcastRecordingState> {
        AsyncStream { continuation in
            let task = Task { [weak self] in
                guard let self else { return }
                var lastState = BroadcastConfig.readState()

                while !Task.isCancelled {
                    let current = BroadcastConfig.readState()
                    if current != lastState {
                        continuation.yield(current)
                        lastState = current
                    }
                    // 300 ms poll — fast enough for responsive UI, cheap enough
                    // to run continuously without meaningful battery impact.
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Returns the URL where the extension writes its output, or nil if the
    /// App Group container is not accessible (e.g. entitlement missing in dev).
    var outputURL: URL? { BroadcastConfig.outputURL }

    /// Resets shared state and removes any leftover recording from a previous session.
    /// Call this before showing RecordingView so a stale "finished" flag is not
    /// misread as the result of the current session.
    func prepareForNewRecording() {
        BroadcastConfig.writeState(.idle)
        if let url = BroadcastConfig.outputURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Programmatically stops the active broadcast.
    /// This is a courtesy method — the user can also stop via Control Centre.
    /// Safe to call even if no broadcast is active (RPBroadcastController
    /// silently ignores the call in that case).
    func stopBroadcast(controller: RPBroadcastController) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            controller.finishBroadcast { _ in
                cont.resume()
            }
        }
    }
}
