import SwiftUI

/// The song's names and its tempo and key tools, in a sheet so the screen
/// behind it is only ever the sheet and the beat.
struct SongDetailsSheet: View {
    @Environment(SongSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var offsetText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Song") {
                    TextField("Title", text: Binding(
                        get: { session.title },
                        set: { session.title = $0 }
                    ))
                    TextField("Artist", text: Binding(
                        get: { session.artist },
                        set: { session.artist = $0 }
                    ))
                }

                Section("Beat") {
                    TextField("BPM", text: Binding(
                        get: { session.bpm },
                        set: { session.bpm = $0 }
                    ))
                    .keyboardType(.decimalPad)
                    TextField("Key", text: Binding(
                        get: { session.musicalKey },
                        set: { session.musicalKey = $0 }
                    ))

                    Button("Tap tempo") { session.tapTempo() }
                    Button("First beat here") { session.setFirstBeatHere() }
                        .disabled(!session.hasAudio)

                    if let first = session.firstBeat {
                        LabeledContent("First beat", value: Core.formatTime(first, hundredths: true))
                    }
                    if let reference = Core.keyReference(session.musicalKey) {
                        Text(reference)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Button(session.isAnalyzing ? "Listening…" : "Suggest BPM & key") {
                        session.analyzeAudio()
                    }
                    .disabled(!session.hasAudio || session.isAnalyzing)

                    if let result = session.analysisResult {
                        if let bpm = result.bpm {
                            Button("Use \(String(format: "%.1f", bpm)) BPM") {
                                session.bpm = String(format: "%.1f", bpm)
                            }
                        }
                        if let key = result.key {
                            Button("Use \(key)") { session.musicalKey = key }
                        }
                    }
                }

                Section {
                    TextField("Milliseconds", text: $offsetText)
                        .keyboardType(.numbersAndPunctuation)
                } header: {
                    Text("Lyric offset")
                } footer: {
                    Text("Positive moves every timestamp later in the exported .lrc.")
                }
            }
            .navigationTitle("Song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { offsetText = String(session.offsetMs) }
            .onChange(of: offsetText) { _, text in
                if let value = Int(text.trimmingCharacters(in: .whitespaces)) {
                    session.offsetMs = value
                }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}

/// Hooks, images and half a line, kept with the song.
struct SongIdeasSheet: View {
    @Environment(SongSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: Theme.tight) {
                TextEditor(text: Binding(
                    get: { session.notes },
                    set: { session.notes = $0 }
                ))
                .scrollContentBackground(.hidden)
                .font(.system(size: 15, design: .rounded))
                .foregroundStyle(.white)
                .padding(Theme.tight)
                .background(.white.opacity(0.05), in: Theme.tile)

                Text("Kept with the song, and with the project if it is ever synced. The .lrc never carries it.")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .padding(Theme.inset)
            .background { Theme.Backdrop() }
            .navigationTitle("Ideas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}

/// Hands the written `.lrc` to the share sheet, so it can go to Files, Mail or
/// another app without the app needing a document picker of its own.
struct ExportSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: Theme.block) {
            Theme.SectionLabel(text: "Export")

            Text(url.lastPathComponent)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            ShareLink(item: url) {
                Label("Share the .lrc", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .tint(Theme.accent)

            Button("Done") { dismiss() }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
        }
        .padding(Theme.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Theme.Backdrop() }
        .presentationDetents([.height(260)])
        .preferredColorScheme(.dark)
    }
}

/// Settings on the phone: the same three choices the Mac keeps, with the
/// battery cost of the first one spelled out.
struct MobileSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Preference.livingGradient) private var living = Preference.livingGradientDefault
    @AppStorage(Preference.snapToBeat) private var snap = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Living backdrop", isOn: $living)
                } header: {
                    Text("Backdrop")
                } footer: {
                    Text("The glow behind the window breathes slowly; the colours never change. Off by default — a still window is the cheapest thing this app can draw.")
                }

                Section {
                    Toggle("Snap to beat", isOn: $snap)
                } header: {
                    Text("Timing")
                } footer: {
                    Text("A stamp lands on the nearest quarter beat instead of wherever the playhead was. Needs a BPM and a first beat.")
                }

                Section("About") {
                    LabeledContent("Core", value: Core.version)
                }
            }
            .scrollContentBackground(.hidden)
            .background { Theme.Backdrop() }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
