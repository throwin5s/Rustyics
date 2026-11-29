import AVFoundation
import Foundation
import Observation

/// Everything the window shows: the attached audio, where the playhead is, and
/// the sheet itself. AVFoundation plays the file while the Rust core draws the
/// waveform and writes the `.lrc`.
@MainActor
@Observable
final class SongStore {
    // MARK: Audio

    private(set) var audioURL: URL?
    private(set) var peaks: [Float] = []
    private(set) var isLoading = false
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    var playhead: Double = 0
    var errorMessage: String?

    // MARK: Sheet

    var title = ""
    var artist = ""
    var bpm = ""
    var musicalKey = ""
    var firstBeat: Double?
    var analysisResult: (bpm: Double?, key: String?)?
    var isAnalyzing = false
    private var analysisGeneration = UUID()
    var offsetMs = 0
    var lines: [LyricLine] = []
    var followsPlayhead = true

    /// The project folder this sheet was last saved to, if any.
    private(set) var projectURL: URL?

    weak var undoManager: UndoManager?

    var loopStart: Double?
    var loopEnd: Double?
    private var savedSnapshot: Data?
    private var waveformGeneration = UUID()
    private var player: AVAudioPlayer?
    private var ticker: Task<Void, Never>?
    private var saver: Task<Void, Never>?

    /// One bucket per point the waveform draws.
    private static let bucketCount = 720

    init() {
        restore()
    }

    // MARK: - Derived

    var hasAudio: Bool { audioURL != nil }

    var untimedWrittenCount: Int {
        lines.filter { $0.start == nil && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }

    private var projectSnapshot: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(ProjectFile(title: title, artist: artist, bpm: bpm.isEmpty ? nil : bpm, musicalKey: musicalKey.isEmpty ? nil : musicalKey, firstBeat: firstBeat, offsetMs: offsetMs,
                                               audioFile: audioURL?.lastPathComponent, playhead: 0, lines: lines))
    }

    var hasUnsavedChanges: Bool { projectSnapshot != savedSnapshot }

    var timedCount: Int { lines.filter { $0.start != nil }.count }

    /// The line the playhead is inside, if any.
    var currentIndex: Int? {
        lines.indices.filter { (lines[$0].start ?? .infinity) <= playhead + 0.05 }
            .max { (lines[$0].start ?? 0) < (lines[$1].start ?? 0) }
    }

