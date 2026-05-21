import XCTest
import CoreMedia
@testable import VideoVoiceTracker

// MARK: - TrimRangeTests

/// Tests the failable TrimRange initialiser, timescale normalisation,
/// duration computation, and the equality contract.
final class TrimRangeTests: XCTestCase {

    // MARK: - Valid construction

    func testValidRangeSucceeds() {
        let start = CMTime(seconds: 2,  preferredTimescale: 600)
        let end   = CMTime(seconds: 10, preferredTimescale: 600)
        let range = TrimRange(start: start, end: end)
        XCTAssertNotNil(range, "A valid 8-second range should initialise successfully")
    }

    func testMinimumOneSecondRangeSucceeds() {
        let start = CMTime(seconds: 0, preferredTimescale: 600)
        let end   = CMTime(seconds: 1, preferredTimescale: 600)
        let range = TrimRange(start: start, end: end)
        XCTAssertNotNil(range, "Exactly 1 second should be accepted as the minimum duration")
    }

    func testDurationComputedCorrectly() throws {
        let start = CMTime(seconds: 3.5, preferredTimescale: 600)
        let end   = CMTime(seconds: 9.5, preferredTimescale: 600)
        let range = try XCTUnwrap(TrimRange(start: start, end: end))
        XCTAssertEqual(
            CMTimeGetSeconds(range.duration), 6.0, accuracy: 0.001,
            "Duration must equal end − start"
        )
    }

    // MARK: - Rejection cases

    func testZeroDurationReturnsNil() {
        let t     = CMTime(seconds: 5, preferredTimescale: 600)
        let range = TrimRange(start: t, end: t)
        XCTAssertNil(range, "Zero-duration range must be rejected")
    }

    func testReversedRangeReturnsNil() {
        let start = CMTime(seconds: 10, preferredTimescale: 600)
        let end   = CMTime(seconds:  5, preferredTimescale: 600)
        let range = TrimRange(start: start, end: end)
        XCTAssertNil(range, "Reversed range (start > end) must be rejected")
    }

    func testSubSecondDurationReturnsNil() {
        let start = CMTime(seconds: 5.0, preferredTimescale: 600)
        let end   = CMTime(seconds: 5.5, preferredTimescale: 600)
        let range = TrimRange(start: start, end: end)
        XCTAssertNil(range, "0.5 s range is below the 1-second minimum and must be rejected")
    }

    // MARK: - Timescale normalisation

    func testTimescaleIsNormalisedTo600() throws {
        // Input uses 30 fps timescale; output must be 600
        let start = CMTime(value: 3,  timescale: 30)   // 0.1 s
        let end   = CMTime(value: 90, timescale: 30)   // 3.0 s
        let range = try XCTUnwrap(TrimRange(start: start, end: end))

        XCTAssertEqual(range.start.timescale, 600,
                       "start must be normalised to timescale 600")
        XCTAssertEqual(range.end.timescale,   600,
                       "end must be normalised to timescale 600")
    }

    func testTimescaleNormalisationPreservesTime() throws {
        // 1/24 second at 24 fps — exact in timescale 600 (600/24 = 25)
        let start = CMTime(value: 1, timescale: 24)    // ≈ 0.04167 s
        let end   = CMTime(value: 3, timescale:  1)    // 3.0 s

        let range = try XCTUnwrap(TrimRange(start: start, end: end))

        XCTAssertEqual(
            CMTimeGetSeconds(range.start), CMTimeGetSeconds(start),
            accuracy: 0.0001,
            "Normalisation to timescale 600 must not change the logical time value"
        )
    }

    // MARK: - Equatable

    func testEqualRangesAreEqual() throws {
        let a = try XCTUnwrap(TrimRange(
            start: CMTime(seconds: 1, preferredTimescale: 600),
            end:   CMTime(seconds: 5, preferredTimescale: 600)
        ))
        let b = try XCTUnwrap(TrimRange(
            start: CMTime(seconds: 1, preferredTimescale: 30),
            end:   CMTime(seconds: 5, preferredTimescale: 30)
        ))
        XCTAssertEqual(a, b,
                       "Ranges representing the same interval must be equal regardless of input timescale")
    }

    func testDifferentRangesAreNotEqual() throws {
        let a = try XCTUnwrap(TrimRange(
            start: CMTime(seconds: 1, preferredTimescale: 600),
            end:   CMTime(seconds: 5, preferredTimescale: 600)
        ))
        let b = try XCTUnwrap(TrimRange(
            start: CMTime(seconds: 2, preferredTimescale: 600),
            end:   CMTime(seconds: 7, preferredTimescale: 600)
        ))
        XCTAssertNotEqual(a, b)
    }
}

// MARK: - ProcessingPhaseTests

/// Tests the state machine enum — pipelineProgress monotonicity,
/// isProcessing/isTerminal classification, and Equatable conformance.
final class ProcessingPhaseTests: XCTestCase {

    // MARK: - Progress monotonicity

    func testPipelineProgressIsMonotonicallyIncreasing() {
        let ordered: [ProcessingPhase] = [
            .idle,
            .trimming,
            .extractingAudio,
            .transcribing,
            .translating,
            .generatingSpeech,
            .mergingTracks,
            .completed(URL(fileURLWithPath: "/tmp/out.mp4")),
        ]
        for i in 0..<(ordered.count - 1) {
            XCTAssertLessThanOrEqual(
                ordered[i].pipelineProgress,
                ordered[i + 1].pipelineProgress,
                "\(ordered[i].label) progress (\(ordered[i].pipelineProgress)) must be ≤ \(ordered[i + 1].label) progress (\(ordered[i + 1].pipelineProgress))"
            )
        }
    }

