import Foundation
import Observation

/// All the songs on the phone, one folder each.
///
/// `Library/<songID>/song.json`, `Library/<songID>/beat.m4a`,
/// `Library/<songID>/lyrics.lrc`. A stable id per song is the thing that makes
/// syncing possible later: the folder is the unit a cloud record mirrors, and
/// re-saving a song never renames it.
@MainActor
@Observable
final class SongLibrary {
    struct Entry: Identifiable, Hashable, Sendable {
        let songID: String
        let title: String
        let artist: String
        let modifiedAt: Date
        let lineCount: Int
        let timedCount: Int
        let hasBeat: Bool

        var id: String { songID }

        var name: String {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Untitled" : trimmed
        }
    }

    private(set) var songs: [Entry] = []
    private(set) var isLoaded = false
    var errorMessage: String?

    private let sync: SyncEngine

    init(sync: SyncEngine = NoSyncEngine()) {
        self.sync = sync
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        refresh()
    }

    // MARK: - Places

    /// Every song folder lives here, inside the app's own container, so a beat
    /// picked from Files keeps playing after the picker's grant has gone.
    static var root: URL {
        URL.applicationSupportDirectory.appending(path: "Rustyics/Library", directoryHint: .isDirectory)
    }

    func folder(for songID: String) -> URL {
        Self.root.appending(path: songID, directoryHint: .isDirectory)
    }

    func load(_ songID: String) -> SongDocument? {
        let url = folder(for: songID).appending(path: "song.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let document = try? Self.decoder.decode(SongDocument.self, from: data) else { return nil }
        // A record from a future version is left alone rather than half-read.
        guard document.schemaVersion <= SongDocument().schemaVersion else { return nil }
        return document
    }

    func beatURL(for document: SongDocument) -> URL? {
        guard let name = document.beatFile else { return nil }
        let url = folder(for: document.songID).appending(path: name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - Reading the library

    func refresh() {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(
            at: Self.root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var entries: [Entry] = []
        for folder in folders {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            guard let data = try? Data(contentsOf: folder.appending(path: "song.json")),
                  let document = try? Self.decoder.decode(SongDocument.self, from: data)
            else { continue }
            entries.append(Entry(
                songID: document.songID,
                title: document.title,
                artist: document.artist,
                modifiedAt: document.modifiedAt,
                lineCount: document.lines.count,
                timedCount: document.lines.filter { $0.start != nil }.count,
                hasBeat: document.beatFile.map { manager.fileExists(atPath: folder.appending(path: $0).path) } ?? false
            ))
        }
        songs = entries.sorted { $0.modifiedAt > $1.modifiedAt }
        isLoaded = true
    }

    // MARK: - Writing

    /// Writes the record and the plain `.lrc` beside the beat. Every change in
    /// the app ends here, so there is one place a save can go wrong.
    func save(_ document: SongDocument) {
        let manager = FileManager.default
        let folder = folder(for: document.songID)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try Self.encoder.encode(document)
            try data.write(to: folder.appending(path: "song.json"), options: .atomic)
            if let lrc = Core.lrc(
                for: document.lines,
                title: document.title,
                artist: document.artist,
                offsetMs: document.offsetMs
            ) {
                try lrc.write(to: folder.appending(path: "lyrics.lrc"), atomically: true, encoding: .utf8)
            }
        } catch {
            errorMessage = "Could not save this song: \(error.localizedDescription)"
            return
        }
        sync.songChanged(document)
        refresh()
    }

    @discardableResult
    func create(title: String = "") -> SongDocument {
        var document = SongDocument()
        document.title = title
        document.modifiedAt = .now
        save(document)
        return document
    }

    func delete(_ songID: String) {
        try? FileManager.default.removeItem(at: folder(for: songID))
        sync.songDeleted(songID)
        if songs.contains(where: { $0.songID == songID }) {
            songs.removeAll { $0.songID == songID }
        }
        refresh()
    }

    /// Copies a picked beat into the song's folder. iOS hands the picker's URL
    /// out from outside the sandbox, so the copy has to happen while that grant
    /// is still open; the Mac can read the file where it lies, the phone cannot.
    func copyBeat(from url: URL, for songID: String) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let folder = folder(for: songID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = url.pathExtension.lowercased()
        let name = ext.isEmpty ? "beat" : "beat.\(ext)"
        let destination = folder.appending(path: name)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: url, to: destination)
        return name
    }

    /// Reads a `.lrc` the picker handed over, inside its security scope.
    func readText(from url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return Core.readText(at: url)
    }

    // MARK: - Coding

    /// ISO-8601 dates keep `song.json` readable by anything that syncs it later;
    /// the default `Date` encoding is a bare number whose epoch nobody guesses.
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
