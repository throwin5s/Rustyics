import AVFoundation
import Foundation
import Observation

/// One song, open for writing.
///
/// The phone's counterpart to the Mac's `SongStore`: the same sheet, the same
/// stamping, but built around battery rather than a window that is always on
/// screen. The playhead is polled ten times a second — four in Low Power Mode —
/// instead of thirty, the poll stops the moment the app leaves the foreground,
/// and audio only exists while the beat is playing.
@MainActor
@Observable
final class SongSession {
    private let library: SongLibrary
    private(set) var document: SongDocument

    // MARK: Audio

    private(set) var audioURL: URL?
    private(set) var peaks: [Float] = []
    private(set) var isLoading = false
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    var playhead: Double = 0
    var errorMessage: String?

    // MARK: Sheet

    var isAnalyzing = false
    var analysisResult: (bpm: Double?, key: String?)?
    var followsPlayhead = true

    private var player: AVAudioPlayer?
    private var ticker: Task<Void, Never>?
    private var saver: Task<Void, Never>?
    private var waveformGeneration = UUID()
    private var analysisGeneration = UUID()
    private var isForeground = true
    private var taps: [Date] = []
    private var typingBurst: LyricLine.ID?

    /// One bucket per point the phone's waveform draws.
    private static let bucketCount = 480

    init(library: SongLibrary, songID: String) {
        self.library = library
        if let stored = library.load(songID) {
            document = stored
        } else {
            document = SongDocument(songID: songID)
        }
        if let url = library.beatURL(for: document) {
            load(url: url, rebuildPeaks: true)
        }
    }

    // MARK: - Derived

    var hasAudio: Bool { audioURL != nil }
    var lines: [LyricLine] { document.lines }
    var timedCount: Int { document.lines.filter { $0.start != nil }.count }

