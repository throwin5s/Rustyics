import SwiftUI

/// The floating glass transport at the bottom of the window.
struct PlayerBar: View {
    @Environment(SongStore.self) private var store
    let onStage: () -> Void

    var body: some View {
        HStack(spacing: Theme.block) {
            HStack(spacing: Theme.tight) {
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

            Button(action: onStage) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .help("Stage: the line big over the beat (⇧⌘S)")
            .accessibilityLabel("Show the stage")

            Button { store.stampAtPlayhead() } label: {
                Label(stampTitle, systemImage: "clock")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(!store.hasAudio || nextUntimedIndex == nil)
            .help("Next to stamp: \(stampTarget)")
            .keyboardShortcut("t", modifiers: .command)
        }
        .padding(.horizontal, Theme.inset)
        .padding(.vertical, Theme.block)
        .glassPanel()
    }

    private var nextUntimedIndex: Int? { store.lines.firstIndex(where: { $0.start == nil }) }

    private var stampTitle: String {
        guard let index = nextUntimedIndex else { return "Stamp" }
        return "Stamp \(index + 1)"
    }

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
