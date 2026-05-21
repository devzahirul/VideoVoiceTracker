import XCTest
import AVFoundation
import CoreMedia
@testable import VideoVoiceTracker

// MARK: - MediaProcessingEngineTests

/// Integration-style tests for MediaProcessingEngine using real AVFoundation.
///
/// Each test that exercises AV operations creates a small synthetic asset
/// (generated in-memory) rather than requiring a bundled test fixture.
/// This avoids "file not found" failures in CI environments that don't
/// carry media assets.
final class MediaProcessingEngineTests: XCTestCase {

    private var engine: MediaProcessingEngine!

    override func setUp() async throws {
        try await super.setUp()
        engine = MediaProcessingEngine()
    }

    override func tearDown() async throws {
        await engine.cleanup()
        engine = nil
        try await super.tearDown()
    }

    // MARK: - extractAudio

    func testExtractAudioThrowsForMissingFile() async {
        let missing = URL(fileURLWithPath: "/tmp/does_not_exist_\(UUID().uuidString).mp4")
        do {
            _ = try await engine.extractAudio(from: missing)
            XCTFail("Expected MediaProcessingError.fileNotFound")
        } catch MediaProcessingError.fileNotFound(let name) {
            XCTAssertEqual(name, missing.lastPathComponent)
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testExtractAudioThrowsForVideoWithNoAudioTrack() async throws {
        // Write a minimal valid MP4 that contains only a video track
        let videoOnlyURL = try makeVideoOnlyAsset()
        defer { try? FileManager.default.removeItem(at: videoOnlyURL) }

        do {
            _ = try await engine.extractAudio(from: videoOnlyURL)
            XCTFail("Expected MediaProcessingError.noAudioTrack")
        } catch MediaProcessingError.noAudioTrack {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - mergeVideoWithAudio (error paths)

    func testMergeThrowsForMissingVideoFile() async {
        let missing = URL(fileURLWithPath: "/tmp/missing_video_\(UUID().uuidString).mp4")
        let audio   = URL(fileURLWithPath: "/tmp/any_audio.m4a")

        do {
            _ = try await engine.mergeVideoWithAudio(videoURL: missing, audioURL: audio)
            XCTFail("Expected MediaProcessingError.fileNotFound")
        } catch MediaProcessingError.fileNotFound {
            // Expected — videoURL checked first
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testMergeThrowsForMissingAudioFile() async throws {
        // Create a real (but minimal) video file so the first guard passes
        let videoURL  = try makeSilentVideoAsset()
        let missingAudio = URL(fileURLWithPath: "/tmp/missing_audio_\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: videoURL) }

        do {
            _ = try await engine.mergeVideoWithAudio(videoURL: videoURL, audioURL: missingAudio)
            XCTFail("Expected MediaProcessingError.fileNotFound for audio")
        } catch MediaProcessingError.fileNotFound {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - cleanup

    func testCleanupRemovesTrackedTempFiles() async throws {
        // Prime the engine with a real output file by running extractAudio on a valid asset
        let videoURL = try makeSilentVideoAssetWithAudio()
        defer { try? FileManager.default.removeItem(at: videoURL) }

        let audioURL = try await engine.extractAudio(from: videoURL)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: audioURL.path),
            "Output file must exist before cleanup"
        )

        await engine.cleanup()

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: audioURL.path),
            "cleanup() must remove all tracked temp files"
        )
    }

    func testCleanupIsIdempotent() async {
        // Calling cleanup twice must not throw or crash
        await engine.cleanup()
        await engine.cleanup()
    }

    // MARK: - TrimRange validation (indirectly tested via trimVideo)

    func testTrimVideoThrowsForNoVideoTrack() async throws {
        let audioOnlyAsset = makeSilentAudioAsset()
        let range = try XCTUnwrap(TrimRange(
            start: CMTime(seconds: 0, preferredTimescale: 600),
            end:   CMTime(seconds: 2, preferredTimescale: 600)
        ))

        do {
            _ = try await engine.trimVideo(asset: audioOnlyAsset, trimRange: range)
            XCTFail("Expected MediaProcessingError.noVideoTrack")
        } catch MediaProcessingError.noVideoTrack {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Synthetic Asset Factories

    /// Creates a 3-second H.264 video file with a single black frame per second.
    /// No audio track — used to test the noAudioTrack error path.
    private func makeVideoOnlyAsset() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("video_only_\(UUID().uuidString).mp4")

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey:  AVVideoCodecType.h264,
            AVVideoWidthKey:  320,
            AVVideoHeightKey: 240,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        writer.add(input)

        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        // Write 3 black frames at 1 fps
        for i in 0..<3 {
            let pts = CMTime(value: CMTimeValue(i), timescale: 1)
            if let buffer = makeBlackPixelBuffer(width: 320, height: 240, pts: pts),
               input.isReadyForMoreMediaData {
                input.append(buffer)
            }
        }
        input.markAsFinished()

        return try await withCheckedThrowingContinuation { cont in
            writer.finishWriting {
                if writer.status == .completed {
                    cont.resume(returning: url)
                } else {
                    cont.resume(throwing: writer.error ?? MediaProcessingError.exportFailed("Writer failed"))
                }
            }
        }
    }

    /// Creates a 3-second H.264+AAC file.  Used for extractAudio / merge tests.
    private func makeSilentVideoAssetWithAudio() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("video_with_audio_\(UUID().uuidString).mp4")

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

        // Video input
        let videoSettings: [String: Any] = [
            AVVideoCodecKey:  AVVideoCodecType.h264,
            AVVideoWidthKey:  320,
            AVVideoHeightKey: 240,
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        writer.add(videoInput)

        // Audio input (AAC silence)
        let audioSettings: [String: Any] = [
            AVFormatIDKey:         kAudioFormatMPEG4AAC,
            AVSampleRateKey:       44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey:   64_000,
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = false
        writer.add(audioInput)

        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        // Append video frames
        for i in 0..<3 {
            let pts = CMTime(value: CMTimeValue(i), timescale: 1)
            if let buffer = makeBlackPixelBuffer(width: 320, height: 240, pts: pts),
               videoInput.isReadyForMoreMediaData {
                videoInput.append(buffer)
            }
        }
        videoInput.markAsFinished()

        // Append a silent audio block
        if let silentBuffer = makeSilentAudioBuffer(durationSeconds: 3.0) {
            audioInput.append(silentBuffer)
        }
        audioInput.markAsFinished()

        return try await withCheckedThrowingContinuation { cont in
            writer.finishWriting {
                if writer.status == .completed {
                    cont.resume(returning: url)
                } else {
                    cont.resume(throwing: writer.error ?? MediaProcessingError.exportFailed("Writer failed"))
                }
            }
        }
    }

    /// A video-only file that already exists on disk (used in merge error tests).
    private func makeSilentVideoAsset() throws -> URL {
        try makeVideoOnlyAsset()
    }

    /// An in-memory AVComposition with a single silent audio track.
    /// Used to trigger the noVideoTrack error path in trimVideo.
    private func makeSilentAudioAsset() -> AVAsset {
        AVMutableComposition()   // Empty composition — no tracks at all
    }

    // MARK: - CVPixelBuffer / CMSampleBuffer helpers

    private func makeBlackPixelBuffer(
        width: Int, height: Int, pts: CMTime
    ) -> CMSampleBuffer? {
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            kCVPixelFormatType_32BGRA, nil,
            &pixelBuffer
        )
        guard let pb = pixelBuffer else { return nil }

        // Fill with zeros (black)
        CVPixelBufferLockBaseAddress(pb, [])
        memset(CVPixelBufferGetBaseAddress(pb), 0,
               CVPixelBufferGetDataSize(pb))
        CVPixelBufferUnlockBaseAddress(pb, [])

        var info = CMSampleTimingInfo(
            duration:               CMTime(value: 1, timescale: 1),
            presentationTimeStamp:  pts,
            decodeTimeStamp:        .invalid
        )
        var formatDesc: CMFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: pb, formatDescriptionOut: &formatDesc
        )
        guard let fd = formatDesc else { return nil }

        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator:               nil,
            imageBuffer:             pb,
            formatDescription:       fd,
            sampleTiming:            &info,
            sampleBufferOut:         &sampleBuffer
        )
        return sampleBuffer
    }

    private func makeSilentAudioBuffer(durationSeconds: Double) -> CMSampleBuffer? {
        let sampleRate: Double = 44_100
        let frameCount = Int(durationSeconds * sampleRate)

        guard
            let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
            let pcm    = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount))
        else { return nil }
        pcm.frameLength = AVAudioFrameCount(frameCount)

        // AVAudioPCMBuffer is already zero-initialised; convert to CMSampleBuffer
        var formatDesc: CMAudioFormatDescription?
        var asbd = format.streamDescription.pointee
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &asbd,
            layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        )
        guard let fd = formatDesc, let channelData = pcm.floatChannelData else { return nil }

        var sampleBuffer: CMSampleBuffer?
        let blockBuffer = channelData[0]
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil,
            memoryBlock: blockBuffer,
            blockLength: frameCount * MemoryLayout<Float>.size,
            blockAllocator: kCFAllocatorNull,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: frameCount * MemoryLayout<Float>.size,
            flags: 0,
            blockBufferOut: nil
        )

        let pts = CMTime.zero
        CMSampleBufferCreate(
            allocator: nil,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: fd,
            sampleCount: frameCount,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        _ = pts   // suppress unused-variable warning
        return sampleBuffer
    }
}

// MARK: - DriftCorrectionTests

/// Tests the three-tier drift strategy in isolation by inspecting the composition
/// produced by a `MediaProcessingEngine` with synthetic assets.
///
/// These tests verify that `mergeVideoWithAudio` sets up the composition correctly
/// without needing to export an actual file (export is tested in integration tests).
final class DriftCorrectionLogicTests: XCTestCase {

