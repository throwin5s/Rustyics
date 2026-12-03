import Foundation

/// One song, as sync will carry it: a stable id, a revision, the sheet, and the
/// name of the beat stored beside it.
///
/// This is deliberately free of anything platform- or window-shaped (no file
/// panels, no player, no session state), so the phone, the Mac and a sync
/// engine can all read and write the same record. `songID` never changes, which
/// is what makes the beat copy and the lyrics stay one object across devices;
/// `revision` is a monotonic edit counter and `modifiedAt` an ISO-8601 stamp,
/// the two fields a merge needs. See `apple/SYNC.md` for how this maps onto a
/// cloud record.
///
/// The Mac still saves its own `.rustyics` project folder; it will adopt this
/// record when sync lands, and `SongDocument` is written so that migration is a
/// rename rather than a rewrite.
struct SongDocument: Codable, Sendable, Equatable {
    /// Bumped only when the shape changes in a way an older reader cannot
    /// ignore. Readers must refuse a version they do not know.
    var schemaVersion = 1
    var songID: String
    var revision = 0
    var title = ""
    var artist = ""
    var bpm: String?
    var musicalKey: String?
    var firstBeat: Double?
    var offsetMs = 0
    var notes: String?
    var lines: [LyricLine] = []
    /// The beat's file name inside the song's folder, e.g. `beat.m4a`.
    var beatFile: String?
    var modifiedAt = Date()

    init(songID: String = UUID().uuidString) {
        self.songID = songID
    }

    var hasWork: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !lines.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
