import SwiftUI

// MARK: - ContentView

/// Root navigation shell.  Drives the linear flow:
///   RecordingView → VideoTrimmerView → DubbingView
///
/// `NavigationStack` with a typed path is used so that deep-link URLs and
/// programmatic routing (future feature) can push directly to any step.
struct ContentView: View {

    // Domain layer objects passed down by value — they are reference types
    // (actor / final class), so no copy occurs.
    let processingEngine: MediaProcessingEngine
    let networkManager:   AIDubbingNetworkManager

    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            RecordingView { recordedURL in
                path.append(AppRoute.trimmer(recordedURL))
            }
            .navigationDestination(for: AppRoute.self) { route in
                switch route {

                case .trimmer(let url):
                    VideoTrimmerView(
                        videoURL:         url,
                        processingEngine: processingEngine
                    ) { trimmedURL in
                        path.append(AppRoute.dubbing(trimmedURL))
                    }

                case .dubbing(let url):
                    DubbingView(
                        trimmedVideoURL: url,
                        engine:          processingEngine,
                        network:         networkManager
                    ) { _ in
                        // Share sheet is presented from inside DubbingView.
                        // Pop back to root so the user can start a new recording.
                        path = NavigationPath()
                    }
                }
            }
        }
    }
}

// MARK: - AppRoute

/// Typed route enum for NavigationStack.
/// `URL` is Hashable, so both cases satisfy the `Hashable` requirement automatically.
enum AppRoute: Hashable {
    case trimmer(URL)
    case dubbing(URL)
}
