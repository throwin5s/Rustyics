import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// `.lrc` has no system type of its own, so it is declared here once.
private let lrcType = UTType(filenameExtension: "lrc") ?? .plainText

struct ContentView: View {
    @Environment(SongStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    @State private var pickingAudio = false
    @State private var importingLRC = false
    @State private var showingGuide = false
    @State private var confirmImport = false
    @State private var confirmExport = false
    @State private var confirmOpen = false
    @State private var showingStage = false

    var body: some View {
        VStack(spacing: Theme.gap) {
            header

            HStack(alignment: .top, spacing: Theme.gap) {
                LeftPanel(onChoose: { pickingAudio = true })
                    .frame(width: 360)

                LyricsEditor(onImport: { if store.lines.isEmpty { importingLRC = true } else { confirmImport = true } }, onExport: { if store.untimedWrittenCount > 0 { confirmExport = true } else { exportLRC() } })
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, Theme.margin)
        .padding(.top, 16)
        .padding(.bottom, Theme.gap)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PlayerBar(onStage: { showingStage = true })
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, Theme.margin)
        }
        .background { Theme.Backdrop() }
        .overlay {
            if showingStage {
                StageView(onClose: { showingStage = false })
            }
        }
        .onAppear { store.undoManager = undoManager }
        .onChange(of: undoManager) { _, manager in store.undoManager = manager }
        .fileImporter(isPresented: $pickingAudio, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result {
                store.attach(url)
            }
        }
        .fileImporter(isPresented: $importingLRC, allowedContentTypes: [lrcType, .plainText]) { result in
            if case .success(let url) = result {
                store.importLRC(url)
            }
        }
        .alert("Open another project?", isPresented: $confirmOpen) {
            Button("Cancel", role: .cancel) { }
            Button("Choose Project", role: .destructive) { openProject() }
        } message: { Text("Unsaved project changes will be replaced. Save first to keep them.") }
        .alert("Replace the current lyric sheet?", isPresented: $confirmImport) {
            Button("Cancel", role: .cancel) { }
            Button("Choose File", role: .destructive) { importingLRC = true }
        } message: { Text("Importing replaces the current lines and their timestamps.") }
        .alert("Some lines are untimed", isPresented: $confirmExport) {
            Button("Cancel", role: .cancel) { }
            Button("Export Timed Lines") { exportLRC() }
        } message: { Text("\(store.untimedWrittenCount) written lines have no timestamp and will not be exported.") }
        .alert("Rustyics", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
        .sheet(isPresented: $showingGuide) {
            HelpView()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: Theme.row) {
            VStack(alignment: .leading, spacing: Theme.tight) {
                Text("Rustyics")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Theme.Caption(text: subtitle)
                    .lineLimit(1)
            }
            Spacer(minLength: 16)

            Button { if store.hasUnsavedChanges { confirmOpen = true } else { openProject() } } label: {
                Image(systemName: "folder")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .help("Open a saved project")
            .accessibilityLabel("Open project")
            .keyboardShortcut("o", modifiers: .command)

            Button(action: saveProject) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .help("Save the beat and the sheet as a project folder")
            .accessibilityLabel("Save project")
            .keyboardShortcut("s", modifiers: .command)

            Button { pickingAudio = true } label: {
                Label(store.hasAudio ? "Replace Audio" : "Attach Audio", systemImage: "waveform")
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .tint(Theme.accent)

            SettingsLink {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .help("Settings: the backdrop and snap")
            .accessibilityLabel("Open settings")

            Button { showingGuide = true } label: {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .help("The Rustyics guide")
            .accessibilityLabel("Open guide")
        }
        // The title sits below the traffic lights, so it lines up with the cards.
        .padding(.top, 8)
    }

    private var subtitle: String {
        let sheet = "\(store.lines.count) lines · \(store.timedCount) timed"
        if let name = store.projectName {
            return "\(name) · \(store.hasUnsavedChanges ? "Unsaved changes" : "Saved") · \(sheet)"
        }
        return "Session recovery only · Not saved as a project · \(sheet)"
    }

    // MARK: - Projects

    private func saveProject() {
        if let url = store.projectURL {
            write(to: url)
            return
        }
        let panel = NSSavePanel()
        panel.title = "Save Project"
        panel.message = "The project folder keeps project.json, a copy of the beat and the lyrics."
        panel.nameFieldStringValue = store.projectFileName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        write(to: url)
    }

    private func write(to url: URL) {
        do {
            try store.writeProject(to: url)
        } catch {
            store.errorMessage = "Could not save \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    private func openProject() {
        let panel = NSOpenPanel()
        panel.title = "Open Project"
        panel.message = "Choose a Rustyics project folder."
        panel.prompt = "Open"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.openProject(at: url)
    }

    // MARK: - Lyrics file

    private func exportLRC() {
        guard let text = store.lrcText() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [lrcType]
        panel.nameFieldStringValue = store.exportName
        panel.canCreateDirectories = true
        panel.title = "Export lyrics"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            store.errorMessage = "Could not write \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }
}
