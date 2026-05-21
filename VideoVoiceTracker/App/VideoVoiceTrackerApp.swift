import SwiftUI

// MARK: - VideoVoiceTrackerApp

/// App entry point.  Domain layer actors are instantiated exactly once here and
/// passed as constructor parameters into the view hierarchy — this avoids the
/// `@Environment` / `ObservableObject` friction that arises when injecting actors
/// which cannot directly conform to those protocols.
///
/// Required Info.plist keys:
///   NSMicrophoneUsageDescription          — for ReplayKit audio capture
///   NSPhotoLibraryAddUsageDescription     — for saving the final dubbed video
///   NSPhotoLibraryUsageDescription        — for reading videos from the photo library
///
/// Required Xcode capabilities:
///   ReplayKit   (entitlement: com.apple.developer.replaykit)
///   Background Modes › Audio (for recording continuation when app is backgrounded)
@main
struct VideoVoiceTrackerApp: App {

    // Single shared instances — actors are reference types and thread-safe by design.
    private let processingEngine = MediaProcessingEngine()
    private let networkManager   = AIDubbingNetworkManager()

    var body: some Scene {
        WindowGroup {
            ContentView(
                processingEngine: processingEngine,
                networkManager:   networkManager
            )
        }
    }
}
