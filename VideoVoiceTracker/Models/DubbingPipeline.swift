import Foundation
import CoreMedia
import AVFoundation

// MARK: - DubbingJob

/// Mutable value type representing a single dubbing job as it flows through the pipeline.
/// Each stage of MediaProcessingEngine / AIDubbingNetworkManager populates a new field.
struct DubbingJob: Identifiable, Sendable {
    let id: UUID
    let originalVideoURL: URL
    let targetLanguage: SupportedLanguage
    let createdAt: Date

    var trimmedVideoURL: URL?
    var extractedAudioURL: URL?
    var transcript: String?
    var translatedText: String?
    var dubbedAudioURL: URL?
    var finalVideoURL: URL?

    init(originalVideoURL: URL, targetLanguage: SupportedLanguage) {
        self.id = UUID()
        self.originalVideoURL = originalVideoURL
        self.targetLanguage = targetLanguage
        self.createdAt = Date()
    }
}

// MARK: - SupportedLanguage

struct SupportedLanguage: Hashable, Sendable, Identifiable {
    let id: String                  // BCP-47 code, e.g. "es"
    let displayName: String
    let elevenLabsVoiceID: String   // ElevenLabs voice ID for this locale

    static let catalog: [SupportedLanguage] = [
        SupportedLanguage(id: "es", displayName: "Spanish",    elevenLabsVoiceID: "21m00Tcm4TlvDq8ikWAM"),
        SupportedLanguage(id: "fr", displayName: "French",     elevenLabsVoiceID: "AZnzlk1XvdvUeBnXmlld"),
        SupportedLanguage(id: "de", displayName: "German",     elevenLabsVoiceID: "ErXwobaYiN019PkySvjV"),
        SupportedLanguage(id: "ja", displayName: "Japanese",   elevenLabsVoiceID: "onwK4e9ZLuTAKqWW03F9"),
        SupportedLanguage(id: "zh", displayName: "Chinese",    elevenLabsVoiceID: "XB0fDUnXU5powFXDhCwa"),
        SupportedLanguage(id: "pt", displayName: "Portuguese", elevenLabsVoiceID: "TxGEqnHWrfWFTfGW9XjX"),
        SupportedLanguage(id: "it", displayName: "Italian",    elevenLabsVoiceID: "flq6f7yk4E4fJM5XTYuZ"),
        SupportedLanguage(id: "ko", displayName: "Korean",     elevenLabsVoiceID: "nPczCjzI2devNBz1zQrb"),
    ]

    static let `default`: SupportedLanguage = catalog[0]
}

// MARK: - TrimRange

/// A validated trim window in the video timeline.
/// Normalized to timescale 600 — the LCM of 24, 25, 30, and 60 fps denominators,
/// ensuring all time arithmetic is lossless for any standard frame rate.
struct TrimRange: Sendable, Equatable {

    let start: CMTime
    let end:   CMTime

    var duration: CMTime { CMTimeSubtract(end, start) }

    private static let minimumDuration = CMTime(seconds: 1, preferredTimescale: 600)

    /// Returns nil if the range is zero-length or shorter than 1 second.
    init?(start: CMTime, end: CMTime) {
        guard CMTimeCompare(end, start) > 0 else { return nil }
        let span = CMTimeSubtract(end, start)
        guard CMTimeCompare(span, TrimRange.minimumDuration) >= 0 else { return nil }

        self.start = CMTimeConvertScale(start, timescale: 600, method: .roundHalfAwayFromZero)
        self.end   = CMTimeConvertScale(end,   timescale: 600, method: .roundHalfAwayFromZero)
    }
}

// MARK: - DubbingConfiguration

struct DubbingConfiguration: Sendable {
    let whisperModel:      String
    let gptModel:          String
    let maxNetworkRetries: Int
    let exportPreset:      String

    static let `default` = DubbingConfiguration(
        whisperModel:      "whisper-1",
        gptModel:          "gpt-4o",
        maxNetworkRetries: 3,
        exportPreset:      AVAssetExportPresetHighestQuality
    )
}
