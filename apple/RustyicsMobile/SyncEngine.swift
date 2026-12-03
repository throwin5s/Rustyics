import Foundation

/// Where a saved song goes when it changes, and nothing more.
///
/// The app ships with `NoSyncEngine`: the local folders are the whole truth. The
/// seam exists now so the day a cloud engine arrives it is a line in the app's
/// entry point rather than a redesign — see `apple/SYNC.md`.
@MainActor
protocol SyncEngine: AnyObject {
    /// A song was written locally. Called after each debounced save, so the
    /// engine can queue one upload per burst of typing rather than per key.
    func songChanged(_ document: SongDocument)
    func songDeleted(_ songID: String)
}

/// Offline forever, for now: every save is already durable on disk.
@MainActor
final class NoSyncEngine: SyncEngine {
    func songChanged(_ document: SongDocument) {}
    func songDeleted(_ songID: String) {}
}
