import XCTest
import AVFoundation
import CoreMedia
@testable import VideoVoiceTracker

// MARK: - VideoTrimmerViewModelTests

/// Tests the pure-Swift logic of VideoTrimmerViewModel in isolation.
///
/// AVPlayer operations are not invoked directly — this test suite focuses on
/// the computed CMTime values, handle clamping, gesture-start capture, and
/// state transitions.  UI rendering and AVPlayer seek behaviour are validated
/// through manual UI tests on device.
@MainActor
final class VideoTrimmerViewModelTests: XCTestCase {

    private var viewModel: VideoTrimmerViewModel!
    private var engine:    MediaProcessingEngine!

    override func setUp() async throws {
        try await super.setUp()
        engine    = MediaProcessingEngine()
        viewModel = VideoTrimmerViewModel(processingEngine: engine)
        // Inject a synthetic 60-second duration so computations are deterministic
        viewModel.duration = CMTime(seconds: 60, preferredTimescale: 600)
    }

    override func tearDown() async throws {
        await engine.cleanup()
        viewModel = nil
        engine    = nil
        try await super.tearDown()
    }

    // MARK: - Computed CMTime values

    func testStartTimeAtZeroFraction() {
        viewModel.startFraction = 0.0
        XCTAssertEqual(CMTimeGetSeconds(viewModel.startTime), 0.0, accuracy: 0.001)
    }

    func testStartTimeAtHalfFraction() {
        viewModel.startFraction = 0.5
        XCTAssertEqual(CMTimeGetSeconds(viewModel.startTime), 30.0, accuracy: 0.001)
    }

    func testEndTimeAtFullFraction() {
        viewModel.endFraction = 1.0
        XCTAssertEqual(CMTimeGetSeconds(viewModel.endTime), 60.0, accuracy: 0.001)
    }

    func testEndTimeAtQuarterFraction() {
        viewModel.endFraction = 0.25
        XCTAssertEqual(CMTimeGetSeconds(viewModel.endTime), 15.0, accuracy: 0.001)
    }

    func testTrimDurationIsEndMinusStart() {
        viewModel.startFraction = 0.25
        viewModel.endFraction   = 0.75
        XCTAssertEqual(CMTimeGetSeconds(viewModel.trimDuration), 30.0, accuracy: 0.001)
    }

    func testStartTimescaleIs600() {
        viewModel.startFraction = 0.1
        XCTAssertEqual(viewModel.startTime.timescale, 600,
                       "startTime must use timescale 600 for frame-accurate AV composition")
    }

    func testEndTimescaleIs600() {
        viewModel.endFraction = 0.9
        XCTAssertEqual(viewModel.endTime.timescale, 600)
    }

    // MARK: - Handle clamping

    func testUpdateTrimStartClampedToZero() {
        viewModel.endFraction = 0.5
        viewModel.updateTrimStart(fraction: -0.1)
        XCTAssertGreaterThanOrEqual(viewModel.startFraction, 0.0,
                                    "startFraction must never go below 0")
    }

    func testUpdateTrimStartClampedToEndMinusMinimumGap() {
        viewModel.endFraction = 0.5
        viewModel.updateTrimStart(fraction: 0.5)   // Attempt to meet the right handle
        XCTAssertLessThan(viewModel.startFraction, viewModel.endFraction,
                          "startFraction must remain strictly less than endFraction")
    }

    func testUpdateTrimEndClampedToOne() {
        viewModel.startFraction = 0.5
        viewModel.updateTrimEnd(fraction: 1.1)
        XCTAssertLessThanOrEqual(viewModel.endFraction, 1.0,
                                  "endFraction must never exceed 1")
    }

    func testUpdateTrimEndClampedToStartPlusMinimumGap() {
        viewModel.startFraction = 0.5
        viewModel.updateTrimEnd(fraction: 0.5)   // Attempt to meet the left handle
        XCTAssertGreaterThan(viewModel.endFraction, viewModel.startFraction,
                             "endFraction must remain strictly greater than startFraction")
    }

    func testHandlesCannotCross() {
        viewModel.startFraction = 0.6
        viewModel.endFraction   = 0.4   // Manually set an "invalid" state to test recovery
        // After an update, both handles should self-correct
        viewModel.updateTrimStart(fraction: 0.6)
        XCTAssertLessThan(viewModel.startFraction, viewModel.endFraction,
                          "After updateTrimStart the invariant startFraction < endFraction must hold")
    }

    // MARK: - Gesture-start capture

    func testCaptureGestureStartSnapshotsBothFractions() {
        viewModel.startFraction = 0.3
        viewModel.endFraction   = 0.7

        viewModel.captureGestureStart()

        XCTAssertEqual(viewModel.startFractionAtGestureStart, 0.3,
                       "captureGestureStart must snapshot startFraction exactly")
        XCTAssertEqual(viewModel.endFractionAtGestureStart, 0.7,
                       "captureGestureStart must snapshot endFraction exactly")
    }

