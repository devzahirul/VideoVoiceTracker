import SwiftUI

// MARK: - DubbingView

struct DubbingView: View {

    @State private var viewModel: DubbingViewModel
    let trimmedVideoURL: URL
    var onDubbingComplete: (URL) -> Void

    @State private var selectedLanguage: SupportedLanguage = .default
    @State private var completedVideoURL: URL?
    @State private var showShareSheet = false

    // MARK: - Init

    init(
        trimmedVideoURL: URL,
        engine:  MediaProcessingEngine,
        network: AIDubbingNetworkManager,
        onDubbingComplete: @escaping (URL) -> Void
    ) {
        self.trimmedVideoURL   = trimmedVideoURL
        self.onDubbingComplete = onDubbingComplete
        _viewModel = State(
            wrappedValue: DubbingViewModel(engine: engine, network: network)
        )
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if case .idle = viewModel.phase {
                    languageCard
                }

                pipelineCard

                transcriptCards

                actionArea
            }
            .padding()
        }
        .navigationTitle("AI Dubbing")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: viewModel.phase) { _, newPhase in
            if case .completed(let url) = newPhase {
                completedVideoURL = url
                showShareSheet = true
                onDubbingComplete(url)
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let url = completedVideoURL {
                ActivitySheet(items: [url])
            }
        }
        .alert("Dubbing Failed", isPresented: Binding(
            get: { viewModel.processingError != nil },
            set: { if !$0 { viewModel.processingError = nil } }
        )) {
            Button("Try Again") {
                viewModel.startDubbing(trimmedVideoURL: trimmedVideoURL, language: selectedLanguage)
            }
            Button("Cancel", role: .cancel) { viewModel.processingError = nil }
        } message: {
            Text(viewModel.processingError?.localizedDescription ?? "An unknown error occurred.")
        }
    }

    // MARK: - Language Card

    private var languageCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Target Language", systemImage: "globe")
                .font(.headline)

            Picker("Language", selection: $selectedLanguage) {
                ForEach(SupportedLanguage.catalog) { lang in
                    Text(lang.displayName).tag(lang)
                }
            }
            .pickerStyle(.menu)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Pipeline Progress Card

    private var pipelineCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Pipeline")
                .font(.headline)
                .padding(.bottom, 12)

            ForEach(Array(pipelineRows.enumerated()), id: \.offset) { offset, row in
                PipelineStepRow(
                    icon:   row.icon,
                    title:  row.title,
                    state:  stepState(for: offset)
                )
                if offset < pipelineRows.count - 1 {
                    Divider().padding(.leading, 44)
                }
            }

            if viewModel.phase.isProcessing || viewModel.phase == .idle {
                ProgressView(value: viewModel.phase.pipelineProgress)
                    .tint(.accentColor)
                    .padding(.top, 12)
                    .animation(.easeInOut, value: viewModel.phase.pipelineProgress)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Transcript Cards

    @ViewBuilder
    private var transcriptCards: some View {
        if !viewModel.transcript.isEmpty {
            InfoCard(title: "Transcript (Whisper)", body: viewModel.transcript, color: .blue)
        }
        if !viewModel.translatedText.isEmpty {
            InfoCard(
                title: "Translation — \(selectedLanguage.displayName)",
                body: viewModel.translatedText,
                color: .purple
            )
        }
    }

    // MARK: - Action Area

    @ViewBuilder
    private var actionArea: some View {
        switch viewModel.phase {
        case .idle:
            Button {
                viewModel.startDubbing(trimmedVideoURL: trimmedVideoURL, language: selectedLanguage)
            } label: {
                Label("Start Dubbing", systemImage: "waveform.badge.mic")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color.accentColor)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }

        case .completed:
            Label("Dubbing Complete!", systemImage: "checkmark.seal.fill")
                .font(.headline)
                .foregroundStyle(.green)
                .padding()

        case .failed:
            EmptyView()   // Handled by .alert

        default:
            VStack(spacing: 14) {
                if viewModel.phase == .mergingTracks {
                    ProgressView(value: Double(viewModel.mergeProgress))
                        .tint(.accentColor)
                } else {
                    ProgressView()
                        .tint(.accentColor)
                }

                Text(viewModel.phase.label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Button("Cancel", role: .destructive) {
                    viewModel.cancel()
                }
                .buttonStyle(.bordered)
            }
            .padding()
        }
    }

    // MARK: - Pipeline step helpers

    private struct PipelineRow {
        let icon:  String
        let title: String
    }

    private let pipelineRows: [PipelineRow] = [
        .init(icon: "waveform",         title: "Extract Audio"),
        .init(icon: "text.bubble",      title: "Transcribe (Whisper)"),
        .init(icon: "globe",            title: "Translate (GPT-4o)"),
        .init(icon: "speaker.wave.2",   title: "Generate Speech (ElevenLabs)"),
        .init(icon: "film.stack",       title: "Merge Tracks"),
    ]

    private func stepState(for index: Int) -> PipelineStepState {
        let activeIndex: Int? = {
            switch viewModel.phase {
            case .extractingAudio:   return 0
            case .transcribing:      return 1
            case .translating:       return 2
            case .generatingSpeech:  return 3
            case .mergingTracks:     return 4
            case .completed:         return 5   // all done
            default:                 return nil
            }
        }()
        guard let active = activeIndex else { return .pending }
        if index < active  { return .complete }
        if index == active { return .active }
        return .pending
    }
}

// MARK: - Pipeline Step State

private enum PipelineStepState { case pending, active, complete }

// MARK: - PipelineStepRow

private struct PipelineStepRow: View {
    let icon:  String
    let title: String
    let state: PipelineStepState

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(indicatorColor.opacity(0.15))
                    .frame(width: 36, height: 36)

                Group {
                    switch state {
                    case .pending:
                        Image(systemName: icon)
                            .foregroundStyle(.secondary)
                    case .active:
                        ProgressView()
                            .tint(.accentColor)
                    case .complete:
                        Image(systemName: "checkmark")
                            .fontWeight(.bold)
                            .foregroundStyle(.green)
                    }
                }
                .font(.system(size: 15))
            }

            Text(title)
                .font(.subheadline)
                .foregroundStyle(state == .pending ? .secondary : .primary)

            Spacer()
        }
        .padding(.vertical, 10)
        .animation(.easeInOut(duration: 0.2), value: state == .active)
    }

    private var indicatorColor: Color {
        switch state {
        case .pending:  return .secondary
        case .active:   return .accentColor
        case .complete: return .green
        }
    }
}

// MARK: - InfoCard

private struct InfoCard: View {
    let title: String
    let body:  String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .foregroundStyle(color)
            Text(body)
                .font(.body)
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(color.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .stroke(color.opacity(0.2), lineWidth: 1)
        }
    }
}

// MARK: - ActivitySheet

private struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
