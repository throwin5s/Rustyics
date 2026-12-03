import SwiftUI

@main
struct RustyicsMobileApp: App {
    /// One library for the whole app: the list, and the folders every song
    /// lives in. A sync engine is handed in here when there is one.
    @State private var library = SongLibrary()

    init() {
        PreferenceMigration.run()
    }

    var body: some Scene {
        WindowGroup {
            MobileRootView()
                .environment(library)
                .preferredColorScheme(.dark)
        }
    }
}
