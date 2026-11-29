import Foundation

/// One line of the sheet. `start` stays `nil` until the line is stamped with a
/// time, which is the one thing an `.lrc` export needs.
struct LyricLine: Identifiable, Hashable, Codable, Sendable {
    var id = UUID()
    var text: String
    var start: Double?

    var isTimed: Bool { start != nil }

    /// `1:05.24`, or a dash while the line has no time yet.
    var stampLabel: String {
        guard let start else { return "—" }
        return Core.formatTime(start, hundredths: true)
    }
}

/// The session file the app keeps in Application Support, so a sheet that was
/// being written survives a quit.
struct SongFile: Codable, Sendable {
    var title = ""
    var artist = ""
    var bpm: String?
    var musicalKey: String?
    var firstBeat: Double?
    var offsetMs = 0
    var audioPath: String?
    var projectPath: String?
    var playhead: Double = 0
    var lines: [LyricLine] = []
}

/// What a saved project folder holds: `project.json` with the sheet and the name
/// of the beat copy beside it, plus `lyrics.lrc` for anything else to read.
struct ProjectFile: Codable, Sendable {
    var version = 1
    var title = ""
    var artist = ""
    var bpm: String?
    var musicalKey: String?
    var firstBeat: Double?
    var offsetMs = 0
    var audioFile: String?
    var playhead: Double = 0
    var lines: [LyricLine] = []
}

