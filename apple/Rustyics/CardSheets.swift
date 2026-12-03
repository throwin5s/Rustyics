import SwiftUI

/// The song's details — the names the export carries, and the tempo and key
/// tools — in a sheet of their own, so the card beside the sheet is only ever
/// the beat.
struct SongDetailsView: View {
    @Environment(SongStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var offsetText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.block) {
            HStack(spacing: Theme.row) {
                Theme.SectionLabel(text: "Song")
                Spacer(minLength: Theme.row)
                Button("Done") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.accent)
                    .keyboardShortcut(.defaultAction)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.row) {
                    field("Song title", text: Binding(
                        get: { store.title },
                        set: { store.title = $0; store.persistSoon() }
                    ))
                    field("Artist", text: Binding(
                        get: { store.artist },
                        set: { store.artist = $0; store.persistSoon() }
                    ))
                    HStack(spacing: Theme.row) {
                        field("BPM", text: Binding(
                            get: { store.bpm },
                            set: { store.bpm = $0; store.persistSoon() }
                        ))
                        field("Key", text: Binding(
                            get: { store.musicalKey },
                            set: { store.musicalKey = $0; store.persistSoon() }
                        ))
                    }

                    offsetField()

                    HStack(spacing: Theme.row) {
                        Button("Tap tempo") { store.tapTempo() }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .help("Tap along with the beat and the tempo follows")

                        Button("First beat here") { store.firstBeat = store.playhead; store.persistSoon() }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .disabled(!store.hasAudio)
                            .help("Give the first downbeat the playhead's time")

                        Spacer(minLength: 0)
                    }

                    if let first = store.firstBeat {
                        Theme.Caption(text: "First beat: \(Core.formatTime(first, hundredths: true))")
                    }
                    if let reference = Core.keyReference(store.musicalKey) {
                        Theme.Caption(text: reference)
                    }

                    Button { store.analyzeAudio() } label: {
                        Label(store.isAnalyzing ? "Listening…" : "Suggest BPM & key", systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(!store.hasAudio || store.isAnalyzing)
                    .help("Estimate the tempo and key from the beat")

                    if let result = store.analysisResult {
                        HStack(spacing: Theme.row) {
                            if let bpm = result.bpm {
                                Button("Use \(String(format: "%.1f", bpm)) BPM") {
                                    store.bpm = String(format: "%.1f", bpm)
                                    store.persistSoon()
                                }
                            }
                            if let key = result.key {
                                Button("Use \(key)") { store.musicalKey = key; store.persistSoon() }
                            }
                            Spacer(minLength: 0)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
        }
        .padding(Theme.inset + Theme.tight)
        .frame(width: 470, height: 470)
        .background { Theme.Backdrop() }
        .preferredColorScheme(.dark)
    }

    private func field(_ label: String, text: Binding<String>) -> some View {
        capsuleField(label) { TextField(label, text: text) }
    }

    /// The shared capsule chrome: a section label over a field.
    private func capsuleField(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.tight) {
            Theme.SectionLabel(text: label)
            content()
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, Theme.block)
                .padding(.vertical, Theme.row)
                .background(.white.opacity(0.06), in: Capsule())
        }
    }

    /// The offset is typed as text, so a half-typed `-` or `1` is kept instead
    /// of being replaced by the old number.
    private func offsetField() -> some View {
        capsuleField("Lyric offset (ms)") { TextField("0", text: $offsetText) }
            .onChange(of: offsetText) { _, text in
                if let value = Int(text.trimmingCharacters(in: .whitespaces)) {
                    store.offsetMs = value
                    store.persistSoon()
                }
            }
            .onAppear { offsetText = String(store.offsetMs) }
    }
}

/// The ideas pad: hooks, images and half a line, kept with the project.
struct NotesView: View {
    @Environment(SongStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.block) {
            HStack(spacing: Theme.row) {
                Theme.SectionLabel(text: "Ideas")
                Spacer(minLength: Theme.row)
                Button("Done") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.accent)
                    .keyboardShortcut(.defaultAction)
            }

            TextField("Hooks, images, half a line, a rhyme to try…", text: Binding(
                get: { store.notes },
                set: { store.notes = $0; store.persistSoon() }
            ), axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 13, design: .rounded))
            .foregroundStyle(.white)
            .lineLimit(10...22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, Theme.block)
            .padding(.vertical, Theme.row)
            .background(.white.opacity(0.05), in: Theme.tile)

            Theme.Caption(text: "Kept in the project folder and in session recovery. The .lrc never carries it.")
        }
        .padding(Theme.inset + Theme.tight)
        .frame(width: 520, height: 420)
        .background { Theme.Backdrop() }
        .preferredColorScheme(.dark)
    }
}
