import SwiftUI

struct RecordingView: View {

    var onRecordingComplete: (URL) -> Void

    // MARK: - State

    @State private var recorder    = ScreenRecorderManager()
    @State private var isRecording = false
    @State private var elapsed     = 0   // seconds
    @State private var recordingError: Error?
    @State private var showError       = false

    // Invalidated on stop — keeps a strong reference during recording
    @State private var ticker: Timer?

    // MARK: - Body

    var body: some View {
        VStack(spacing: 40) {
            Spacer()

            pulsingIndicator

            timerLabel

            recordButton

            Spacer()

            captionText
        }
        .padding(.horizontal, 32)
        .navigationTitle("Screen Recorder")
        .navigationBarTitleDisplayMode(.large)
        .alert("Recording Error", isPresented: $showError, presenting: recordingError) { _ in
            Button("OK", role: .cancel) {}
        } message: { err in
            Text(err.localizedDescription)
        }
    }

    // MARK: - Sub-views

    private var pulsingIndicator: some View {
        ZStack {
            if isRecording {
                Circle()
                    .stroke(Color.red.opacity(0.25), lineWidth: 3)
                    .frame(width: 130, height: 130)
                    .scaleEffect(isRecording ? 1.2 : 1.0)
                    .animation(
                        .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                        value: isRecording
                    )
            }

            Image(systemName: isRecording ? "stop.circle.fill" : "record.circle")
                .resizable()
                .scaledToFit()
                .frame(width: 90, height: 90)
                .foregroundStyle(isRecording ? .red : .primary)
                .symbolEffect(.pulse, isActive: isRecording)
        }
    }

    private var timerLabel: some View {
        Text(formattedElapsed)
            .font(.system(size: 52, weight: .thin, design: .monospaced))
            .foregroundStyle(isRecording ? .red : .secondary)
            .contentTransition(.numericText(countsDown: false))
            .animation(.smooth, value: elapsed)
    }

    private var recordButton: some View {
        Button {
            Task { await toggleRecording() }
        } label: {
            Text(isRecording ? "Stop Recording" : "Start Recording")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(isRecording ? Color.red : Color.accentColor)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    private var captionText: some View {
        Text("ReplayKit captures your entire screen. Grant permission when prompted.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.bottom)
    }

    // MARK: - Actions

    private func toggleRecording() async {
        if isRecording {
            await stopRecording()
        } else {
            await startRecording()
        }
    }

    private func startRecording() async {
        do {
            try await recorder.startRecording()
            isRecording = true
            elapsed = 0
            ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                elapsed += 1
            }
        } catch {
            recordingError = error
            showError = true
        }
    }

    private func stopRecording() async {
        ticker?.invalidate()
        ticker = nil
        isRecording = false
        do {
            let url = try await recorder.stopRecording()
            onRecordingComplete(url)
        } catch {
            recordingError = error
            showError = true
        }
    }

    // MARK: - Helpers

    private var formattedElapsed: String {
        String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
    }
}
