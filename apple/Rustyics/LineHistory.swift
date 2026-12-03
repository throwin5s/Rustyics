import Foundation
import Observation

/// One earlier text of a line, and when it was replaced.
struct LineVersion: Identifiable, Hashable, Codable, Sendable {
    var id = UUID().uuidString
    var text: String
    var at: Date
}

/// Every line's earlier texts, newest first, keyed by the line id the session
/// and project files already keep stable. Written beside the session, so a line
/// typed over by mistake can be read back after a quit.
@MainActor
@Observable
final class LineHistory {
    /// Earlier texts kept for one line: enough to walk back a day's edits, few
    /// enough that the file stays small.
    private static let limitPerLine = 25

    /// Kept for at most this many lines, so histories of deleted lines cannot
    /// grow the file without bound.
    private static let limitLines = 80

    private(set) var entries: [String: [LineVersion]] = [:]

    private let url: URL

    init(url: URL? = nil) {
        self.url = url ?? Self.storeURL
        load()
    }

    func versions(for id: String) -> [LineVersion] {
        entries[id] ?? []
    }

    /// Keeps the text a line had before an edit. A typing burst calls this once,
    /// when it starts, so the history reads as "what it used to say" rather than
    /// one entry per key.
    func record(_ text: String, for id: String) {
        guard insert(text, for: id) else { return }
        trimLines()
        // One write per edit session, not per keystroke: immediate, so a quit in
        // the next second cannot lose the entry that matters.
        save()
    }

    /// Keeps every line of a sheet that is about to be replaced wholesale — an
    /// `.lrc` import or opening another project — so a mistake there does not
    /// erase lines that were never individually edited. Takes plain id/text
    /// pairs so the store stays independent of the sheet model.
    func recordAll(_ lines: [(id: String, text: String)]) {
        var changed = false
        for line in lines {
            if insert(line.text, for: line.id) { changed = true }
        }
        guard changed else { return }
        trimLines()
        save()
    }

    /// Returns whether the text was added as a version.
    @discardableResult
    private func insert(_ text: String, for id: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        var list = entries[id] ?? []
        guard list.first?.text != text else { return false }
        // One entry per distinct text: a line that comes back to an earlier
        // wording moves it to the front rather than listing it twice.
        if let existing = list.firstIndex(where: { $0.text == text }) {
            var version = list.remove(at: existing)
            version.at = .now
            list.insert(version, at: 0)
        } else {
            list.insert(LineVersion(text: text, at: .now), at: 0)
        }
        if list.count > Self.limitPerLine {
            list.removeLast(list.count - Self.limitPerLine)
        }
        entries[id] = list
        return true
    }

    private func trimLines() {
        guard entries.count > Self.limitLines else { return }
        let newest = entries.sorted { ($0.value.first?.at ?? .distantPast) > ($1.value.first?.at ?? .distantPast) }
        entries = Dictionary(uniqueKeysWithValues: newest.prefix(Self.limitLines).map { ($0.key, $0.value) })
    }

    // MARK: - Disk

    private static var storeURL: URL {
        let folder = URL.applicationSupportDirectory
            .appending(path: "Rustyics", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "line-history.json")
    }

    private func load() {
        guard let data = try? Data(contentsOf: url) else { return }
        guard let stored = try? JSONDecoder().decode([String: [LineVersion]].self, from: data) else {
            // Never let the next write erase a file that might be repairable:
            // move it aside first, then start fresh.
            let stamp = Int(Date().timeIntervalSince1970)
            let aside = url.deletingLastPathComponent()
                .appending(path: "line-history.unreadable-\(stamp)-\(UUID().uuidString.prefix(6)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            return
        }
        entries = stored.mapValues { Array($0.prefix(Self.limitPerLine)) }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