    func testCompletedProgressIsOne() {
        let phase = ProcessingPhase.completed(URL(fileURLWithPath: "/tmp/out.mp4"))
        XCTAssertEqual(phase.pipelineProgress, 1.0)
    }

    func testFailedProgressIsZero() {
        let phase = ProcessingPhase.failed(MediaProcessingError.exportCancelled)
        XCTAssertEqual(phase.pipelineProgress, 0.0)
    }

    // MARK: - Classification

    func testIsTerminalCases() {
        XCTAssertTrue(ProcessingPhase.idle.isTerminal)
        XCTAssertTrue(ProcessingPhase.completed(URL(fileURLWithPath: "/")).isTerminal)
        XCTAssertTrue(ProcessingPhase.failed(MediaProcessingError.noVideoTrack).isTerminal)

        XCTAssertFalse(ProcessingPhase.trimming.isTerminal)
        XCTAssertFalse(ProcessingPhase.extractingAudio.isTerminal)
        XCTAssertFalse(ProcessingPhase.transcribing.isTerminal)
        XCTAssertFalse(ProcessingPhase.translating.isTerminal)
        XCTAssertFalse(ProcessingPhase.generatingSpeech.isTerminal)
        XCTAssertFalse(ProcessingPhase.mergingTracks.isTerminal)
    }

    func testIsProcessingCases() {
        XCTAssertTrue(ProcessingPhase.trimming.isProcessing)
        XCTAssertTrue(ProcessingPhase.extractingAudio.isProcessing)
        XCTAssertTrue(ProcessingPhase.transcribing.isProcessing)
        XCTAssertTrue(ProcessingPhase.translating.isProcessing)
        XCTAssertTrue(ProcessingPhase.generatingSpeech.isProcessing)
        XCTAssertTrue(ProcessingPhase.mergingTracks.isProcessing)

        XCTAssertFalse(ProcessingPhase.idle.isProcessing)
        XCTAssertFalse(ProcessingPhase.recording.isProcessing)
        XCTAssertFalse(ProcessingPhase.completed(URL(fileURLWithPath: "/")).isProcessing)
        XCTAssertFalse(ProcessingPhase.failed(MediaProcessingError.noVideoTrack).isProcessing)
    }

    // MARK: - Equatable

    func testSameCasesAreEqual() {
        XCTAssertEqual(ProcessingPhase.idle, .idle)
        XCTAssertEqual(ProcessingPhase.extractingAudio, .extractingAudio)
        XCTAssertEqual(ProcessingPhase.mergingTracks, .mergingTracks)

        let url = URL(fileURLWithPath: "/tmp/out.mp4")
        XCTAssertEqual(ProcessingPhase.completed(url), .completed(url))
    }

    func testDifferentCasesAreNotEqual() {
        XCTAssertNotEqual(ProcessingPhase.idle, .trimming)
        XCTAssertNotEqual(ProcessingPhase.transcribing, .translating)

        let url1 = URL(fileURLWithPath: "/tmp/a.mp4")
        let url2 = URL(fileURLWithPath: "/tmp/b.mp4")
        XCTAssertNotEqual(ProcessingPhase.completed(url1), .completed(url2))
    }

    // MARK: - Labels

    func testEveryPhaseHasNonEmptyLabel() {
        let phases: [ProcessingPhase] = [
            .idle, .recording, .trimming, .extractingAudio, .transcribing,
            .translating, .generatingSpeech, .mergingTracks,
            .completed(URL(fileURLWithPath: "/")),
            .failed(MediaProcessingError.noVideoTrack),
        ]
        for phase in phases {
            XCTAssertFalse(phase.label.isEmpty,
                           "ProcessingPhase.\(phase) must have a non-empty label")
        }
    }
}

// MARK: - SupportedLanguageTests

final class SupportedLanguageTests: XCTestCase {

    func testCatalogIsNonEmpty() {
        XCTAssertFalse(SupportedLanguage.catalog.isEmpty)
    }

    func testAllIDsAreLowercase() {
        for lang in SupportedLanguage.catalog {
            XCTAssertEqual(lang.id, lang.id.lowercased(),
                           "Language ID '\(lang.id)' must be lowercase BCP-47")
        }
    }

    func testAllVoiceIDsAreNonEmpty() {
        for lang in SupportedLanguage.catalog {
            XCTAssertFalse(lang.elevenLabsVoiceID.isEmpty,
                           "\(lang.displayName) must have a non-empty ElevenLabs voice ID")
        }
    }

    func testAllIDsAreUnique() {
        let ids = SupportedLanguage.catalog.map(\.id)
        let uniqueIDs = Set(ids)
        XCTAssertEqual(ids.count, uniqueIDs.count, "Every SupportedLanguage must have a unique id")
    }

    func testDefaultIsFirstCatalogEntry() {
        XCTAssertEqual(SupportedLanguage.default.id, SupportedLanguage.catalog[0].id)
    }

    func testHashableConformance() {
        var seen = Set<SupportedLanguage>()
        for lang in SupportedLanguage.catalog {
            seen.insert(lang)
        }
        XCTAssertEqual(seen.count, SupportedLanguage.catalog.count,
                       "All SupportedLanguage values must be uniquely hashable")
    }
}
