import SwiftUI
import UniformTypeIdentifiers

/// One song, phone-shaped: the sheet down the screen, the beat and the transport
/// under the thumb, and the stage one tap away.
struct SongScreen: View {
    @Environment(SongLibrary.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    let songID: String

    @State private var session: SongSession?
    @FocusState private var focused: LyricLine.ID?
    @State private var showingStage = false
    @State private var showingDetails = false
    @State private var showingIdeas = false
    @State private var pickingBeat = false
    @State private var pickingLRC = false
    @State private var exported: URL?
    @State private var confirmingImport = false
    @State private var confirmingAuto = false
    @State private var confirmingClear = false

    var body: some View {
        ZStack {
            Theme.Backdrop()

            if let session {
                VStack(spacing: 0) {
                    header(session)
                    beatStrip(session)
                    sheet(session)
                }
                .environment(session)
                .safeAreaInset(edge: .bottom, spacing: 0) { transport(session) }
                .fullScreenCover(isPresented: $showingStage) {
                    MobileStageView()
                }
                .sheet(isPresented: $showingDetails) { SongDetailsSheet() }
                .sheet(isPresented: $showingIdeas) { SongIdeasSheet() }
                .sheet(isPresented: Binding(get: { exported != nil }, set: { if !$0 { exported = nil } })) {
                    if let exported { ExportSheet(url: exported) }
                }
                .fileImporter(isPresented: $pickingBeat, allowedContentTypes: [.audio]) { result in
                    if case .success(let url) = result { session.attachBeat(from: url) }
                }
                .fileImporter(isPresented: $pickingLRC, allowedContentTypes: [.plainText]) { result in
                    guard case .success(let url) = result else { return }
                    guard let text = library.readText(from: url) else {
                        session.errorMessage = "Could not read \(url.lastPathComponent)."
                        return
                    }
                    session.importLRC(text)
                }
                .confirmationDialog(
                    "Replace the current lyric sheet?",
                    isPresented: $confirmingImport,
                    titleVisibility: .visible
                ) {
                    Button("Choose a .lrc", role: .destructive) { pickingLRC = true }
                } message: {
                    Text("Importing replaces these lines and their timestamps.")
                }
                .confirmationDialog(
                    "Replace existing timestamps?",
                    isPresented: $confirmingAuto,
                    titleVisibility: .visible
                ) {
                    Button("Auto-time", role: .destructive) { session.autoTime() }
                }
                .confirmationDialog(
                    "Clear all timestamps?",
                    isPresented: $confirmingClear,
                    titleVisibility: .visible
                ) {
                    Button("Clear timestamps", role: .destructive) { session.clearTimes() }
                }
                .alert("Rustyics", isPresented: Binding(
                    get: { session.errorMessage != nil },
                    set: { if !$0 { session.errorMessage = nil } }
                )) {
                    Button("OK") { session.errorMessage = nil }
                } message: {
                    Text(session.errorMessage ?? "")
                }
            } else {
                ProgressView()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if session == nil {
                session = SongSession(library: library, songID: songID)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            session?.setForeground(phase != .background)
        }
        .onDisappear { session?.saveNow() }
    }

    // MARK: - Header

    private func header(_ session: SongSession) -> some View {
        VStack(alignment: .leading, spacing: Theme.tight) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.row) {
                TextField("Song title", text: Binding(
                    get: { session.title },
                    set: { session.title = $0 }
                ))
                .font(.system(size: 25, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .textFieldStyle(.plain)
                .submitLabel(.done)

                Spacer(minLength: 0)

                Button { showingStage = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Stage")
            }

            HStack(spacing: Theme.row) {
                Text(subtitle(session))
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)

                Spacer(minLength: 0)

                if session.isLoading {
                    ProgressView().controlSize(.mini)
                }

                menu(session)

                Button {
                    focused = session.addLine(after: focused)
                } label: {
                    Label("Add line", systemImage: "plus")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, Theme.margin)
        .padding(.top, Theme.block)
        .padding(.bottom, Theme.row)
    }

    private func subtitle(_ session: SongSession) -> String {
        if session.lines.isEmpty { return "No lines yet" }
        let beat = session.hasAudio ? Core.formatTime(session.duration) : "No beat"
        return "\(session.lines.count) lines · \(session.timedCount) timed · \(beat)"
    }

    private func menu(_ session: SongSession) -> some View {
        Menu {
            Button { showingDetails = true } label: { Label("Song details", systemImage: "music.note") }
            Button { showingIdeas = true } label: { Label("Ideas", systemImage: "lightbulb") }

            Divider()

            Button { pickingBeat = true } label: {
                Label(session.hasAudio ? "Replace beat" : "Attach beat", systemImage: "waveform")
            }
            Button { startImport(session) } label: {
                Label("Import .lrc", systemImage: "square.and.arrow.down")
            }
            Button { exported = session.exportFile() } label: {
                Label("Export .lrc", systemImage: "square.and.arrow.up")
            }
            .disabled(session.timedCount == 0)

            Divider()

            Button {
                if session.timedCount > 0 { confirmingAuto = true } else { session.autoTime() }
            } label: {
                Label("Auto-time lines", systemImage: "clock.arrow.circlepath")
            }
            .disabled(session.lines.isEmpty)

            Button { confirmingClear = true } label: {
                Label("Clear timestamps", systemImage: "eraser")
            }
            .disabled(session.timedCount == 0)

            Divider()

            Toggle(isOn: Binding(
                get: { session.followsPlayhead },
                set: { session.followsPlayhead = $0 }
            )) {
                Label("Follow the playhead", systemImage: "arrow.down.to.line")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .menuIndicator(.hidden)
        .accessibilityLabel("Song options")
    }

    /// The beat's shape, a finger-width tall, with the playhead on it. With no
    /// beat attached the same strip is the way to add one.
    @ViewBuilder
    private func beatStrip(_ session: SongSession) -> some View {
        Group {
            if session.hasAudio {
                MobileWaveform(
                    peaks: session.peaks,
                    progress: session.progress,
                    isLoading: session.isLoading,
                    onSeek: { fraction in session.seek(to: fraction * session.duration) }
                )
                .frame(height: 40)
            } else {
                Button { pickingBeat = true } label: {
                    HStack(spacing: Theme.tight) {
                        Image(systemName: "waveform.badge.plus")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Attach a beat")
                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, Theme.block)
                    .frame(height: 40)
                    .background(.white.opacity(0.04), in: Theme.tile)
                    .contentShape(Theme.tile)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Theme.margin)
        .padding(.bottom, Theme.tight)
    }

    // MARK: - Sheet

    private func sheet(_ session: SongSession) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: Theme.tight) {
                    ForEach(session.lines) { line in
                        row(session, line)
                            .id(line.id)
                    }
                    addRow(session)
                }
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, Theme.block)
            }
            .scrollIndicators(.never)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: session.currentLineID) { _, id in
                guard session.followsPlayhead, session.isPlaying, let id else { return }
                withAnimation(.smooth(duration: 0.3)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    private func row(_ session: SongSession, _ line: LyricLine) -> some View {
        HStack(alignment: .top, spacing: Theme.row) {
            Button {
                guard session.hasAudio else { return }
                if let start = line.start {
                    session.seek(to: start)
                } else {
                    session.stamp(line.id)
                }
            } label: {
                Text(line.stampLabel)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(line.isTimed ? Theme.accent : Color.white.opacity(0.6))
                    .frame(width: 56)
                    .padding(.vertical, 7)
                    .background(.white.opacity(0.06), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!session.hasAudio)
            .accessibilityLabel(line.isTimed ? "Jump to \(line.stampLabel)" : "Stamp at the playhead")

            TextField("Write a line…", text: Binding(
                get: { line.text },
                set: { session.update(line.id, text: $0) }
            ), axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 17, design: .rounded))
            .foregroundStyle(.white)
            .lineLimit(1...4)
            .focused($focused, equals: line.id)
            .padding(.vertical, 4)
        }
        .padding(.horizontal, Theme.block)
        .padding(.vertical, Theme.row)
        .background(background(session, line), in: Theme.tile)
        .overlay(alignment: .leading) {
            if session.hasAudio && session.currentLineID == line.id {
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: 3)
                    .padding(.vertical, Theme.row)
                    .padding(.leading, 2)
            }
        }
        .contextMenu {
            Button { session.stamp(line.id) } label: {
                Label("Timestamp at the playhead", systemImage: "clock")
            }
            if let time = line.start {
                Button { session.stamp(line.id, at: max(0, time - 0.1)) } label: {
                    Label("Earlier by 0.1s", systemImage: "chevron.left")
                }
                Button { session.stamp(line.id, at: time + 0.1) } label: {
                    Label("Later by 0.1s", systemImage: "chevron.right")
                }
                Button { session.clearTime(line.id) } label: {
                    Label("Clear timestamp", systemImage: "xmark.circle")
                }
            }
            Divider()
            Button(role: .destructive) { session.remove(line.id) } label: {
                Label("Delete line", systemImage: "trash")
            }
        }
    }

    private func background(_ session: SongSession, _ line: LyricLine) -> Color {
        if session.hasAudio && session.currentLineID == line.id { return Theme.accent.opacity(0.14) }
        return Color.white.opacity(0.03)
    }

    private func addRow(_ session: SongSession) -> some View {
        Button {
            focused = session.addLine(after: session.lines.last?.id)
        } label: {
            HStack(spacing: Theme.tight) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                Text("Add a line")
                    .font(.system(size: 13, design: .rounded))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white.opacity(0.65))
            .padding(.horizontal, Theme.block)
            .padding(.vertical, Theme.row)
            .frame(maxWidth: .infinity)
            .background(Color.white.opacity(0.02), in: Theme.tile)
            .contentShape(Theme.tile)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Transport

    private func transport(_ session: SongSession) -> some View {
        VStack(spacing: Theme.tight) {
            HStack(spacing: Theme.tight) {
                Text(Core.formatTime(session.playhead))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 44, alignment: .trailing)

                Slider(
                    value: Binding(get: { session.playhead }, set: { session.seek(to: $0) }),
                    in: 0...max(session.duration, 0.01)
                )
                .disabled(!session.hasAudio)
                .accessibilityLabel("Playback position")

                Text(Core.formatTime(session.duration))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.42))
                    .frame(width: 44, alignment: .leading)
            }

            HStack(spacing: Theme.block) {
                Button { session.skip(-10) } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .disabled(!session.hasAudio)
                .accessibilityLabel("Back ten seconds")

                if session.hasAudio {
                    Button(action: session.togglePlay) { playGlyph(session) }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.circle)
                        .tint(Theme.accent)
                        .accessibilityLabel(session.isPlaying ? "Pause" : "Play")
                } else {
                    Button(action: session.togglePlay) { playGlyph(session) }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .disabled(true)
                        .accessibilityLabel("Play")
                }

                Button { session.skip(10) } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .disabled(!session.hasAudio)
                .accessibilityLabel("Forward ten seconds")

                Spacer(minLength: Theme.tight)

                Button { session.stampNext() } label: {
                    Label("Stamp", systemImage: "clock")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 6)
                        .frame(height: 44)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .tint(Theme.accent)
                .disabled(!session.hasAudio || session.lines.allSatisfy { $0.start != nil })
                .accessibilityLabel("Stamp the next untimed line")
            }
        }
        .padding(.horizontal, Theme.margin)
        .padding(.top, Theme.tight)
        .padding(.bottom, Theme.tight)
        .background(.black.opacity(0.32))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 1)
        }
    }

    private func playGlyph(_ session: SongSession) -> some View {
        Image(systemName: session.isPlaying ? "pause.fill" : "play.fill")
            .font(.system(size: 18, weight: .bold))
            .frame(width: 50, height: 50)
    }

    private func startImport(_ session: SongSession) {
        if session.lines.isEmpty {
            pickingLRC = true
        } else {
            confirmingImport = true
        }
    }
}
