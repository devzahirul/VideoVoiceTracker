import SwiftUI
import AVFoundation

// MARK: - VideoTrimmerView

/// Full-screen trimming experience: video preview above a thumbnail range slider,
/// timecode readout, play/pause, and a "Trim & Dub" confirmation button.
struct VideoTrimmerView: View {

    @State private var viewModel: VideoTrimmerViewModel
    let videoURL: URL
    var onTrimComplete: (URL) -> Void

    // MARK: - Init

    init(
        videoURL: URL,
        processingEngine: MediaProcessingEngine,
        onTrimComplete: @escaping (URL) -> Void
    ) {
        self.videoURL      = videoURL
        self.onTrimComplete = onTrimComplete
        _viewModel = State(
            wrappedValue: VideoTrimmerViewModel(processingEngine: processingEngine)
        )
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            videoPreview

            Divider()

            trimControls
        }
        .background(Color(.systemBackground))
        .navigationTitle("Trim Video")
        .navigationBarTitleDisplayMode(.inline)
        .task { await viewModel.load(videoURL: videoURL) }
        .alert("Trim Error", isPresented: Binding(
            get: { viewModel.trimError != nil },
            set: { if !$0 { viewModel.trimError = nil } }
        )) {
            Button("OK", role: .cancel) { viewModel.trimError = nil }
        } message: {
            Text(viewModel.trimError?.localizedDescription ?? "")
        }
    }

    // MARK: - Video Preview

    private var videoPreview: some View {
        ZStack {
            Color.black

            VideoPlayerView(player: viewModel.player)
                .aspectRatio(16 / 9, contentMode: .fit)

            if viewModel.isLoadingAsset {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.5)
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(16 / 9, contentMode: .fit)
    }

    // MARK: - Trim Controls

    private var trimControls: some View {
        VStack(spacing: 16) {
            timecodeRow

            CustomRangeSliderView(
                startFraction: Binding(
                    get: { viewModel.startFraction },
                    set: { viewModel.updateTrimStart(fraction: $0) }
                ),
                endFraction: Binding(
                    get: { viewModel.endFraction },
                    set: { viewModel.updateTrimEnd(fraction: $0) }
                ),
                startFractionAtGestureStart: viewModel.startFractionAtGestureStart,
                endFractionAtGestureStart:   viewModel.endFractionAtGestureStart,
                onGestureStart:              { viewModel.captureGestureStart() },
                thumbnails:                  viewModel.thumbnails,
                thumbnailCount:              viewModel.thumbnailCount,
                duration:                    viewModel.duration
            )
            .padding(.horizontal)

            actionRow
        }
        .padding(.top, 14)
        .padding(.bottom, 24)
    }

    // MARK: - Timecode Row

    private var timecodeRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Start")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(formatted(viewModel.startTime))
                    .font(.caption.monospacedDigit())
            }

            Spacer()

            VStack(spacing: 2) {
                Text("Duration")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(formatted(viewModel.trimDuration))
                    .font(.caption.monospacedDigit().bold())
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text("End")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(formatted(viewModel.endTime))
                    .font(.caption.monospacedDigit())
            }
        }
        .padding(.horizontal)
    }

    // MARK: - Action Row

    private var actionRow: some View {
        HStack(spacing: 20) {
            // Play / Pause
            Button {
                viewModel.togglePlayback()
            } label: {
                Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(Circle())
            }
            .disabled(viewModel.isLoadingAsset)

            Spacer()

            // Confirm trim and advance to dubbing
            Button {
                Task { await performTrim() }
            } label: {
                if viewModel.isProcessingTrim {
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(.white)
                        Text("Trimming…")
                    }
                    .frame(minWidth: 140)
                } else {
                    Label("Trim & Dub", systemImage: "scissors")
                        .frame(minWidth: 140)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.isLoadingAsset || viewModel.isProcessingTrim)
        }
        .padding(.horizontal)
    }

    // MARK: - Helpers

    private func performTrim() async {
        do {
            let url = try await viewModel.exportTrimmed()
            onTrimComplete(url)
        } catch {
            viewModel.trimError = error
        }
    }

    private func formatted(_ time: CMTime) -> String {
        guard time.isValid, !time.isIndefinite, !time.isNegativeInfinity else { return "0:00" }
        let s = max(0, Int(CMTimeGetSeconds(time)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