    var untimedWrittenCount: Int {
        document.lines.filter {
            $0.start == nil && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
    }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(playhead / duration, 0), 1)
    }

    /// The line the playhead is inside, if any.
    var currentIndex: Int? {
        document.lines.indices
            .filter { (document.lines[$0].start ?? .infinity) <= playhead + 0.05 }
            .max { (document.lines[$0].start ?? 0) < (document.lines[$1].start ?? 0) }
    }

    var currentLineID: LyricLine.ID? {
        guard let index = currentIndex, document.lines.indices.contains(index) else { return nil }
        return document.lines[index].id
    }

    var title: String {
        get { document.title }
        set { document.title = newValue; touch() }
    }

    var artist: String {
        get { document.artist }
        set { document.artist = newValue; touch() }
    }

    var bpm: String {
        get { document.bpm ?? "" }
        set { document.bpm = newValue.isEmpty ? nil : newValue; touch() }
    }

    var musicalKey: String {
        get { document.musicalKey ?? "" }
        set { document.musicalKey = newValue.isEmpty ? nil : newValue; touch() }
    }

    var notes: String {
        get { document.notes ?? "" }
        set { document.notes = newValue.isEmpty ? nil : newValue; touch() }
    }

    var offsetMs: Int {
        get { document.offsetMs }
        set { document.offsetMs = newValue; touch() }
    }

    var firstBeat: Double? {
        get { document.firstBeat }
        set { document.firstBeat = newValue; touch() }
    }

    var beatLength: Double? {
        guard let value = Double(bpm.trimmingCharacters(in: .whitespaces)),
              value.isFinite, (20...400).contains(value) else { return nil }
        return 60 / value
    }

    // MARK: - Audio

    /// Attaches a beat the picker just handed over. The file is copied into the
    /// song's folder first, so it still plays after the picker's grant is gone.
    func attachBeat(from url: URL) {
        do {
            document.beatFile = try library.copyBeat(from: url, for: document.songID)
            document.modifiedAt = .now
            document.revision += 1
            library.save(document)
            if let beat = library.beatURL(for: document) {
                load(url: beat, rebuildPeaks: true)
            }
        } catch {
            errorMessage = "Could not copy \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    private func load(url: URL, rebuildPeaks: Bool) {
        errorMessage = nil
        isLoading = true
        ticker?.cancel()
        ticker = nil
        isPlaying = false
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.prepareToPlay()
            self.player = player
            audioURL = url
            duration = max(player.duration, 0)
            playhead = 0
            gradientReset()
            isLoading = false
            if rebuildPeaks { self.rebuildPeaks(for: url) }
        } catch {
            errorMessage = "Could not open \(url.lastPathComponent): \(error.localizedDescription)"
            isLoading = false
        }
    }

    private func gradientReset() {
        analysisResult = nil
        isAnalyzing = false
        taps = []
    }

    private func rebuildPeaks(for url: URL) {
        let generation = UUID()
        waveformGeneration = generation
        let buckets = Self.bucketCount
        Task {
            let peaks = await Task.detached(priority: .utility) {
                Core.peaks(at: url, buckets: buckets)
            }.value
            guard self.waveformGeneration == generation else { return }
            self.peaks = peaks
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
        AudioSession.activate()
        guard player.play() else {
            errorMessage = "This file could not be played."
            isPlaying = false
            AudioSession.deactivate()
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
        AudioSession.deactivate()
        saveSoon()
    }

    func seek(to time: Double) {
        let target = min(max(time, 0), duration)
        playhead = target
        player?.currentTime = target
    }

    func skip(_ seconds: Double) {
        seek(to: playhead + seconds)
    }

    /// Called when the app leaves or returns to the foreground. Audio keeps
    /// playing behind the lock screen (it is a timing tool; that is the point),
    /// but nothing needs a timer to draw a view nobody can see.
    func setForeground(_ active: Bool) {
        guard isForeground != active else { return }
        isForeground = active
        if active {
            if isPlaying {
                startTicker()
            } else if let player {
                playhead = player.currentTime
            }
        } else {
            ticker?.cancel()
            ticker = nil
        }
    }

    private func startTicker() {
        ticker?.cancel()
        let interval = ProcessInfo.processInfo.isLowPowerModeEnabled ? 250 : 100
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isPlaying, let player = self.player, self.isForeground else { return }
                self.playhead = player.currentTime
                if !player.isPlaying || self.playhead >= self.duration - 0.03 {
                    self.playhead = self.duration
                    self.isPlaying = false
                    self.ticker = nil
                    AudioSession.deactivate()
                    self.saveSoon()
                    return
                }
                try? await Task.sleep(for: .milliseconds(interval))
            }
        }
    }

    // MARK: - Timing

    func tapTempo() {
        let now = Date()
        if let last = taps.last, now.timeIntervalSince(last) > 3 { taps = [] }
        taps.append(now)
        if taps.count > 8 { taps.removeFirst() }
        guard let first = taps.first, taps.count > 1 else { return }
        let interval = now.timeIntervalSince(first) / Double(taps.count - 1)
        guard interval > 0, (20...400).contains(60 / interval) else { return }
        bpm = String(format: "%.1f", 60 / interval)
    }

    func setFirstBeatHere() {
        firstBeat = playhead
    }

    func analyzeAudio() {
        guard let url = audioURL, !isAnalyzing else { return }
        let generation = UUID()
        analysisGeneration = generation
        isAnalyzing = true
        analysisResult = nil
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { Core.analyze(at: url) }.value
            guard let self, self.analysisGeneration == generation else { return }
            self.isAnalyzing = false
            self.analysisResult = result
            if result.bpm == nil && result.key == nil {
                self.errorMessage = "Could not estimate tempo or key from this audio."
            }
        }
    }

    /// Whether a stamp lands on the beat grid: the *Snap to beat* setting.
    var snapping: Bool {
        (UserDefaults.standard.object(forKey: Preference.snapToBeat) as? Bool) ?? true
    }

    func snapped(_ time: Double) -> Double {
        guard snapping, let beat = beatLength, let origin = firstBeat else { return time }
        let step = beat / 4
        return origin + ((time - origin) / step).rounded() * step
    }

    // MARK: - Writing

    @discardableResult
    func addLine(after id: LyricLine.ID? = nil) -> LyricLine.ID {
        typingBurst = nil
        let line = LyricLine(text: "", start: nil)
        if let id, let index = document.lines.firstIndex(where: { $0.id == id }) {
            document.lines.insert(line, at: index + 1)
        } else {
            document.lines.append(line)
        }
        saveSoon()
        return line.id
    }

    func remove(_ id: LyricLine.ID) {
        guard document.lines.contains(where: { $0.id == id }) else { return }
        document.lines.removeAll { $0.id == id }
        saveSoon()
    }

    /// Writes a line's text. Pasting a block of lyrics fills the lines below.
    func update(_ id: LyricLine.ID, text: String) {
        guard let index = document.lines.firstIndex(where: { $0.id == id }) else { return }
        typingBurst = id
        if text.contains("\n") {
            let parts = text.components(separatedBy: "\n")
            document.lines[index].text = parts[0]
            let extra = parts.dropFirst().map { LyricLine(text: $0, start: nil) }
            document.lines.insert(contentsOf: extra, at: index + 1)
        } else {
            document.lines[index].text = text
        }
        saveSoon()
    }

    func stamp(_ id: LyricLine.ID, at time: Double? = nil) {
        guard let index = document.lines.firstIndex(where: { $0.id == id }) else { return }
        let raw = time ?? snapped(playhead)
        let value = max(0, (raw * 100).rounded() / 100)
        guard document.lines[index].start != value else { return }
        typingBurst = nil
        document.lines[index].start = value
        saveSoon()
    }

    /// Stamps the first written line that has no time yet.
    @discardableResult
    func stampNext() -> Bool {
        guard let line = document.lines.first(where: { $0.start == nil }) else { return false }
        stamp(line.id)
        return true
    }

    func clearTime(_ id: LyricLine.ID) {
        guard let index = document.lines.firstIndex(where: { $0.id == id }) else { return }
        document.lines[index].start = nil
        saveSoon()
    }

    func clearTimes() {
        guard timedCount > 0 else { return }
        for index in document.lines.indices {
            document.lines[index].start = nil
        }
        saveSoon()
    }

    /// Spreads the written lines evenly from the start of the track to its end.
    func autoTime() {
        let indices = document.lines.indices.filter {
            !document.lines[$0].text.trimmingCharacters(in: .whitespaces).isEmpty
        }
        guard !indices.isEmpty else { return }
        let plain = indices.map { document.lines[$0].text }.joined(separator: "\n")
        let end = duration > 1 ? duration : Double(indices.count) * 4
        guard let doc = Core.spaceLines(plain, from: 0, to: end) else { return }
        let timed = Core.parse(document: doc)
        guard timed.count == indices.count else { return }
        for (slot, index) in indices.enumerated() {
            document.lines[index].start = timed[slot].start
        }
        saveSoon()
    }

    func importLRC(_ text: String) {
        guard let imported = Core.lines(fromLRC: text), !imported.isEmpty else {
            errorMessage = "That file is not a readable .lrc lyric sheet."
            return
        }
        let tags = Core.tags(fromLRC: text)
        document.lines = imported
        if document.title.trimmingCharacters(in: .whitespaces).isEmpty, let value = tags.title {
            document.title = value
        }
        if document.artist.trimmingCharacters(in: .whitespaces).isEmpty, let value = tags.artist {
            document.artist = value
        }
        if let value = tags.offsetMs { document.offsetMs = value }
        errorMessage = nil
        saveSoon()
    }

    // MARK: - Saving and exporting

    private func touch() {
        document.modifiedAt = .now
        saveSoon()
    }

    func saveSoon() {
        saver?.cancel()
        saver = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        document.modifiedAt = .now
        document.revision += 1
        library.save(document)
    }

    /// Writes the `.lrc` to a temporary file for the share sheet.
    func exportFile() -> URL? {
        guard let text = Core.lrc(
            for: document.lines,
            title: document.title,
            artist: document.artist,
            offsetMs: document.offsetMs
        ) else { return nil }
        let base = document.title.trimmingCharacters(in: .whitespaces)
        let url = FileManager.default.temporaryDirectory
            .appending(path: (base.isEmpty ? "Lyrics" : base) + ".lrc")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            errorMessage = "Could not write the .lrc: \(error.localizedDescription)"
            return nil
        }
    }
}
