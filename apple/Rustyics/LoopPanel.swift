import SwiftUI

/// The loop, out in the open instead of buried in a menu: which bars it covers,
/// arrows that move it a bar or two without changing its length, and a lead-in
/// so the pickup before the first bar is heard once when it starts.
struct LoopPanel: View {
    @Environment(SongStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            HStack(spacing: Theme.row) {
                Theme.SectionLabel(text: "Loop")
                Spacer(minLength: Theme.tight)
                if store.loopLineCount > 0 {
                    Label("\(store.loopLineCount)", systemImage: "text.quote")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.accent)
                        .help(loopLinesHelp)
                }
                Text(status)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(store.loopStart == nil ? 0.45 : 0.7))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(statusHelp)

                Toggle("Loop playback", isOn: Binding(
                    get: { store.loopEnabled },
                    set: { store.loopEnabled = $0 }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(!hasLoop)
                .help(hasLoop
                    ? (store.loopEnabled ? "Loop playback is on" : "Loop playback is off")
                    : "Choose a loop end first")
            }

            HStack(spacing: Theme.tight) {
                menu

                Spacer(minLength: 0)

                move(-1, title: "−1 bar", help: "Move the loop back a bar", shortcut: .leftArrow)
                move(1, title: "+1 bar", help: "Move the loop on a bar", shortcut: .rightArrow)
            }

            if hasLoop {
                HStack(spacing: Theme.row) {
                    Text("Lead-in")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.white.opacity(0.7))

                    Picker("Lead-in", selection: Binding(get: { store.leadIn }, set: { store.leadIn = $0 })) {
                        Text("Off").tag(0.0)
                        Text("0.25 s").tag(0.25)
                        Text("0.5 s").tag(0.5)
                        Text("1.0 s").tag(1.0)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .help("Hear a little before the first bar on every pass")
                }
            }
        }
        .padding(Theme.block)
        .background(.white.opacity(0.035), in: Theme.tile)
        .overlay {
            Theme.tile.strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
        }
    }

    /// `Bars 12–13 · 2 bars`, or the exact times when the loop is off the bar
    /// grid. The wording is the store's, so the panel and any other reader agree.
    private var status: String {
        if store.loopStart != nil && !hasLoop { return "Choose an end" }
        return store.loopDescription ?? "No loop"
    }

    /// The exact times, plus why the bar tools are inert when they are.
    private var statusHelp: String {
        if store.loopStart != nil && !hasLoop {
            return "Move the playhead and choose End at the playhead."
        }
        guard let times = store.loopTimes else { return "No loop set" }
        return needsTempo ? "\(times)\nSet a BPM and first beat to move the loop by bars." : times
    }

    private var hasLoop: Bool {
        store.isLoopComplete
    }

    private var needsTempo: Bool {
        store.beatLength == nil || store.firstBeat == nil
    }

    /// `Bar 12 · “I said goodbye”`, so a bar is recognisable by what is in it.
    private func barLabel(_ bar: Int) -> String {
        let count = store.lineCount(inBar: bar)
        guard let first = store.firstLineText(inBar: bar) else { return "Bar \(bar)" }
        let preview = first.count > 30 ? String(first.prefix(29)) + "…" : first
        return count > 1 ? "Bar \(bar) · \(preview) (+\(count - 1))" : "Bar \(bar) · \(preview)"
    }

    /// The loop's own lyrics, in its badge's tooltip: the words, not just a count.
    private var loopLinesHelp: String {
        guard let start = store.loopStart, let end = store.loopEnd, end > start else {
            return "The loop's bars have no lyrics yet"
        }
        let texts = store.writtenLines
            .filter { ($0.start ?? -1) >= start && ($0.start ?? -1) < end }
            .sorted { ($0.start ?? 0) < ($1.start ?? 0) }
            .map(\.text)
        guard !texts.isEmpty else { return "The loop's bars have no lyrics yet" }
        return "Lyrics here: " + texts.prefix(3).joined(separator: " · ")
    }

    private var menu: some View {
        Menu {
            ForEach([1, 2, 4, 8], id: \.self) { bars in
                Button("\(bars) bar\(bars == 1 ? "" : "s") from the playhead") { store.loopBars(bars) }
                    .disabled(needsTempo)
            }
            if !store.lyricBars.isEmpty {
                Divider()
                Menu("Bars with lyrics") {
                    ForEach(store.lyricBars, id: \.self) { bar in
                        Button(barLabel(bar)) { store.loopBar(bar) }
                    }
                }
                .disabled(needsTempo)
            }
            Divider()
            Button("Start at the playhead") { store.setLoopStart() }
            Button("End at the playhead") { store.setLoopEnd() }
                .disabled(store.loopStart == nil)
            if store.loopStart != nil {
                Divider()
                Button("Move back two bars") { store.shiftLoop(bars: -2) }
                    .disabled(needsTempo || store.loopEnd == nil)
                Button("Move on two bars") { store.shiftLoop(bars: 2) }
                    .disabled(needsTempo || store.loopEnd == nil)
                Button("Clear loop") { store.clearLoop() }
            }
        } label: {
            Label("Loop", systemImage: "repeat")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .padding(.horizontal, Theme.row)
                .frame(height: 26)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .menuIndicator(.visible)
        .fixedSize(horizontal: true, vertical: false)
        .help("Set, move or clear the loop")
        .accessibilityLabel("Loop options")
    }

    private func move(_ bars: Int, title: String, help: String, shortcut: KeyEquivalent) -> some View {
        Button { store.shiftLoop(bars: bars) } label: {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .padding(.horizontal, 8)
                .frame(height: 24)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .disabled(!hasLoop || needsTempo)
        .help(help)
        .accessibilityLabel(help)
        .keyboardShortcut(shortcut, modifiers: [.command, .option])
    }
}