    var currentLineID: LyricLine.ID? {
        guard let index = currentIndex, lines.indices.contains(index) else { return nil }
        return lines[index].id
    }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(playhead / duration, 0), 1)
    }

    var exportName: String {
        let base = title.trimmingCharacters(in: .whitespaces)
        return (base.isEmpty ? "Lyrics" : base) + ".lrc"
    }

    /// `My Song.rustyics`, the folder a save starts with.
    var projectFileName: String {
        let base = title.trimmingCharacters(in: .whitespaces)
        return (base.isEmpty ? "Untitled" : base) + ".rustyics"
    }

    var projectName: String? {
        projectURL?.deletingPathExtension().lastPathComponent
    }

    // MARK: - Audio

    func attach(_ url: URL) {
        errorMessage = nil
        isLoading = true
        peaks = []
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.prepareToPlay()
            self.player = player
            audioURL = url
            duration = max(player.duration, 0)
            playhead = 0
            isPlaying = false
            ticker?.cancel()
            if title.trimmingCharacters(in: .whitespaces).isEmpty {
                title = url.deletingPathExtension().lastPathComponent
            }
        } catch {
            errorMessage = "Could not open \(url.lastPathComponent): \(error.localizedDescription)"
            isLoading = false
            return
        }

        firstBeat = nil
        taps = []
        analysisGeneration = UUID()
        isAnalyzing = false
        analysisResult = nil
        let buckets = Self.bucketCount
        let generation = UUID()
        waveformGeneration = generation
        loopStart = nil
        loopEnd = nil
        Task {
            let peaks = await Task.detached(priority: .userInitiated) {
                Core.peaks(at: url, buckets: buckets)
            }.value
            guard self.waveformGeneration == generation else { return }
            self.peaks = peaks
            self.isLoading = false
        }
        persistSoon()
    }

    var beatLength: Double? {
        guard let value = Double(bpm.trimmingCharacters(in: .whitespaces)), value.isFinite, (20...400).contains(value) else { return nil }
        return 60 / value
    }

    func tapTempo() {
        let now = Date()
        if let last = taps.last, now.timeIntervalSince(last) > 3 { taps = [] }
        taps.append(now)
        if taps.count > 8 { taps.removeFirst() }
        guard let first = taps.first, taps.count > 1 else { return }
        let interval = now.timeIntervalSince(first) / Double(taps.count - 1)
        guard interval > 0, (20...400).contains(60 / interval) else { return }
        bpm = String(format: "%.1f", 60 / interval)
        persistSoon()
    }
    private var taps: [Date] = []

    func loopBars(_ bars: Int) {
        guard bars > 0, let beat = beatLength, let origin = firstBeat, origin >= 0, origin < duration else { return }
        let barLength = beat * 4
        let start = origin + max(0, floor((playhead - origin) / barLength)) * barLength
        let end = start + Double(bars) * barLength
        guard start < duration, end <= duration else {
            errorMessage = "There is not enough audio remaining for this loop."
            return
        }
        loopStart = start
        loopEnd = end
        seek(to: start)
    }

    func analyzeAudio() {
        guard let url = audioURL, !isAnalyzing else { return }
        let generation = UUID()
        analysisGeneration = generation
        isAnalyzing = true
        analysisResult = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) { Core.analyze(at: url) }.value
            guard analysisGeneration == generation else { return }
            isAnalyzing = false
            analysisResult = result
            if result.bpm == nil && result.key == nil { errorMessage = "Could not estimate tempo or key from this audio." }
        }
    }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard let player else { return }
        if playhead >= duration - 0.03 {
            playhead = 0
            player.currentTime = 0
        }
        player.currentTime = playhead
        guard player.play() else {
            errorMessage = "This file could not be played."
            isPlaying = false
            return
        }
        isPlaying = true
        startTicker()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        ticker?.cancel()
        ticker = nil
        persistSoon()
    }

    func seek(to time: Double) {
        let target = min(max(time, 0), duration)
        playhead = target
        player?.currentTime = target
    }

    func skip(_ seconds: Double) {
        seek(to: playhead + seconds)
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isPlaying, let player = self.player else { return }
                self.playhead = player.currentTime
                if let start = self.loopStart, let end = self.loopEnd, end > start,
                   self.playhead >= end || (!player.isPlaying && end >= self.duration - 0.03) {
                    self.seek(to: start)
                    if !player.isPlaying { player.play() }
                }
                if !player.isPlaying || self.playhead >= self.duration - 0.03 {
                    self.playhead = self.duration
                    self.isPlaying = false
                    self.ticker = nil
                    self.persistSoon()
                    return
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private func restoreLines(_ previous: [LyricLine], action: String) {
        let current = lines
        undoManager?.registerUndo(withTarget: self) { target in
            target.restoreLines(current, action: action)
        }
        undoManager?.setActionName(action)
        lines = previous
        persistSoon()
    }

    private func recordLinesUndo(_ action: String) {
        let previous = lines
        undoManager?.registerUndo(withTarget: self) { target in
            target.restoreLines(previous, action: action)
        }
        undoManager?.setActionName(action)
    }

    // MARK: - Writing

    @discardableResult
    func addLine(after id: LyricLine.ID? = nil) -> LyricLine.ID {
        let line = LyricLine(text: "", start: nil)
        if let id, let index = lines.firstIndex(where: { $0.id == id }) {
            lines.insert(line, at: index + 1)
        } else {
            lines.append(line)
        }
        persistSoon()
        return line.id
    }

    func remove(_ id: LyricLine.ID) {
        guard lines.contains(where: { $0.id == id }) else { return }
        recordLinesUndo("Delete Line")
        lines.removeAll { $0.id == id }
        persistSoon()
    }

    /// Writes a line's text. Pasting a block of lyrics fills the lines below.
    func update(_ id: LyricLine.ID, text: String) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        if text.contains("\n") {
            let parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            lines[index].text = parts[0]
            let extra = parts.dropFirst().map { LyricLine(text: $0, start: nil) }
            lines.insert(contentsOf: extra, at: index + 1)
        } else {
            lines[index].text = text
        }
        persistSoon()
    }

    /// Gives one line a time, rounded to the hundredth the `.lrc` keeps.
    private func setTime(_ time: Double?, for id: LyricLine.ID, action: String) {
        guard let index = lines.firstIndex(where: { $0.id == id }), lines[index].start != time else { return }
        let previous = lines[index].start
        undoManager?.registerUndo(withTarget: self) { target in
            target.setTime(previous, for: id, action: action)
        }
        undoManager?.setActionName(action)
        lines[index].start = time
        persistSoon()
    }

    func stamp(_ id: LyricLine.ID, at time: Double? = nil) {
        let value = ((time ?? playhead) * 100).rounded() / 100
        setTime(value, for: id, action: "Change Timestamp")
    }

    /// Stamps the first untimed line without changing existing timestamps.
    func stampAtPlayhead() {
        if let line = lines.first(where: { $0.start == nil }) {
            stamp(line.id)
        }
    }

    func clearTime(_ id: LyricLine.ID) {
        setTime(nil, for: id, action: "Clear Timestamp")
    }

    func clearTimes() {
        guard timedCount > 0 else { return }
        recordLinesUndo("Clear Timestamps")
        for index in lines.indices {
            lines[index].start = nil
        }
        persistSoon()
    }

    /// Spreads the written lines evenly from the start of the track to its end.
    func autoTime() {
        let indices = lines.indices.filter {
            !lines[$0].text.trimmingCharacters(in: .whitespaces).isEmpty
        }
        guard !indices.isEmpty else { return }
        let plain = indices.map { lines[$0].text }.joined(separator: "\n")
        let end = duration > 1 ? duration : Double(indices.count) * 4
        guard let doc = Core.spaceLines(plain, from: 0, to: end) else { return }
        let timed = Core.parse(document: doc)
        guard timed.count == indices.count else { return }
        recordLinesUndo("Auto-time")
        for (slot, index) in indices.enumerated() {
            lines[index].start = timed[slot].start
        }
        persistSoon()
    }

    // MARK: - Files

    func lrcText() -> String? {
        Core.lrc(for: lines, title: title, artist: artist, offsetMs: offsetMs)
    }

    func importLRC(_ url: URL) {
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            guard let imported = Core.lines(fromLRC: text) else {
                errorMessage = "That file is not a readable .lrc lyric sheet."
                return
            }
            guard !imported.isEmpty else {
                errorMessage = "\(url.lastPathComponent) has no timed lines in it."
                return
            }
            recordLinesUndo("Import Lyrics")
            lines = imported
            errorMessage = nil
            persistSoon()
        } catch {
            errorMessage = "Could not open \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    // MARK: - Projects

    /// Writes a project folder: `project.json`, `lyrics.lrc`, and a copy of the
    /// beat beside them. Re-saving replaces the folder as a whole.
    func writeProject(to url: URL) throws {
        let fileManager = FileManager.default

        let parent = url.deletingLastPathComponent()
        let staging = parent.appending(path: ".rustyics-\(UUID().uuidString)")
        let backup = parent.appending(path: ".rustyics-backup-\(UUID().uuidString)")
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: staging) }

        var beatName: String?
        if let source = audioURL {
            beatName = source.lastPathComponent
            try fileManager.copyItem(at: source, to: staging.appending(path: source.lastPathComponent))
        }
        let project = ProjectFile(title: title, artist: artist, bpm: bpm.isEmpty ? nil : bpm, musicalKey: musicalKey.isEmpty ? nil : musicalKey, firstBeat: firstBeat, offsetMs: offsetMs,
                                  audioFile: beatName, playhead: playhead, lines: lines)
        try JSONEncoder().encode(project).write(to: staging.appending(path: "project.json"), options: .atomic)
        if let lrc = lrcText() {
            try lrc.write(to: staging.appending(path: "lyrics.lrc"), atomically: true, encoding: .utf8)
        }
        let existed = fileManager.fileExists(atPath: url.path)
        if existed { try fileManager.moveItem(at: url, to: backup) }
        do {
            try fileManager.moveItem(at: staging, to: url)
        } catch {
            if existed {
                do { try fileManager.moveItem(at: backup, to: url) }
                catch { throw NSError(domain: "Rustyics", code: 1, userInfo: [NSLocalizedDescriptionKey: "Save failed and the original could not be restored. Your original is at \(backup.path). \(error.localizedDescription)"]) }
            }
            throw error
        }
        if existed { try? fileManager.removeItem(at: backup) }
        if let name = beatName { audioURL = url.appending(path: name) }

        projectURL = url
        savedSnapshot = projectSnapshot
        errorMessage = nil
        persistSoon()
    }

    func openProject(at url: URL) {
        let fileManager = FileManager.default
        guard let data = try? Data(contentsOf: url.appending(path: "project.json")),
              let project = try? JSONDecoder().decode(ProjectFile.self, from: data)
        else {
            errorMessage = "\(url.lastPathComponent) is not a Rustyics project: it has no project.json."
            return
        }

        undoManager?.removeAllActions(withTarget: self)
        detachAudio()
        title = project.title
        artist = project.artist
        bpm = project.bpm ?? ""
        musicalKey = project.musicalKey ?? ""
        offsetMs = project.offsetMs
        lines = project.lines
        projectURL = url
        errorMessage = nil

        if let name = project.audioFile {
            let beat = url.appending(path: name)
            if fileManager.fileExists(atPath: beat.path) {
                attach(beat)
            } else {
                errorMessage = "This project's beat is missing: \(name)"
            }
        }
        firstBeat = project.firstBeat
        if project.playhead > 0 {
            seek(to: project.playhead)
        }
        savedSnapshot = projectSnapshot
        persistSoon()
    }

    /// Drops the loaded audio without touching the sheet, for opening another project.
    private func detachAudio() {
        waveformGeneration = UUID()
        analysisGeneration = UUID()
        analysisResult = nil
        isAnalyzing = false
        firstBeat = nil
        taps = []
        loopStart = nil
        loopEnd = nil
        player?.stop()
        player = nil
        ticker?.cancel()
        ticker = nil
        audioURL = nil
        duration = 0
        playhead = 0
        peaks = []
        isPlaying = false
        isLoading = false
    }

    // MARK: - Session

    private static var sessionURL: URL {
        let folder = URL.applicationSupportDirectory
            .appending(path: "Rustyics", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "session.json")
    }

    /// Saves a moment after the last change, so typing does not write on every key.
    func persistSoon() {
        saver?.cancel()
        saver = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        let song = SongFile(
            title: title,
            artist: artist,
            bpm: bpm.isEmpty ? nil : bpm,
            musicalKey: musicalKey.isEmpty ? nil : musicalKey,
            firstBeat: firstBeat,
            offsetMs: offsetMs,
            audioPath: audioURL?.path,
            projectPath: projectURL?.path,
            playhead: playhead,
            lines: lines
        )
        guard let data = try? JSONEncoder().encode(song) else { return }
        try? data.write(to: Self.sessionURL, options: .atomic)
    }

    private func restore() {
        guard let data = try? Data(contentsOf: Self.sessionURL),
              let song = try? JSONDecoder().decode(SongFile.self, from: data)
        else { return }
        title = song.title
        artist = song.artist
        bpm = song.bpm ?? ""
        musicalKey = song.musicalKey ?? ""
        firstBeat = song.firstBeat
        offsetMs = song.offsetMs
        lines = song.lines
        if let path = song.projectPath, FileManager.default.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            projectURL = url
            if let data = try? Data(contentsOf: url.appending(path: "project.json")),
               var project = try? JSONDecoder().decode(ProjectFile.self, from: data) {
                project.playhead = 0
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                savedSnapshot = try? encoder.encode(project)
            }
        }
        if let path = song.audioPath, FileManager.default.fileExists(atPath: path) {
            attach(URL(fileURLWithPath: path))
            firstBeat = song.firstBeat
            if song.playhead > 0 {
                seek(to: song.playhead)
            }
        }
    }
}
