import SwiftUI

/// The beat: the drop zone or the attached file with its waveform, then the
/// names the lyrics export uses. Sized by its content, so it never leaves a
/// hollow half-panel.
struct AudioPanel: View {
    @Environment(SongStore.self) private var store
    let onChoose: () -> Void
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Theme.SectionLabel(text: "Beat")
                Spacer()
                if store.isLoading {
                    ProgressView().controlSize(.mini)
                } else if store.hasAudio {
                    Text(Core.formatTime(store.duration))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }

            if store.hasAudio {
                track
                waveform
            } else {
                dropZone
            }

            fields
        }
        .padding(18)
        .glassPanel()
    }

    // MARK: - The attached file

    private var track: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Theme.accent.opacity(0.15))
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(store.audioURL?.lastPathComponent ?? "")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(store.isLoading ? "Reading the waveform…" : "Ready to play")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
            }
            Spacer(minLength: 4)
            Button(action: onChoose) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.small)
            .help("Replace the audio file")
            .accessibilityLabel("Replace audio file")
        }
    }

    private var waveform: some View {
        WaveformView()
            .frame(height: 76)
            .padding(8)
            .background(.white.opacity(0.05), in: Theme.tile)
    }

    private var dropZone: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text("Drop an audio file")
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Text("MP3, M4A, WAV, AIFF, FLAC")
                .font(.system(size: 10.5, design: .rounded))
                .foregroundStyle(.white.opacity(0.7))
            Button("Choose File…", action: onChoose)
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .background(
            isTargeted ? Theme.accent.opacity(0.16) : Color.white.opacity(0.04),
            in: Theme.tile
        )
        .overlay {
            Theme.tile
                .strokeBorder(isTargeted ? Theme.accent : Color.white.opacity(0.12), lineWidth: 1)
        }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            guard let provider = providers.first else { return false }
            let songStore = store
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    songStore.attach(url)
                }
            }
            return true
        }
    }

    // MARK: - Names

    private var fields: some View {
        VStack(spacing: 10) {
            field("Song title", text: Binding(
                get: { store.title },
                set: { store.title = $0; store.persistSoon() }
            ))
            field("Artist", text: Binding(
                get: { store.artist },
                set: { store.artist = $0; store.persistSoon() }
            ))
            HStack(spacing: 10) {
                field("BPM", text: Binding(
                    get: { store.bpm },
                    set: { store.bpm = $0; store.persistSoon() }
                ))
                field("Key", text: Binding(
                    get: { store.musicalKey },
                    set: { store.musicalKey = $0; store.persistSoon() }
                ))
            }
            HStack {
                Button("Tap tempo") { store.tapTempo() }
                Button("Set first beat here") { store.firstBeat = store.playhead; store.persistSoon() }
                    .disabled(!store.hasAudio)
                if let first = store.firstBeat { Text("First beat: \(Core.formatTime(first, hundredths: true))") }
            }
            .font(.system(size: 11, design: .rounded))
            if let reference = Core.keyReference(store.musicalKey) {
                Text(reference).font(.system(size: 11, design: .rounded)).foregroundStyle(.white.opacity(0.75))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button(store.isAnalyzing ? "Analyzing…" : "Suggest BPM & key") { store.analyzeAudio() }
                    .disabled(!store.hasAudio || store.isAnalyzing)
                if let result = store.analysisResult {
                    if let bpm = result.bpm {
                        Button("Use \(String(format: "%.1f", bpm)) BPM") { store.bpm = String(format: "%.1f", bpm); store.persistSoon() }
                    }
                    if let key = result.key {
                        Button("Use \(key)") { store.musicalKey = key; store.persistSoon() }
                    }
                }
            }
            .font(.system(size: 11, design: .rounded))
            if store.analysisResult != nil {
                Text("Estimates can be wrong; listen and check before applying.")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    private func field(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Theme.SectionLabel(text: label)
            TextField(label, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.white.opacity(0.06), in: Capsule())
        }
    }
}

/// The sheet's numbers and the two timing tools, in their own card so the left
/// column has rhythm instead of one long stretch.
struct TimingPanel: View {
    @Environment(SongStore.self) private var store

    @State private var confirmAuto = false
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Theme.SectionLabel(text: "Timing")
            numbers

            HStack(spacing: 10) {
                Button { if store.timedCount > 0 { confirmAuto = true } else { store.autoTime() } } label: {
                    Label("Auto-time", systemImage: "clock.arrow.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(store.lines.isEmpty)
                .help("Spread the written lines evenly across the whole track")

                Button { confirmClear = true } label: {
                    Label("Clear", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(store.timedCount == 0)
                .help("Take every time off the sheet")
            }

            if let name = store.projectName {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(Theme.accent.opacity(0.9))
            }


        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .glassPanel()
        .confirmationDialog("Replace existing timestamps?", isPresented: $confirmAuto) {
            Button("Auto-time", role: .destructive) { store.autoTime() }
        }
        .confirmationDialog("Clear all timestamps?", isPresented: $confirmClear) {
            Button("Clear timestamps", role: .destructive) { store.clearTimes() }
        }
    }

    private var numbers: some View {
        HStack(spacing: 0) {
            stat("Lines", "\(store.lines.count)")
            divider
            stat("Timed", "\(store.timedCount)")
            divider
            stat("Length", store.hasAudio ? Core.formatTime(store.duration) : "—")
        }
        .background(.white.opacity(0.05), in: Theme.tile)
    }

    private var divider: some View {
        Rectangle()
            .fill(.white.opacity(0.08))
            .frame(width: 1, height: 26)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Theme.SectionLabel(text: label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}
