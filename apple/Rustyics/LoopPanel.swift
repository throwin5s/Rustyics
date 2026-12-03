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
            }

            HStack(spacing: Theme.tight) {
                menu

                Spacer(minLength: 0)

                move(-2, symbol: "chevron.backward.2", help: "Move the loop back two bars")
                move(-1, symbol: "chevron.backward", help: "Move the loop back a bar", shortcut: .leftArrow)
                move(1, symbol: "chevron.forward", help: "Move the loop on a bar", shortcut: .rightArrow)
                move(2, symbol: "chevron.forward.2", help: "Move the loop on two bars")
            }

            HStack(spacing: Theme.row) {
                Text("Lead-in")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))

                Picker("Lead-in", selection: Binding(get: { store.leadIn }, set: { store.leadIn = $0 })) {
                    Text("Off").tag(0.0)
                    Text("0.25 s").tag(0.25)
                    Text("0.5 s").tag(0.5)
                    Text("1 s").tag(1.0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Hear a little before the first bar on every pass")
            }
        }
        .padding(Theme.block)
        .background(.white.opacity(0.035), in: Theme.tile)
        .overlay {
            Theme.tile.strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
        }
    }

    /// `Bars 12–13 · 0:24.10–0:28.10`, or a dash while there is no loop. The
    /// wording is the store's, so the panel and any other reader agree.
    private var status: String {
        // Saying why the bar tools are inert beats a caption that would cost the
        // card the height it needs on the shortest window.
        if needsTempo { return "Needs a BPM and first beat" }
        return store.loopDescription ?? "No loop"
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
                Button("Clear loop") { store.clearLoop() }
            }
        } label: {
            Label(store.loopStart == nil ? "Set loop" : "Bars", systemImage: "repeat")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .padding(.horizontal, Theme.row)
                .frame(height: 26)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .menuIndicator(.hidden)
        .help("Set a loop of whole bars, or put its start and end at the playhead")
        .accessibilityLabel("Loop options")
    }

    @ViewBuilder
    private func move(_ bars: Int, symbol: String, help: String, shortcut: KeyEquivalent? = nil) -> some View {
        let button = Button { store.shiftLoop(bars: bars) } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .disabled(store.loopStart == nil || store.loopEnd == nil || needsTempo)
        .help(help)
        .accessibilityLabel(help)

        if let shortcut {
            button.keyboardShortcut(shortcut, modifiers: [.command, .option])
        } else {
            button
        }
    }
}
