import SwiftUI

/// Project actions exposed to the menu bar. The player supplies these so the
/// File menu can save, open and reveal the same project the window shows.
struct ProjectActions {
    let open: () -> Void
    let save: () -> Void
    let saveAs: () -> Void
    let reveal: () -> Void
    let canReveal: Bool
}

private struct ProjectActionsKey: FocusedValueKey {
    typealias Value = ProjectActions
}

extension FocusedValues {
    var projectActions: ProjectActions? {
        get { self[ProjectActionsKey.self] }
        set { self[ProjectActionsKey.self] = newValue }
    }
}

/// The standard File commands, live even while the in-window Project menu is
/// closed. They act on the focused player window and are disabled in Settings.
struct ProjectFileCommands: Commands {
    @FocusedValue(\.projectActions) private var actions

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open Project…") { actions?.open() }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(actions == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { actions?.save() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(actions == nil)
            Button("Save As…") { actions?.saveAs() }
                .disabled(actions == nil)
            Divider()
            Button("Reveal Project in Finder") { actions?.reveal() }
                .disabled(!(actions?.canReveal ?? false))
        }
    }
}

@main
struct RustyicsApp: App {
    @State private var store = SongStore()

    init() {
        PreferenceMigration.run()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1040, minHeight: 720)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1200, height: 800)
        .commands { ProjectFileCommands() }

        Settings {
            SettingsView()
                .preferredColorScheme(.dark)
        }
    }
}
