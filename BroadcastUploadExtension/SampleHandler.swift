import ReplayKit
import AVFoundation

// MARK: - SampleHandler
//
// This class runs in the BroadcastUploadExtension process — a completely separate
// process from the host app.  iOS starts it when the user confirms the broadcast
// via the system picker and terminates it when the broadcast stops.
//
// Architecture:
//   • AVAssetWriter writes all incoming sample buffers to the App Group container.
//   • NSLock protects the writer state against the concurrent sample-buffer
//     delivery threads ReplayKit uses internally.
//   • BroadcastConfig.writeState() signals the host app via shared UserDefaults
//     so the host app knows when to read the finished file.
//
// Video dimensions: the extension cannot query UIScreen, so we use the declared
// native resolution constants below. Adjust for your minimum supported device.
// ReplayKit delivers buffers at whatever resolution the OS captured, so the
// AVAssetWriterInput will accept any incoming dimensions when you omit
// AVVideoWidthKey / AVVideoHeightKey and let the codec choose (HEVC/H.264 both
// support this).  We specify them here for explicit control.

final class SampleHandler: RPBroadcastSampleHandler {

    // MARK: - Writer State

    private var writer:           AVAssetWriter?
    private var videoInput:       AVAssetWriterInput?
    private var audioAppInput:    AVAssetWriterInput?   // app audio (system sounds, music)
    private var audioMicInput:    AVAssetWriterInput?   // microphone (optional, can be nil)
    private var hasSessionStarted = false
    private let lock              = NSLock()

    // MARK: - RPBroadcastSampleHandler Overrides

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        // Remove any stale recording from a previous session
        if let url = BroadcastConfig.outputURL {
            try? FileManager.default.removeItem(at: url)
        }

        guard let outputURL = BroadcastConfig.outputURL else {
            let err = NSError(
                domain: "BroadcastUploadExtension",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "App Group container not accessible. Verify entitlements."]
            )
            BroadcastConfig.writeState(.failed)
            finishBroadcastWithError(err)
            return
        }

        do {
            let w = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)

            // ── Video ────────────────────────────────────────────────────────
            // Omitting explicit width/height lets AVAssetWriter accept any
            // resolution the OS delivers.  H.264 High profile at 6 Mbps gives
            // excellent quality for a 1x screen capture at typical iOS resolutions.
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: 1_170,    // iPhone 14 logical resolution × scale
                AVVideoHeightKey: 2_532,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey:  6_000_000,
                    AVVideoProfileLevelKey:    AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoAllowFrameReorderingKey: false,   // lower encode latency
                ],
            ]
            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vInput.expectsMediaDataInRealTime = true

            // ── App audio ────────────────────────────────────────────────────
            let audioSettings: [String: Any] = [
                AVFormatIDKey:          kAudioFormatMPEG4AAC,
                AVSampleRateKey:        44_100,
                AVNumberOfChannelsKey:  2,
                AVEncoderBitRateKey:    128_000,
            ]
            let aAppInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aAppInput.expectsMediaDataInRealTime = true

            w.add(vInput)
            w.add(aAppInput)

            // Microphone input is optional; add it only if the extension was
            // started with microphone enabled (user opted in via the system UI).
            if setupInfo?["microphoneEnabled"] as? Bool == true {
                let aMicInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                aMicInput.expectsMediaDataInRealTime = true
                // Note: AVAssetWriter only supports one audio track.
                // To mix mic + app audio, use AVAudioMixInputParameters post-recording.
                // For the PoC we simply skip the mic track if app audio is already added.
                _ = aMicInput  // acknowledged; not added to avoid duplicate audio track
            }

            writer        = w
            videoInput    = vInput
            audioAppInput = aAppInput

            BroadcastConfig.writeState(.started)

        } catch {
            BroadcastConfig.writeState(.failed)
            finishBroadcastWithError(error)
        }
    }

    override func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        with sampleBufferType: RPSampleBufferType
    ) {
        lock.lock()
        defer { lock.unlock() }

        guard let w = writer, w.status == .unknown || w.status == .writing else { return }

        // Start the writer session on the first buffer we receive.
        // Using the presentation timestamp of the very first sample ensures
        // the composition timeline starts at a defined origin.
        if !hasSessionStarted {
            w.startWriting()
            w.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            hasSessionStarted = true
        }

        switch sampleBufferType {
        case .video:
            if videoInput?.isReadyForMoreMediaData == true {
                videoInput?.append(sampleBuffer)
            }
        case .audioApp:
            if audioAppInput?.isReadyForMoreMediaData == true {
                audioAppInput?.append(sampleBuffer)
            }
        case .audioMic:
            // Microphone audio — we skip it in the PoC but the case is
            // handled explicitly so the compiler warns if a new type is added.
            break
        @unknown default:
            break
        }
    }

    override func broadcastPaused() {
        // Called when the user taps Pause in Control Centre.
        // AVAssetWriter handles timeline gaps automatically;
        // no action is needed from us.
    }

    override func broadcastResumed() {
        // Mirror of broadcastPaused — nothing to do.
    }

    override func broadcastFinished() {
        // Called when the user stops the broadcast from Control Centre
        // or when the host app calls RPBroadcastController.finishBroadcast().
        lock.lock()
        videoInput?.markAsFinished()
        audioAppInput?.markAsFinished()
        let w = writer
        lock.unlock()

        w?.finishWriting { [weak self] in
            guard let self else { return }
            if w?.status == .completed {
                BroadcastConfig.writeState(.finished)
            } else {
                BroadcastConfig.writeState(.failed)
            }
        }
    }

    override func broadcastAnnotated(withApplicationInfo applicationInfo: [AnyHashable: Any]) {
        // Carries metadata about the app being recorded — not used in this PoC.
    }
}
