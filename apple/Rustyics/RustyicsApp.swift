import SwiftUI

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

        Settings {
            SettingsView()
                .preferredColorScheme(.dark)
        }
    }
}
