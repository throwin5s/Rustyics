import SwiftUI

/// The sheet. Every row takes a time from the playhead, either by clicking its
/// stamp chip or with the Stamp button in the transport.
struct LyricsEditor: View {
    @Environment(SongStore.self) private var store
    let onImport: () -> Void
    let onExport: () -> Void
    @FocusState private var focused: LyricLine.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            sheet
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .glassPanel()
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Theme.SectionLabel(text: "Lyrics")
                Text(store.lines.isEmpty ? "No lines yet" : "\(store.lines.count) lines · \(store.timedCount) timed")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
            }
            Spacer(minLength: 12)

            Button(action: onImport) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .help("Import a .lrc lyric sheet")
            .accessibilityLabel("Import lyrics")

            Button(action: onExport) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .disabled(store.timedCount == 0)
            .help(store.timedCount == 0 ? "Add a timestamp before exporting" : "Export these lyrics as a .lrc")
            .accessibilityLabel("Export lyrics")

            Button { store.followsPlayhead.toggle() } label: {
                Label("Follow", systemImage: store.followsPlayhead ? "checkmark.circle.fill" : "circle")
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .help("Scroll the sheet to the line that is playing")

            Button {
                focused = store.addLine()
            } label: {
                Label("Add Line", systemImage: "plus")
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var sheet: some View {
        if store.lines.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(store.lines) { line in
                            LyricsRow(line: line, focused: $focused)
                        }
                        addRow
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 2)
                    .padding(.bottom, 14)
                }
                .scrollIndicators(.never)
                .onChange(of: store.currentLineID) { _, id in
                    guard store.followsPlayhead, store.isPlaying, let id else { return }
                    withAnimation(.smooth(duration: 0.3)) {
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
            HStack(spacing: 7) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                Text("Add a line")
                    .font(.system(size: 13, design: .rounded))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white.opacity(0.7))
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity)
            .background(Color.white.opacity(0.02), in: Theme.tile)
            .contentShape(Theme.tile)
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Theme.accent.opacity(0.12))
                Image(systemName: "text.quote")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 68, height: 68)

            VStack(spacing: 6) {
                Text("Your lyric sheet is empty")
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Attach a beat, then write a line and press Return for the next one. Click a line's time to stamp it at the playhead, or let Auto-time spread the finished sheet across the track.")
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
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }
}

private struct LyricsRow: View {
    let line: LyricLine
    @FocusState.Binding var focused: LyricLine.ID?
    @Environment(SongStore.self) private var store
    @State private var hovering = false
    @State private var showTimeEditor = false
    @State private var editingTime = ""

    var body: some View {
        HStack(spacing: 12) {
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
                Button { store.clearTime(line.id) } label: {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .help("Clear this line's time")
                .accessibilityLabel("Clear timestamp")
                .disabled(!line.isTimed)

                Button { store.remove(line.id) } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .help("Delete this line")
                .accessibilityLabel("Delete line")
                Menu {
                    Button("Set timestamp to playhead") { store.stamp(line.id) }
                    if let time = line.start {
                        Button("Earlier by 0.1 seconds") { store.stamp(line.id, at: max(0, time - 0.1)) }
                        Button("Later by 0.1 seconds") { store.stamp(line.id, at: time + 0.1) }
                        if let beat = store.beatLength {
                            Button("Earlier by one beat") { store.stamp(line.id, at: max(0, time - beat)) }
                            Button("Later by one beat") { store.stamp(line.id, at: time + beat) }
                        }
                    }
                    Button("Edit timestamp…") { editingTime = line.start.map { String(format: "%.2f", $0) } ?? "0"; showTimeEditor = true }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Timestamp options")
            }
        }
        .alert("Timestamp in seconds", isPresented: $showTimeEditor) {
            TextField("Seconds", text: $editingTime)
            Button("Cancel", role: .cancel) { }
            Button("Set") {
                if let value = Double(editingTime), value.isFinite, value >= 0 { store.stamp(line.id, at: value) }
                else { store.errorMessage = "Enter a valid, nonnegative number of seconds." }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(background, in: Theme.tile)
        .overlay(alignment: .leading) {
            if isCurrent {
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: 3)
                    .padding(.vertical, 10)
                    .padding(.leading, 2)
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
        Text(line.stampLabel)
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .foregroundStyle(line.isTimed ? Theme.accent : Color.white.opacity(0.7))
            .frame(width: 58, alignment: .center)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.06), in: Capsule())
            .contentShape(Capsule())
    }

    private func stampOrSeek() {
        guard store.hasAudio else { return }
        if let start = line.start { store.seek(to: start) }
        else { store.stamp(line.id) }
    }
}
