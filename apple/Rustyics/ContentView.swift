import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// `.lrc` has no system type of its own, so it is declared here once.
private let lrcType = UTType(filenameExtension: "lrc") ?? .plainText

/// A project switch waiting for the unsaved-changes confirmation.
private enum PendingOpen {
    case panel
    case project(URL)

    var buttonTitle: String {
        switch self {
        case .panel: return "Choose Project"
        case .project: return "Open Project"
        }
    }
}

/// The window that hosts this player. Space must act on this window only; the
/// Settings window and any other window keep their normal Space behavior.
private final class PlayerWindowBox {
    weak var window: NSWindow?
}

private struct PlayerWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> PlayerWindowReaderView {
        let view = PlayerWindowReaderView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: PlayerWindowReaderView, context: Context) {
        view.onWindow = onWindow
        view.reportWindow()
    }
}

private final class PlayerWindowReaderView: NSView {
    var onWindow: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }

    func reportWindow() {
        onWindow?(window)
    }
}

struct ContentView: View {
    @Environment(SongStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    @State private var pickingAudio = false
    @State private var importingLRC = false
    @State private var showingGuide = false
    @State private var confirmImport = false
    @State private var confirmExport = false
    @State private var pendingOpen: PendingOpen?
    @State private var showingStage = false
    @State private var playerWindow = PlayerWindowBox()
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: Theme.gap) {
            header

            // Give the two columns exactly the height above the transport. The
            // left card can then scroll its own tools instead of growing under
            // the transport when the loop and analysis rows are visible.
            GeometryReader { geo in
                HStack(alignment: .top, spacing: Theme.gap) {
                    LeftPanel(onChoose: { pickingAudio = true })
                        .frame(width: 360, height: geo.size.height)

                    LyricsEditor(onImport: { if store.lines.isEmpty { importingLRC = true } else { confirmImport = true } }, onExport: { if store.untimedWrittenCount > 0 { confirmExport = true } else { exportLRC() } })
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            }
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
        .background {
            PlayerWindowReader { window in
                playerWindow.window = window
                // Do not give the BPM field the window's initial focus; Space
                // would type into it instead of playing.
                window?.initialFirstResponder = nil
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .overlay {
            if showingStage {
                StageView(onClose: { showingStage = false })
            }
        }
        .onAppear {
            store.undoManager = undoManager
            installSpaceMonitor()
            // The BPM field is the first text field in the window, so macOS can
            // make it the initial first responder; Space would then type into it
            // instead of playing. Leave this player window with no field focused.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                for _ in 0..<10 {
                    if let window = playerWindow.window {
                        window.makeFirstResponder(nil)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }
        .onDisappear { removeSpaceMonitor() }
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
        .alert("Open another project?", isPresented: Binding(
            get: { pendingOpen != nil },
            set: { if !$0 { pendingOpen = nil } }
        )) {
            Button("Cancel", role: .cancel) { pendingOpen = nil }
            Button(pendingOpen?.buttonTitle ?? "Open Project", role: .destructive) {
                switch pendingOpen {
                case .panel: openProject()
                case .project(let url): store.openProject(at: url)
                case nil: break
                }
                pendingOpen = nil
            }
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
        .navigationTitle(windowTitle)
        .focusedSceneValue(\.projectActions, ProjectActions(
            open: requestOpenProject,
            save: { saveProject() },
            saveAs: { saveProject(as: true) },
            reveal: revealProject,
            canReveal: store.projectURL != nil
        ))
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

            Menu {
                Button("Open Project…") { requestOpenProject() }
                Menu("Open Recent") {
                    if store.recentProjects.isEmpty {
                        Button("No Recent Projects") { }.disabled(true)
                    } else {
                        ForEach(store.recentProjects, id: \.self) { url in
                            Button(url.deletingPathExtension().lastPathComponent) {
                                requestOpenRecent(url)
                            }
                        }
                    }
                }
                Divider()
                Button("Save") { saveProject() }
                Button("Save As…") { saveProject(as: true) }
                Divider()
                Button("Reveal in Finder") { revealProject() }
                    .disabled(store.projectURL == nil)
            } label: {
                Label(projectLabel, systemImage: "folder")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
            }
            .menuStyle(.button)
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .menuIndicator(.visible)
            .help("Open, save and recent projects")
            .accessibilityLabel("Project menu")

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
        store.projectName ?? "Untitled session"
    }

    private var windowTitle: String {
        if let name = store.projectName { return name }
        let song = store.title.trimmingCharacters(in: .whitespaces)
        return song.isEmpty ? "Rustyics" : song
    }

    private var projectLabel: String {
        if store.projectURL == nil {
            return store.hasUnsavedChanges ? "Unsaved" : "Project"
        }
        return store.hasUnsavedChanges ? "Unsaved" : "Saved"
    }

    // MARK: - Projects

    private func saveProject(as newProject: Bool = false) {
        if !newProject, let url = store.projectURL {
            write(to: url)
            return
        }
        let panel = NSSavePanel()
        panel.title = newProject ? "Save Project As" : "Save Project"
        panel.message = "The project folder keeps project.json, a copy of the beat and the lyrics."
        panel.nameFieldStringValue = store.projectFileName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        write(to: url)
    }

    private func requestOpenProject() {
        if store.hasUnsavedChanges { pendingOpen = .panel } else { openProject() }
    }

    private func requestOpenRecent(_ url: URL) {
        if store.hasUnsavedChanges { pendingOpen = .project(url) } else { store.openProject(at: url) }
    }

    private func revealProject() {
        guard let url = store.projectURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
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

    // MARK: - Keyboard

    /// Space is the player shortcut everywhere except while typing. A plain
    /// SwiftUI keyboard shortcut would swallow the space bar in lyric fields, so
    /// the window asks the first responder first.
    private func installSpaceMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 49,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let window = playerWindow.window,
                  event.window === window,
                  window.isKeyWindow,
                  window.attachedSheet == nil,
                  NSApp.modalWindow == nil
            else { return event }
            // Never swallow a space meant for a field, button, slider, table or
            // other control. The player window itself is not a control.
            if let responder = window.firstResponder,
               responder is NSTextView || responder is NSControl {
                return event
            }
            if event.isARepeat { return nil }
            store.togglePlay()
            return nil
        }
    }

    private func removeSpaceMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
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
