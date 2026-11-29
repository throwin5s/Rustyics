import SwiftUI

/// The floating glass transport at the bottom of the window.
struct PlayerBar: View {
    @Environment(SongStore.self) private var store

    var body: some View {
        HStack(spacing: Theme.gap) {
            HStack(spacing: 8) {
                Button { store.skip(-10) } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .disabled(!store.hasAudio)
                .help("Back ten seconds (Option-Left)")
                .accessibilityLabel("Back ten seconds")
                .keyboardShortcut(.leftArrow, modifiers: .option)

                // Without a beat the prominent style would wash the glyph out,
                // so the button falls back to plain glass until one is attached.
                if store.hasAudio {
                    Button(action: store.togglePlay) { playGlyph }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.circle)
                        .tint(Theme.accent)
                        .help(store.isPlaying ? "Pause" : "Play")
                        .accessibilityLabel(store.isPlaying ? "Pause" : "Play")
                        .keyboardShortcut("p", modifiers: .command)
                } else {
                    Button(action: store.togglePlay) { playGlyph }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .disabled(true)
                        .help("Attach a beat to play")
                }

                Button { store.skip(10) } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .disabled(!store.hasAudio)
                .help("Forward ten seconds (Option-Right)")
                .accessibilityLabel("Forward ten seconds")
                .keyboardShortcut(.rightArrow, modifiers: .option)
            }

            Text(Core.formatTime(store.playhead))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.white.opacity(0.78))
                .frame(width: 50, alignment: .trailing)

            Slider(value: Binding(get: { store.playhead }, set: { store.seek(to: $0) }), in: 0...max(store.duration, 0.01))
                .disabled(!store.hasAudio)
                .accessibilityLabel("Playback position")
                .accessibilityValue(Core.formatTime(store.playhead))

            Text(Core.formatTime(store.duration))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.white.opacity(0.42))
                .frame(width: 50, alignment: .leading)

            Menu {
                Button("Set loop start at playhead") { store.loopStart = store.playhead; store.loopEnd = nil }
                Button("Set loop end at playhead") {
                    if let start = store.loopStart, store.playhead > start { store.loopEnd = store.playhead }
                    else { store.errorMessage = "Set the loop start first, then choose an end after it." }
                }
                Divider()
                ForEach([1, 2, 4, 8], id: \.self) { bars in
                    Button("Loop \(bars) bar\(bars == 1 ? "" : "s") from current bar (4/4)") { store.loopBars(bars) }
                        .disabled(store.beatLength == nil || store.firstBeat == nil)
                }
                Button("Clear loop") { store.loopStart = nil; store.loopEnd = nil }
            } label: { Label(store.loopEnd == nil ? "Loop" : "Loop on", systemImage: "repeat") }
            .disabled(!store.hasAudio)
            .help("Set loop start and end at the playhead")

            VStack(alignment: .leading, spacing: 2) {
                Text("NEXT TO STAMP")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
                Text(stampTarget)
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 135, alignment: .leading)
            .accessibilityElement(children: .combine)

            Button { store.stampAtPlayhead() } label: {
                Label("Stamp", systemImage: "clock")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(!store.hasAudio || nextUntimedIndex == nil)
            .help("Next to stamp: \(stampTarget)")
            .keyboardShortcut("t", modifiers: .command)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassPanel()
    }

    private var nextUntimedIndex: Int? { store.lines.firstIndex(where: { $0.start == nil }) }

    private var stampTarget: String {
        guard let index = nextUntimedIndex else { return store.lines.isEmpty ? "No lines yet" : "All lines timed" }
        let text = store.lines[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(index + 1). " + (text.isEmpty ? "Empty line" : text)
    }

    private var playGlyph: some View {
        Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
            .font(.system(size: 16, weight: .bold))
            .frame(width: 38, height: 38)
    }
}

