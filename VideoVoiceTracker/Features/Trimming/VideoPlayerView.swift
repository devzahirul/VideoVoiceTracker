import SwiftUI
import AVKit

// MARK: - VideoPlayerView

/// UIViewControllerRepresentable wrapper for AVPlayerViewController.
///
/// `showsPlaybackControls` is false because VideoTrimmerView supplies
/// its own play/pause/scrub controls. Using AVPlayerViewController rather
/// than a raw AVPlayerLayer UIViewRepresentable gives us AirPlay, PiP,
/// and system media-route integration for free.
struct VideoPlayerView: UIViewControllerRepresentable {

    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = false
        vc.videoGravity = .resizeAspect
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        // Only reassign when the player reference changes (identity check, not equality).
        // Assigning the same player instance is a no-op in AVKit, but skip it anyway
        // to avoid any unnecessary internal state resets.
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }
}
