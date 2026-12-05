import SwiftUI

/// The beat, and only the beat: the file, tempo and the first downbeat, the whole
/// track, the eight seconds either side of the playhead with its numbered bars,
/// and the loop with its bar moves and lead-in. The song's details, the ideas
/// pad, auto-time and clearing stay one menu away, so the card keeps one quiet
/// shape beside the sheet.
struct LeftPanel: View {
    @Environment(SongStore.self) private var store
    let onChoose: () -> Void

    @State private var isTargeted = false
    @State private var showingSong = false
    @State private var showingNotes = false
    @State private var confirmAuto = false
    @State private var confirmClear = false
    @State private var confirmReplace = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.block) {
            header

            if store.hasAudio {
                // The loop and analysis rows can make the card taller than the
                // shortest window. Scrolling keeps the tools reachable instead
                // of clipping them under the transport.
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: Theme.block) {
                        track
                        tempo
                        label("Track", detail: "Click or drag to seek")
                        waveform
                        label("Zoom", detail: "±8 s · drag to scroll")
                        zoom
                        LoopPanel()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: .infinity)
            } else {
                dropZone
            }
        }
        // The card fills its column, so this panel and the sheet beside it end on
        // the same line and the gap above the transport is the same under both.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(Theme.inset)
        .glassPanel()
        .confirmationDialog("Replace existing timestamps?", isPresented: $confirmAuto) {
            Button("Auto-time", role: .destructive) { store.autoTime() }
        }
        .confirmationDialog("Clear all timestamps?", isPresented: $confirmClear) {
            Button("Clear timestamps", role: .destructive) { store.clearTimes() }
        }
        .confirmationDialog("Replace the audio?", isPresented: $confirmReplace) {
            Button("Replace Audio", role: .destructive) { onChoose() }
        } message: {
            Text("The first beat and loop will be cleared. The lyric sheet stays.")
        }
        .sheet(isPresented: $showingSong) {
            SongDetailsView()
        }
        .sheet(isPresented: $showingNotes) {
            NotesView()
        }
    }

    private var header: some View {
        HStack(spacing: Theme.row) {
            Theme.SectionLabel(text: "Beat")
            Spacer(minLength: Theme.tight)

            if store.isLoading {
                ProgressView().controlSize(.mini)
            } else if store.hasAudio {
                Label(Core.formatTime(store.duration), systemImage: "clock")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.7))
                    .help("Track length")
            }

            menu
        }
    }

    /// One menu for everything the card does not draw.
    private var menu: some View {
        Menu {
            Button("Song details…") { showingSong = true }
            Button("Notes…") { showingNotes = true }
            Divider()
            Button("Auto-time lines") {
                if store.timedCount > 0 { confirmAuto = true } else { store.autoTime() }
            }
            .disabled(store.lines.isEmpty)
            Button("Clear timestamps") { confirmClear = true }
                .disabled(store.timedCount == 0)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 16, height: 16)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .menuIndicator(.visible)
        .help("Song details, notes and the timing tools")
        .accessibilityLabel("Card options")
    }

    // MARK: - The file

    private var track: some View {
        HStack(spacing: Theme.row) {
            ZStack {
                Circle()
                    .fill(Theme.accent.opacity(0.15))
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: Theme.tight) {
                Text(store.audioURL?.lastPathComponent ?? "")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)

            Button(action: chooseAudio) {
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

    /// Tempo and the first downbeat were previously two items in the card's
    /// ellipsis menu, even though the bar grid, loop and snapping need both.
    private var tempo: some View {
        VStack(alignment: .leading, spacing: Theme.tight) {
            HStack(spacing: Theme.row) {
                Theme.SectionLabel(text: "Tempo")
                Spacer(minLength: Theme.tight)
                if store.isAnalyzing {
                    ProgressView().controlSize(.mini)
                } else if let first = store.firstBeat {
                    Text("First beat \(Core.formatTime(first, hundredths: true))")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }

            HStack(spacing: Theme.tight) {
                TextField("BPM", text: bpm)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .medium, design: .rounded).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .frame(width: 54)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.06), in: Capsule())
                    .overlay {
                        if !bpmIsValid {
                            Capsule().strokeBorder(.orange.opacity(0.75), lineWidth: 1)
                        }
                    }
                    .help("Beats per minute (20–400)")

                Button("Tap") { store.tapTempo() }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .help("Tap along with the beat")

                Button { setFirstBeat() } label: {
                    Label("First beat", systemImage: "metronome")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .disabled(!store.hasAudio)
                .help("Set the first downbeat to the playhead")

                Button { store.analyzeAudio() } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .disabled(!store.hasAudio || store.isAnalyzing)
                .help("Suggest the BPM and key from the beat")
            }

            if !bpmIsValid {
                Text("Enter a BPM between 20 and 400.")
                    .font(.system(size: 10.5, design: .rounded))
                    .foregroundStyle(.orange.opacity(0.9))
            }

            if let result = store.analysisResult {
                HStack(spacing: Theme.tight) {
                    if let value = result.bpm {
                        Button("Use \(String(format: "%.1f", value)) BPM") {
                            store.bpm = String(format: "%.1f", value)
                            store.persistSoon()
                        }
                    }
                    if let key = result.key {
                        Button("Use \(key)") {
                            store.musicalKey = key
                            store.persistSoon()
                        }
                    }
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
        }
    }

    private var bpm: Binding<String> {
        Binding(
            get: { store.bpm },
            set: { store.bpm = $0; store.persistSoon() }
        )
    }

    private var bpmIsValid: Bool {
        let text = store.bpm.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || store.beatLength != nil
    }

    private func setFirstBeat() {
        store.firstBeat = store.playhead
        store.persistSoon()
    }

    private func chooseAudio() {
        if store.hasAudio && (store.firstBeat != nil || store.loopStart != nil) {
            confirmReplace = true
        } else {
            onChoose()
        }
    }

    /// The whole track at a compact, legible height. The card scrolls when the
    /// loop and analysis rows add more than the window has room for.
    private var waveform: some View {
        WaveformView()
            .frame(height: 70)
            .padding(Theme.tight)
            .background(.white.opacity(0.05), in: Theme.tile)
    }

    private var zoom: some View {
        ZoomStrip()
            .frame(height: 90)
            .padding(Theme.tight)
            .background(.white.opacity(0.04), in: Theme.tile)
    }

    /// A small title over each strip, so which waveform is which is never a
    /// question: the whole song, then the seconds either side of the playhead.
    private func label(_ title: String, detail: String) -> some View {
        HStack(spacing: Theme.row) {
            Theme.SectionLabel(text: title)
            Spacer(minLength: 0)
            Text(detail)
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
        }
    }

    private var dropZone: some View {
        VStack(spacing: Theme.tight) {
            Image(systemName: "music.note")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text("Drop an audio file")
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Theme.Caption(text: "MP3, M4A, WAV, AIFF, FLAC")
            Button("Choose File…", action: onChoose)
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .padding(.top, Theme.tight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, Theme.block * 2)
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
}
