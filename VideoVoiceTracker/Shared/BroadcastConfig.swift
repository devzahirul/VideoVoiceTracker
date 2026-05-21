import Foundation

// MARK: - BroadcastConfig
//
// ⚠️  This file must be added to BOTH Xcode targets:
//        • VideoVoiceTracker          (main app)
//        • BroadcastUploadExtension   (extension)
//
// The constants here form the contract between the two processes.
// Change them together or both sides break silently.

enum BroadcastConfig {

    // MARK: - App Group & Extension IDs
    //
    // 1. In Xcode → Signing & Capabilities, add "App Groups" to both targets.
    // 2. Create an App Group with this exact identifier.
    // 3. Set the extension's bundle ID to match extensionBundleID below.
    static let appGroupID        = "group.com.videovoicetracker.shared"
    static let extensionBundleID = "com.videovoicetracker.app.BroadcastUploadExtension"

    // MARK: - Shared Container

    /// Root URL of the App Group shared container.
    /// Returns nil in unit tests that run without an entitlement-provisioned group.
    static var sharedContainerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    /// The MP4 file the extension writes and the host app reads.
    static var outputURL: URL? {
        sharedContainerURL?.appendingPathComponent("current_recording.mp4")
    }

    // MARK: - UserDefaults Keys (cross-process signalling)

    static let recordingStateKey = "broadcastRecordingState"

    /// Reads the current recording state from the shared UserDefaults suite.
    /// Both processes call this; it is deliberately a free function so neither
    /// actor nor class ownership is implied.
    static func readState() -> BroadcastRecordingState {
        let raw = UserDefaults(suiteName: appGroupID)?
            .string(forKey: recordingStateKey) ?? ""
        return BroadcastRecordingState(rawValue: raw) ?? .idle
    }

    static func writeState(_ state: BroadcastRecordingState) {
        let defaults = UserDefaults(suiteName: appGroupID)
        defaults?.set(state.rawValue, forKey: recordingStateKey)
        defaults?.synchronize()
    }
}

// MARK: - BroadcastRecordingState

enum BroadcastRecordingState: String, Sendable, Equatable {
    case idle     = "idle"
    case started  = "started"
    case finished = "finished"
    case failed   = "failed"
}