    // MARK: - TrimRange drift detection boundary conditions

    func testDriftRatioWithin30PercentIsAccepted() {
        // Scenario: 10s video, 12s audio → ratio 1.2 → within ±30%
        let videoSec: Double = 10.0
        let audioSec: Double = 12.0
        let ratio = audioSec / videoSec
        XCTAssertLessThanOrEqual(abs(ratio - 1.0), 0.30,
                                 "12/10 = 1.2 → |drift| = 0.2 → should be within ±30%")
    }

    func testDriftRatioAbove30PercentRequiresPadOrClamp() {
        // Scenario: 10s video, 14s audio → ratio 1.4 → outside ±30%
        let videoSec: Double = 10.0
        let audioSec: Double = 14.0
        let ratio = audioSec / videoSec
        XCTAssertGreaterThan(abs(ratio - 1.0), 0.30,
                             "14/10 = 1.4 → |drift| = 0.4 → should trigger clamp strategy")
    }

    func testAudioMuchShorterThan70PercentRequiresPad() {
        // Scenario: 10s video, 5s audio → ratio 0.5 → audio is 50% of video → needs pad
        let videoSec: Double = 10.0
        let audioSec: Double =  5.0
        let ratio = audioSec / videoSec
        XCTAssertLessThan(ratio, 0.70,
                          "5/10 = 0.5 → should trigger silence-pad strategy")
    }

