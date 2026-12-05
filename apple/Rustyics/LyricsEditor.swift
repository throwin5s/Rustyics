import SwiftUI

/// The sheet. Every row takes a time from the playhead, either by clicking its
/// stamp chip or with the Stamp button in the transport.
struct LyricsEditor: View {
    @Environment(SongStore.self) private var store
    let onImport: () -> Void
    let onExport: () -> Void
    @FocusState private var focused: LyricLine.ID?
    /// Which history sheet is open: every line's, or one line's.
    @State private var historyTarget: HistoryTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            sheet
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            if let focused { store.focusedLineID = focused }
        }
        .onChange(of: focused) { _, value in
            // Keep the last edited row as the Stamp target after focus leaves
            // (clicking the transport, for example); another row replaces it.
            if let value { store.focusedLineID = value }
            store.endTextEdit()
        }
        .onDisappear { store.focusedLineID = nil }
        .sheet(item: $historyTarget) { target in
            LineHistorySheet(lineID: target.lineID)
        }
        .glassPanel()
    }

    private var header: some View {
        HStack(spacing: Theme.row) {
            VStack(alignment: .leading, spacing: Theme.tight) {
                Theme.SectionLabel(text: "Lyrics")
                Theme.Caption(text: store.lines.isEmpty ? "No lines yet" : "\(store.lines.count) lines · \(store.timedCount) timed")
            }
            Spacer(minLength: Theme.row)

            Menu {
                Button("Import a .lrc…", action: onImport)
                Button("Export a .lrc…", action: onExport)
                    .disabled(store.timedCount == 0)
                Divider()
                Button("Line history…") { historyTarget = .all }
                Divider()
                Toggle("Follow the playhead", isOn: Binding(
                    get: { store.followsPlayhead },
                    set: { store.followsPlayhead = $0 }
                ))
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 16, height: 16)
            }
            .menuStyle(.button)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .menuIndicator(.visible)
            .help("Import, export, line history and following the playhead")
            .accessibilityLabel("Sheet options")

            Button {
                focused = store.addLine()
            } label: {
                Label("Add line", systemImage: "plus")
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
        }
        .padding(.horizontal, Theme.inset)
        .padding(.top, Theme.inset)
        .padding(.bottom, Theme.block)
    }

    @ViewBuilder
    private var sheet: some View {
        if store.lines.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: Theme.tight) {
                        ForEach(store.lines) { line in
                            LyricsRow(
                                line: line,
                                focused: $focused,
                                isStampTarget: store.stampTargetID == line.id,
                                onHistory: { historyTarget = .line(line.id) }
                            )
                        }
                        addRow
                    }
                    .padding(.horizontal, Theme.inset)
                    .padding(.bottom, Theme.inset)
                }
                .scrollIndicators(.never)
                .onChange(of: store.currentLineID) { _, id in
                    guard store.followsPlayhead, store.isPlaying, let id else { return }
                    withAnimation(.smooth(duration: 0.3)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
                .onChange(of: store.stampPulse) { _, _ in
                    // Stamping from the transport should hand focus back to the
                    // sheet, otherwise the still-focused old row can fight the
                    // scroll to the next target.
                    focused = nil
                    guard let id = store.stampTargetID else { return }
                    withAnimation(.smooth(duration: 0.25)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }

    /// The end of the sheet is a way to keep writing, rather than dead space.
    private var addRow: some View {
        Button {
            focused = store.addLine()
        } label: {
            HStack(spacing: Theme.tight) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                Text("Add a line")
                    .font(.system(size: 13, design: .rounded))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white.opacity(0.7))
            .padding(.horizontal, Theme.block)
            .padding(.vertical, Theme.row)
            .frame(maxWidth: .infinity)
            .background(Color.white.opacity(0.02), in: Theme.tile)
            .contentShape(Theme.tile)
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        VStack(spacing: Theme.block) {
            ZStack {
                Circle()
                    .fill(Theme.accent.opacity(0.12))
                Image(systemName: "text.quote")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 68, height: 68)

            VStack(spacing: Theme.tight) {
                Text("Your lyric sheet is empty")
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Attach a beat, write a line, and press Return for the next one. ⌘T stamps the line at the playhead.")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 470)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                focused = store.addLine()
            } label: {
                Label("Write the first line", systemImage: "pencil")
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(Theme.accent)
            .padding(.top, Theme.tight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Theme.inset)
    }
}

/// Which history sheet is open: every line's, or one line's. `LyricLine.ID` is a
/// plain string, which `sheet(item:)` cannot identify on its own.
private enum HistoryTarget: Identifiable {
    case all
    case line(String)

    var id: String {
        switch self {
        case .all: "all"
        case .line(let line): "line-\(line)"
        }
    }

    var lineID: String? {
        switch self {
        case .all: nil
        case .line(let line): line
        }
    }
}

private struct LyricsRow: View {
    let line: LyricLine
    @FocusState.Binding var focused: LyricLine.ID?
    let isStampTarget: Bool
    let onHistory: () -> Void
    @Environment(SongStore.self) private var store
    @State private var hovering = false
    @State private var showTimeEditor = false
    @State private var editingTime = ""

    var body: some View {
        HStack(spacing: Theme.row) {
            Button(action: stampOrSeek) {
                stampChip
            }
            .buttonStyle(.plain)
            .help(line.isTimed ? "Jump to this line" : "Stamp this line at the playhead")
            .accessibilityLabel(line.isTimed ? "Jump to timestamp \(line.stampLabel)" : "Stamp line at playhead")
            .disabled(!store.hasAudio)

            TextField("Write a line…", text: text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 17.5, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1...4)
                .focused($focused, equals: line.id)
                .onSubmit {
                    focused = store.addLine(after: line.id)
                }

            Group {
                HStack(spacing: Theme.tight) {
                    nudge(-0.1, symbol: "minus", help: "Earlier by a tenth of a second")
                    nudge(0.1, symbol: "plus", help: "Later by a tenth of a second")
                }
                .opacity(showsNudges ? 1 : 0)
                .allowsHitTesting(showsNudges)
                .animation(.easeOut(duration: 0.12), value: showsNudges)

                // The slot is always reserved, so the text never reflows when
                // history first appears or when the row gains or loses focus.
                ZStack {
                    if !store.history.versions(for: line.id).isEmpty {
                        Button(action: onHistory) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.small)
                        .help("Earlier versions of this line")
                        .accessibilityLabel("Line history")
                    }
                }
                .frame(width: 24, height: 24)

                Menu {
                    Button("Line history…") { onHistory() }
                    Divider()
                    Button("Set timestamp to playhead") { store.stamp(line.id) }
                    if let time = line.start {
                        Button("Earlier by 0.1 seconds") { store.stamp(line.id, at: max(0, time - 0.1)) }
                        Button("Later by 0.1 seconds") { store.stamp(line.id, at: time + 0.1) }
                        if let beat = store.beatLength {
                            Button("Earlier by one beat") { store.stamp(line.id, at: max(0, time - beat)) }
                            Button("Later by one beat") { store.stamp(line.id, at: time + beat) }
                        }
                    }
                    if store.loopStart != nil {
                        Button("Put in the loop's bar") { store.dedicateToLoopBar(line.id) }
                    }
                    if let bar = line.start.flatMap({ store.barNumber(at: $0) }) {
                        Button("Loop this line's bar") { store.loopBar(bar) }
                    }
                    Button("Edit timestamp…") {
                        editingTime = line.start.map { Core.formatTime($0, hundredths: true) } ?? "0:00"
                        showTimeEditor = true
                    }
                    Divider()
                    Button("Clear timestamp") { store.clearTime(line.id) }
                        .disabled(!line.isTimed)
                    Button("Delete line", role: .destructive) { store.remove(line.id) }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Line history, timestamp and row options")
                .accessibilityLabel("Line options")
            }
        }
        .alert("Timestamp", isPresented: $showTimeEditor) {
            TextField("1:05.24", text: $editingTime)
            Button("Cancel", role: .cancel) { }
            Button("Set") {
                if let value = Core.parseTime(editingTime) {
                    store.stamp(line.id, at: value)
                } else {
                    store.errorMessage = "Enter a time like 1:05.24, or seconds like 65.24."
                }
            }
        }
        .padding(.horizontal, Theme.block)
        .padding(.vertical, Theme.row)
        .background(background, in: Theme.tile)
        .overlay(alignment: .leading) {
            if isCurrent {
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: 3)
                    .padding(.vertical, Theme.row)
                    .padding(.leading, 2)
            }
        }
        .overlay {
            if focused == line.id {
                Theme.tile.strokeBorder(Theme.accent.opacity(0.5), lineWidth: 1)
            } else if isStampTarget {
                Theme.tile.strokeBorder(Theme.accent.opacity(0.28), lineWidth: 1)
            }
        }
        .onHover { hovering = $0 }
    }

    private var isCurrent: Bool {
        store.hasAudio && store.currentLineID == line.id
    }

    private var background: Color {
        if isCurrent { return Theme.accent.opacity(0.14) }
        if hovering { return Color.white.opacity(0.05) }
        return Color.white.opacity(0.025)
    }

    private var text: Binding<String> {
        Binding(
            get: { line.text },
            set: { store.update(line.id, text: $0) }
        )
    }

    private var stampChip: some View {
        HStack(spacing: 3) {
            if !line.isTimed {
                Image(systemName: "clock")
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(line.isTimed ? line.stampLabel : "Stamp")
                .font(.system(
                    size: line.isTimed ? 11.5 : 10.5,
                    weight: .medium,
                    design: line.isTimed ? .monospaced : .rounded
                ))
                .lineLimit(1)
        }
        .foregroundStyle(chipColor)
        .frame(width: 58, alignment: .center)
        .padding(.vertical, Theme.tight)
        .background(chipBackground, in: Capsule())
        .contentShape(Capsule())
    }

    private var chipColor: Color {
        if line.isTimed { return Theme.accent }
        return isStampTarget ? Theme.accent : Color.white.opacity(0.7)
    }

    private var chipBackground: Color {
        if isStampTarget { return Theme.accent.opacity(0.22) }
        return Color.white.opacity(0.06)
    }

    private var showsNudges: Bool {
        (hovering || focused == line.id) && line.isTimed
    }

    /// The two chips that move a stamped line by a tenth of a second, on hover.
    private func nudge(_ seconds: Double, symbol: String, help: String) -> some View {
        Button {
            guard let time = line.start else { return }
            store.stamp(line.id, at: max(0, time + seconds))
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .frame(width: 14, height: 14)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .disabled(!line.isTimed)
        .help(help)
        .accessibilityLabel(help)
    }

    private func stampOrSeek() {
        guard store.hasAudio else { return }
        if let start = line.start { store.seek(to: start) }
        else { store.stamp(line.id) }
    }
}
