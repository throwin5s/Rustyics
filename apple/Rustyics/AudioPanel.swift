import SwiftUI

/// The beat, and only the beat: the file, the whole track, the eight seconds
/// around the playhead with its numbered bars, and the loop with its bar moves
/// and lead-in. Everything else — the song's details, the ideas pad, the tempo
/// tools, auto-time — is one menu away, so the card keeps one quiet shape beside
/// the sheet.
struct LeftPanel: View {
    @Environment(SongStore.self) private var store
    let onChoose: () -> Void

    @State private var isTargeted = false
    @State private var showingSong = false
    @State private var showingNotes = false
    @State private var confirmAuto = false
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.block) {
            header

            if store.hasAudio {
                track
                label("Track", detail: "Whole song")
                waveform
                label("Zoom", detail: "8 s around the playhead")
                zoom
                LoopPanel()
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
                Text(Core.formatTime(store.duration))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.7))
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
            Button("Tap tempo") { store.tapTempo() }
            Button("Set first beat here") { store.firstBeat = store.playhead; store.persistSoon() }
                .disabled(!store.hasAudio)
            Button(store.isAnalyzing ? "Listening…" : "Suggest BPM & key") { store.analyzeAudio() }
                .disabled(!store.hasAudio || store.isAnalyzing)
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
        .menuIndicator(.hidden)
        .help("Song details, notes, tempo and the timing tools")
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

    /// The whole track, at a height that leaves the card's room for the loop
    /// tools under it. It may grow a little on a tall window, but never into
    /// the wall of waveform that filling the column produced.
    private var waveform: some View {
        WaveformView()
            .frame(minHeight: 70, maxHeight: 160)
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