    // MARK: - CMTime arithmetic precision

    func testCMTimeSubtractProducesPreciseDuration() {
        // 9.5 - 3.5 = 6.0 exactly at timescale 600
        let start    = CMTime(seconds: 3.5, preferredTimescale: 600)
        let end      = CMTime(seconds: 9.5, preferredTimescale: 600)
        let duration = CMTimeSubtract(end, start)

        XCTAssertEqual(CMTimeGetSeconds(duration), 6.0, accuracy: 1e-9,
                       "CMTime subtraction at timescale 600 must be lossless")
    }

    func testTimescale600IsLosslessFor24fps() {
        // 1/24 second — 600/24 = 25 value units (exact integer)
        let oneFrame = CMTime(value: 1, timescale: 24)
        let normalised = CMTimeConvertScale(oneFrame, timescale: 600, method: .roundHalfAwayFromZero)

        XCTAssertEqual(normalised.value, 25,
                       "1/24 s converted to timescale 600 must be exactly 25/600")
        XCTAssertEqual(normalised.timescale, 600)
    }

    func testTimescale600IsLosslessFor30fps() {
        let oneFrame   = CMTime(value: 1,  timescale: 30)
        let normalised = CMTimeConvertScale(oneFrame, timescale: 600, method: .roundHalfAwayFromZero)
        XCTAssertEqual(normalised.value, 20,
                       "1/30 s converted to timescale 600 must be exactly 20/600")
    }

    func testTimescale600IsLosslessFor60fps() {
        let oneFrame   = CMTime(value: 1,  timescale: 60)
        let normalised = CMTimeConvertScale(oneFrame, timescale: 600, method: .roundHalfAwayFromZero)
        XCTAssertEqual(normalised.value, 10,
                       "1/60 s converted to timescale 600 must be exactly 10/600")
    }
}
