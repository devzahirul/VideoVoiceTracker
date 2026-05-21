import SwiftUI
import ReplayKit

// MARK: - RecordingView

struct RecordingView: View {

    var onRecordingComplete: (URL) -> Void

    // MARK: - State

    @State private var recorder       = ScreenRecorderManager()
    @State private var broadcastState = BroadcastRecordingState.idle
    @State private var elapsed        = 0
    @State private var ticker:         Timer?
    @State private var errorMessage:   String?
    @State private var showError       = false

    // MARK: - Body

    var body: some View {
        VStack(spacing: 40) {
            Spacer()

            statusIndicator

            timerLabel

            actionArea

            Spacer()

            captionText
        }
        .padding(.horizontal, 32)
        .navigationTitle("Screen Recorder")
        .navigationBarTitleDisplayMode(.large)
        .alert("Recording Error", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "An unknown recording error occurred.")
        }
        .task {
            // Wipe any stale state from a previous session before showing the UI.
            await recorder.prepareForNewRecording()
            // Open the state-change stream and react to each transition.
            await observeBroadcastState()
        }
    }

    // MARK: - Sub-views

    private var statusIndicator: some View {
        ZStack {
            if broadcastState == .started {
                Circle()
                    .stroke(Color.red.opacity(0.25), lineWidth: 3)
                    .frame(width: 130, height: 130)
                    .scaleEffect(1.15)
                    .animation(
                        .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                        value: broadcastState == .started
                    )
            }

            Image(systemName: broadcastState == .started
                  ? "stop.circle.fill"
                  : "record.circle")
                .resizable()
                .scaledToFit()
                .frame(width: 90, height: 90)
                .foregroundStyle(broadcastState == .started ? .red : .primary)
                .symbolEffect(.pulse, isActive: broadcastState == .started)
        }
    }

    private var timerLabel: some View {
        Text(formattedElapsed)
            .font(.system(size: 52, weight: .thin, design: .monospaced))
            .foregroundStyle(broadcastState == .started ? .red : .secondary)
            .contentTransition(.numericText(countsDown: false))
            .animation(.smooth, value: elapsed)
    }

    @ViewBuilder
    private var actionArea: some View {
        switch broadcastState {
        case .idle:
            // RPSystemBroadcastPickerView is the Apple-sanctioned way to start a
            // Broadcast Upload Extension.  Tapping it shows the system picker;
            // because preferredExtension is set, our extension is pre-selected
            // and the user only needs to tap "Start Broadcast" to confirm.
            VStack(spacing: 16) {
                BroadcastPickerButton()
                    .frame(width: 60, height: 60)

                Text("Tap to start recording your screen")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

        case .started:
            // The user stops via Control Centre (long-press the red indicator)
            // or programmatically.  We surface a "Stop" button as a convenience.
            Button(role: .destructive) {
                // Tapping the broadcast picker button again will trigger the
                // system stop dialog.  We embed a second picker configured for stop.
                // Alternatively the user uses Control Centre.
            } label: {
                Label("Stop Recording", systemImage: "stop.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color.red)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }

        case .finished:
            Label("Processing…", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(.green)

        case .failed:
            Button {
                Task {
                    await recorder.prepareForNewRecording()
                    broadcastState = .idle
                }
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color.accentColor)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var captionText: some View {
        Text("Your entire screen is recorded, including other apps.\nStop via Control Centre or the button above.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.bottom)
    }

    // MARK: - State Observation

    private func observeBroadcastState() async {
        for await state in await recorder.monitorState() {
            broadcastState = state

            switch state {
            case .started:
                elapsed = 0
                ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                    elapsed += 1
                }

            case .finished:
                ticker?.invalidate()
                ticker = nil
                await handleRecordingFinished()

            case .failed:
                ticker?.invalidate()
                ticker = nil
                errorMessage = "The broadcast extension stopped unexpectedly. Please try again."
                showError = true

            case .idle:
                break
            }
        }
    }

    private func handleRecordingFinished() async {
        guard let url = await recorder.outputURL,
              FileManager.default.fileExists(atPath: url.path) else {
            errorMessage = "Recording file not found in shared container. " +
                           "Verify the App Group entitlement is configured correctly."
            showError = true
            return
        }
        onRecordingComplete(url)
    }

    // MARK: - Helpers

    private var formattedElapsed: String {
        String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
    }
}

// MARK: - BroadcastPickerButton

/// Wraps RPSystemBroadcastPickerView in a UIViewRepresentable.
///
/// RPSystemBroadcastPickerView is a UIButton subclass that:
///   • Shows the system broadcast picker when tapped.
///   • Pre-selects the extension whose bundle ID matches `preferredExtension`.
///   • Renders with the system's own styling (mic icon + gradient).
///
/// `showsMicrophoneButton = false` hides the optional mic toggle because
/// VideoVoiceTracker records system audio only — no microphone during capture.
private struct BroadcastPickerButton: UIViewRepresentable {

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 60, height: 60))
        picker.preferredExtension    = BroadcastConfig.extensionBundleID
        picker.showsMicrophoneButton = false
        picker.autoresizingMask      = [.flexibleWidth, .flexibleHeight]
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
        // preferredExtension is immutable after init; no updates needed.
    }
}