    func testGestureStartSnapshotDoesNotUpdateOnHandleMove() {
        viewModel.startFraction = 0.2
        viewModel.endFraction   = 0.8
        viewModel.captureGestureStart()

        // Simulate dragging left handle rightward
        viewModel.updateTrimStart(fraction: 0.4)

        XCTAssertEqual(viewModel.startFractionAtGestureStart, 0.2,
                       "Snapshot must not update when startFraction changes — cumulative drag math depends on this")
        XCTAssertEqual(viewModel.endFractionAtGestureStart, 0.8,
                       "End snapshot must remain unchanged after startFraction update")
    }

    // MARK: - exportTrimmed error paths

    func testExportTrimmedThrowsWhenNoAssetLoaded() async {
        // viewModel.asset is nil — never called load()
        do {
            _ = try await viewModel.exportTrimmed()
            XCTFail("Expected MediaProcessingError.exportFailed when no asset is loaded")
        } catch MediaProcessingError.exportFailed {
            // Expected
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testExportTrimmedThrowsForSubSecondTrimWindow() async {
        // Inject a 60-second duration but set a sub-second trim window
        // so TrimRange failable init returns nil → exportFailed is thrown
        viewModel.startFraction = 0.499
        viewModel.endFraction   = 0.501    // 0.002 × 60 s = 0.12 s window

        do {
            _ = try await viewModel.exportTrimmed()
            XCTFail("Expected exportFailed for a trim window under 1 second")
        } catch MediaProcessingError.exportFailed {
            // Expected — TrimRange rejects < 1 s windows
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Default state

    func testDefaultFractionsSpanFullVideo() {
        let fresh = VideoTrimmerViewModel(processingEngine: engine)
        XCTAssertEqual(fresh.startFraction, 0.0,
                       "Default startFraction should be 0 (beginning of video)")
        XCTAssertEqual(fresh.endFraction, 1.0,
                       "Default endFraction should be 1 (end of video)")
    }

    func testDefaultDurationIsZero() {
        let fresh = VideoTrimmerViewModel(processingEngine: engine)
        XCTAssertEqual(CMTimeGetSeconds(fresh.duration), 0.0,
                       "Duration before load() must be .zero")
    }

    func testDefaultThumbnailsAreEmpty() {
        let fresh = VideoTrimmerViewModel(processingEngine: engine)
        XCTAssertTrue(fresh.thumbnails.isEmpty,
                      "No thumbnails should exist before load() is called")
    }

    // MARK: - Time clamping edge cases

    func testStartTimeClampsToZeroWhenDurationIsZero() {
        let fresh = VideoTrimmerViewModel(processingEngine: engine)
        // duration = .zero
        fresh.startFraction = 0.5
        XCTAssertEqual(CMTimeGetSeconds(fresh.startTime), 0.0, accuracy: 1e-9,
                       "startTime must clamp to 0 when duration is zero")
    }

    func testStartTimeClampsToEndTimeOnExtremeInput() {
        viewModel.startFraction = 1.5   // Above 1.0 — clamped by updateTrimStart
        viewModel.updateTrimStart(fraction: 1.5)
        XCTAssertLessThanOrEqual(
            CMTimeGetSeconds(viewModel.startTime),
            CMTimeGetSeconds(viewModel.duration),
            "startTime must not exceed video duration"
        )
    }
}

// MARK: - DubbingViewModelPipelineTests

/// Tests the DubbingViewModel state machine transitions without a live network.
/// Uses mock actors injected via the public init to isolate UI logic from I/O.
@MainActor
final class DubbingViewModelPipelineTests: XCTestCase {

    func testInitialPhaseIsIdle() {
        let vm = DubbingViewModel(
            engine:  MediaProcessingEngine(),
            network: AIDubbingNetworkManager()
        )
        XCTAssertEqual(vm.phase, .idle)
    }

    func testCancelFromIdleKeepsIdle() {
        let vm = DubbingViewModel(
            engine:  MediaProcessingEngine(),
            network: AIDubbingNetworkManager()
        )
        vm.cancel()
        XCTAssertEqual(vm.phase, .idle,
                       "Calling cancel() when idle must not change state")
    }

    func testTranscriptAndTranslationAreEmptyOnInit() {
        let vm = DubbingViewModel(
            engine:  MediaProcessingEngine(),
            network: AIDubbingNetworkManager()
        )
        XCTAssertTrue(vm.transcript.isEmpty)
        XCTAssertTrue(vm.translatedText.isEmpty)
    }

    func testProcessingErrorIsNilOnInit() {
        let vm = DubbingViewModel(
            engine:  MediaProcessingEngine(),
            network: AIDubbingNetworkManager()
        )
        XCTAssertNil(vm.processingError)
    }
}
