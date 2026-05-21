import Foundation

// MARK: - Pipeline Phase State Machine

/// Single source of truth for the dubbing pipeline's state.
/// Drives all UI feedback from a single binding.
enum ProcessingPhase: Sendable {

    case idle
    case recording
    case trimming
    case extractingAudio
    case transcribing
    case translating
    case generatingSpeech
    case mergingTracks
    case completed(URL)
    case failed(Error)

    // MARK: Display helpers

    var label: String {
        switch self {
        case .idle:             return "Ready"
        case .recording:        return "Recording…"
        case .trimming:         return "Trimming video"
        case .extractingAudio:  return "Extracting audio"
        case .transcribing:     return "Transcribing speech"
        case .translating:      return "Translating text"
        case .generatingSpeech: return "Generating dubbed audio"
        case .mergingTracks:    return "Merging tracks"
        case .completed:        return "Dubbing complete"
        case .failed:           return "Processing failed"
        }
    }

    /// Overall pipeline progress in [0, 1] for a determinate ProgressView.
    var pipelineProgress: Double {
        switch self {
        case .idle, .recording:  return 0.00
        case .trimming:          return 0.10
        case .extractingAudio:   return 0.25
        case .transcribing:      return 0.45
        case .translating:       return 0.60
        case .generatingSpeech:  return 0.78
        case .mergingTracks:     return 0.92
        case .completed:         return 1.00
        case .failed:            return 0.00
        }
    }

    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .idle: return true
        default:                         return false
        }
    }

    /// True while any background processing step is active (excludes recording).
    var isProcessing: Bool {
        switch self {
        case .trimming, .extractingAudio, .transcribing,
             .translating, .generatingSpeech, .mergingTracks:
            return true
        default:
            return false
        }
    }
}

// MARK: - Equatable

extension ProcessingPhase: Equatable {
    static func == (lhs: ProcessingPhase, rhs: ProcessingPhase) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle),
             (.recording, .recording),
             (.trimming, .trimming),
             (.extractingAudio, .extractingAudio),
             (.transcribing, .transcribing),
             (.translating, .translating),
             (.generatingSpeech, .generatingSpeech),
             (.mergingTracks, .mergingTracks):
            return true
        case (.completed(let a), .completed(let b)):
            return a == b
        case (.failed, .failed):
            return true
        default:
            return false
        }
    }
}

// MARK: - Domain Error Types

enum MediaProcessingError: LocalizedError, Equatable {
    case noVideoTrack
    case noAudioTrack
    case exportSessionCreationFailed
    case exportFailed(String)
    case exportCancelled
    case compositionFailed(String)
    case fileNotFound(String)
    case insufficientDiskSpace

    var errorDescription: String? {
        switch self {
        case .noVideoTrack:
            return "The asset contains no video track."
        case .noAudioTrack:
            return "The asset contains no audio track."
        case .exportSessionCreationFailed:
            return "Could not create an AVAssetExportSession."
        case .exportFailed(let msg):
            return "Export failed: \(msg)"
        case .exportCancelled:
            return "Export was cancelled."
        case .compositionFailed(let msg):
            return "Composition error: \(msg)"
        case .fileNotFound(let path):
            return "File not found: \(path)"
        case .insufficientDiskSpace:
            return "Insufficient disk space for export."
        }
    }
}

enum NetworkError: LocalizedError, Equatable {
    case invalidURL(String)
    case requestFailed(statusCode: Int, body: String)
    case decodingFailed(String)
    case maxRetriesExceeded(String)
    case audioFileTooLarge(Int)   // bytes

    var errorDescription: String? {
        switch self {
        case .invalidURL(let u):
            return "Invalid URL: \(u)"
        case .requestFailed(let code, let body):
            return "HTTP \(code): \(body)"
        case .decodingFailed(let msg):
            return "Decoding error: \(msg)"
        case .maxRetriesExceeded(let msg):
            return "Max retries exceeded — \(msg)"
        case .audioFileTooLarge(let bytes):
            return "Audio file (\(bytes / 1_048_576) MB) exceeds the 25 MB Whisper limit."
        }
    }
}

enum RecordingError: LocalizedError, Equatable {
    case notAvailable
    case alreadyRecording
    case notRecording
    case writerSetupFailed(String)

    var errorDescription: String? {
        switch self {
        case .notAvailable:
            return "Screen recording is not available on this device."
        case .alreadyRecording:
            return "A recording is already in progress."
        case .notRecording:
            return "No recording is currently in progress."
        case .writerSetupFailed(let msg):
            return "Recording setup failed: \(msg)"
        }
    }
}
