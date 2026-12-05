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
    /// A far finer copy of the peaks for the zoom strip. The whole-track array
    /// is only a handful of buckets across an eight-second window.
    private(set) var zoomPeaks: [Float] = []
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
    /// The last lyric row the writer edited. It survives focus leaving the row
    /// (for example when clicking Stamp next), so the transport keeps the target
    /// the writer just chose instead of jumping to the first untimed line.
    var focusedLineID: LyricLine.ID?

    /// The ideas pad: hooks and lines to try, kept with the project.
    var notes = ""

    /// The project folder this sheet was last saved to, if any.
    private(set) var projectURL: URL?

    weak var undoManager: UndoManager?

    var loopStart: Double?
    var loopEnd: Double?
    /// Whether a set loop is currently repeating during playback.
    var loopEnabled = true
    private var savedSnapshot: Data?
    /// The row whose text is being typed, so one edit session is one undo step.
    private var typingBurst: LyricLine.ID?
    /// When the last keystroke landed, so a long pause starts a new history entry.
    private var lastTextEdit: Date?
    /// The earlier texts of every line, kept beside the session.
    let history = LineHistory()
    private var waveformGeneration = UUID()
    private var player: AVAudioPlayer?
    private var ticker: Task<Void, Never>?
    private var saver: Task<Void, Never>?
    /// Bumped after a stamp so the sheet can bring the new target into view.
    private(set) var stampPulse = 0

    /// One bucket per point the whole-track waveform draws.
    private static let bucketCount = 720

    /// The zoom strip's resolution: over eight seconds this is a bucket every
    /// few milliseconds, so the strip shows the audio rather than the shape of
    /// a coarse bucket boundary.
    private static let zoomBucketCount = 32_768

    /// The zoom array pooled down to the whole-track view: the loudest bucket in
    /// each slice, so both strips describe the same audio.
    private static func pooled(_ peaks: [Float], into count: Int) -> [Float] {
        guard count > 0, peaks.count > count else { return peaks }
        return (0..<count).map { index in
            let lower = peaks.count * index / count
            let upper = max(lower + 1, peaks.count * (index + 1) / count)
            return peaks[lower..<min(upper, peaks.count)].max() ?? 0
        }
    }

    init() {
        restore()
    }

    // MARK: - Derived

    var hasAudio: Bool { audioURL != nil }

    var untimedWrittenCount: Int {
        lines.filter { $0.start == nil && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }

    /// The row Stamp will use: the focused row when it is still untimed,
    /// otherwise the first untimed line that actually has words. The fallback
    /// skips blank rows; a focused blank row is allowed because the writer is
    /// standing in it.
    var stampTargetIndex: Int? {
        if let focusedLineID,
           let index = lines.firstIndex(where: { $0.id == focusedLineID }),
           lines[index].start == nil {
            return index
        }
        return lines.firstIndex {
            $0.start == nil && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var stampTargetID: LyricLine.ID? {
        stampTargetIndex.map { lines[$0].id }
    }

    /// The one place a saved project is built, so a new field cannot be added
    /// to a save and forgotten in the snapshot.
    private func projectFile(playhead: Double) -> ProjectFile {
        ProjectFile(
            title: title,
            artist: artist,
            bpm: bpm.isEmpty ? nil : bpm,
            musicalKey: musicalKey.isEmpty ? nil : musicalKey,
            firstBeat: firstBeat,
            offsetMs: offsetMs,
            notes: notes.isEmpty ? nil : notes,
            audioFile: audioURL?.lastPathComponent,
            playhead: playhead,
            lines: lines
        )
    }

    private var projectSnapshot: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(projectFile(playhead: 0))
    }

    var hasUnsavedChanges: Bool {
        // A fresh launch has nothing to lose, so it should not warn about
        // unsaved changes before the first edit.
        if savedSnapshot == nil && !hasWork { return false }
        return projectSnapshot != savedSnapshot
    }

    /// Whether the project differs from the empty one a launch starts with, so
    /// a fresh launch is not mistaken for a session with unsaved work.
    private var hasWork: Bool {
        projectFile(playhead: 0) != ProjectFile()
    }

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

    // MARK: - Recent projects

    private static let recentProjectsKey = "recentProjectPaths"

    /// The last few projects, newest first, with missing folders dropped.
    var recentProjects: [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: Self.recentProjectsKey) ?? []
        return paths
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func rememberProject(_ url: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: Self.recentProjectsKey) ?? []
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(paths.prefix(6)), forKey: Self.recentProjectsKey)
    }

    // MARK: - Audio

    func attach(_ url: URL) {
        errorMessage = nil
        isLoading = true
        peaks = []
        zoomPeaks = []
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
        loopEnabled = false
        let buckets = Self.zoomBucketCount
        let generation = UUID()
        waveformGeneration = generation
        loopStart = nil
        loopEnd = nil
        Task {
            let zoom = await Task.detached(priority: .userInitiated) {
                Core.peaks(at: url, buckets: buckets)
            }.value
            guard self.waveformGeneration == generation else { return }
            self.zoomPeaks = zoom
            self.peaks = Self.pooled(zoom, into: Self.bucketCount)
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
        loopEnabled = true
        seek(to: start)
    }

    /// How much audio plays before a loop's first bar when it starts: the
    /// *Lead-in* setting. The store owns it, so the panel and playback cannot
    /// disagree, and it survives the next launch in the defaults.
    private var storedLeadIn = UserDefaults.standard.double(forKey: Preference.loopLeadIn)

    var leadIn: Double {
        get { storedLeadIn }
        set {
            let value = max(0, newValue)
            storedLeadIn = value
            UserDefaults.standard.set(value, forKey: Preference.loopLeadIn)
        }
    }

    /// The bars the loop covers, only when both ends sit on the bar grid. A
    /// loop before the first downbeat, without a tempo, or starting/ending in
    /// the middle of a bar has no bar span and is described by its exact times.
    private var loopBarSpan: ClosedRange<Int>? {
        guard let start = loopStart, let end = loopEnd, end > start,
              let beat = beatLength, let origin = firstBeat, start >= origin else { return nil }
        let bar = beat * 4
        let startOffset = (start - origin) / bar
        let endOffset = (end - origin) / bar
        // Stamps and bar moves are exact; allow for the hundredth-second
        // rounding in typed/imported times.
        let tolerance = 0.005 / bar
        guard abs(startOffset - startOffset.rounded()) <= tolerance,
              abs(endOffset - endOffset.rounded()) <= tolerance else { return nil }
        let first = Int(startOffset.rounded()) + 1
        let last = Int(endOffset.rounded())
        guard last >= first else { return nil }
        return first...last
    }

    /// How many bars the loop covers. It comes from the same span as the label,
    /// so an off-grid loop cannot read "Bars 1–2" and "1 bar" at once.
    var loopBarCount: Int? {
        guard let span = loopBarSpan else { return nil }
        return span.upperBound - span.lowerBound + 1
    }

    /// `Bars 12–13` for the loop, when both ends sit on the bar grid.
    var loopBarRange: String? {
        guard let span = loopBarSpan else { return nil }
        return span.lowerBound == span.upperBound
            ? "Bar \(span.lowerBound)"
            : "Bars \(span.lowerBound)–\(span.upperBound)"
    }

    /// `0:24.10 → 0:28.10` for the loop.
    var loopTimes: String? {
        guard let start = loopStart, let end = loopEnd, end > start else { return nil }
        return "\(Core.formatTime(start, hundredths: true)) → \(Core.formatTime(end, hundredths: true))"
    }

    /// How the loop reads in one line, for the panel: bars and their count when
    /// it sits on the grid, exact times otherwise. The exact times stay in the
    /// tooltip.
    var loopDescription: String? {
        guard let range = loopBarRange, let count = loopBarCount else { return loopTimes }
        return "\(range) · \(count) bar\(count == 1 ? "" : "s")"
    }

    // MARK: - Bars and lyrics

    /// Four beats: what a bar means here. Nil until a usable BPM is set.
    var barLength: Double? {
        guard let beat = beatLength, beat > 0 else { return nil }
        return beat * 4
    }

    /// The start of the bar that contains `time`, on the sheet's bar grid.
    func barStart(containing time: Double) -> Double? {
        guard let bar = barLength, let origin = firstBeat else { return nil }
        guard time > origin else { return origin }
        return origin + floor((time - origin) / bar) * bar
    }

    /// 1-based bar number for a time, when the grid is known.
    func barNumber(at time: Double) -> Int? {
        guard let bar = barLength, let origin = firstBeat, time >= origin else { return nil }
        return Int(floor((time - origin) / bar)) + 1
    }

    /// One definition of a written lyric: text, and a time. Everything that
    /// marks, counts or ticks bars reads this, so clearing a line stops its mark.
    var writtenLines: [LyricLine] {
        lines.filter { line in
            line.start != nil && !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Bars that already hold at least one written line, lowest first.
    var lyricBars: [Int] {
        guard let bar = barLength, let origin = firstBeat else { return [] }
        var numbers = Set<Int>()
        for line in writtenLines {
            guard let start = line.start, start >= origin else { continue }
            numbers.insert(Int(floor((start - origin) / bar)) + 1)
        }
        return numbers.sorted()
    }

    /// How many written lines a 1-based bar holds.
    func lineCount(inBar number: Int) -> Int {
        guard let bar = barLength, let origin = firstBeat else { return 0 }
        let start = origin + Double(max(number, 1) - 1) * bar
        return writtenLines.reduce(0) { count, line in
            guard let time = line.start else { return count }
            return count + (time >= start && time < start + bar ? 1 : 0)
        }
    }

    /// How many written lines fall inside the loop.
    var loopLineCount: Int {
        guard let loopStart, let loopEnd, loopEnd > loopStart else { return 0 }
        return writtenLines.reduce(0) { count, line in
            guard let time = line.start else { return count }
            return count + (time >= loopStart && time < loopEnd ? 1 : 0)
        }
    }

    /// The first written line in a bar, for menus that name what a bar holds.
    func firstLineText(inBar number: Int) -> String? {
        guard let bar = barLength, let origin = firstBeat else { return nil }
        let start = origin + Double(max(number, 1) - 1) * bar
        return writtenLines
            .filter { line in
                guard let time = line.start else { return false }
                return time >= start && time < start + bar
            }
            .min { ($0.start ?? 0) < ($1.start ?? 0) }?
            .text
    }

    /// The explicit version of what writing during a loop does: put a line in
    /// the bar being practised, without waiting for the next keystroke.
    func dedicateToLoopBar(_ id: LyricLine.ID) {
        guard let index = lines.firstIndex(where: { $0.id == id }),
              let bar = barForWrittenLine,
              lines[index].start != bar else { return }
        recordLinesUndo("Put in Bar")
        lines[index].start = bar
        typingBurst = nil
        lastTextEdit = nil
        persistSoon()
    }

    /// Sets the loop to one whole bar, by its 1-based number.
    func loopBar(_ number: Int) {
        guard let bar = barLength, let origin = firstBeat, duration > 0 else { return }
        let start = origin + Double(max(number, 1) - 1) * bar
        guard start < duration else { return }
        loopStart = start
        loopEnd = min(start + bar, duration)
        loopEnabled = true
        seek(to: start)
    }

    /// Whether the playhead is inside the set loop: doing the loop right now.
    private var playheadInsideLoop: Bool {
        guard loopEnabled, let start = loopStart, let end = loopEnd, end > start else { return false }
        return playhead >= start && playhead < end
    }

    /// Where a line written during a loop belongs: the bar under the playhead
    /// while it is inside the loop, otherwise the loop's first bar. This is what
    /// ties lyrics written while looping to the bars being practised.
    private var barForWrittenLine: Double? {
        guard loopEnabled, let start = loopStart, let end = loopEnd, end > start else { return nil }
        let anchor = playheadInsideLoop ? playhead : start
        let snapped = barStart(containing: anchor) ?? anchor
        // The loop can begin or end off the bar grid (start/end at the playhead),
        // and a loop can sit before the first downbeat. A line written in the
        // loop must still land inside it, or it could never play with its bars.
        return (snapped >= start && snapped < end) ? snapped : start
    }

    /// Moves the loop by whole bars without changing how long it is.
    func shiftLoop(bars: Int) {
        guard let start = loopStart, let end = loopEnd, end > start else {
            errorMessage = "Set a loop first, then move it by bars."
            return
        }
        guard let beat = beatLength else {
            errorMessage = "Set a BPM to move the loop by bars."
            return
        }
        let length = end - start
        guard length < duration else {
            errorMessage = "This loop is as long as the track; shorten it to move it."
            return
        }
        let limit = max(0, duration - length)
        let moved = min(max(start + Double(bars) * beat * 4, 0), limit)
        guard moved != start else { return }
        loopStart = moved
        loopEnd = moved + length
        seek(to: moved)
    }

    /// A loop needs both ends before it can repeat. Starting a new loop marks
    /// the start and waits for the end instead of pretending it is playable.
    var isLoopComplete: Bool {
        guard let start = loopStart, let end = loopEnd else { return false }
        return end > start
    }

    func setLoopStart() {
        loopStart = playhead
        loopEnd = nil
        loopEnabled = false
    }

    func setLoopEnd() {
        guard let start = loopStart, playhead > start else {
            errorMessage = "Set the loop start first, then choose an end after it."
            return
        }
        loopEnd = playhead
        loopEnabled = true
    }

    func clearLoop() {
        loopStart = nil
        loopEnd = nil
        loopEnabled = false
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
        // Starting at a loop's head with a lead-in gives the pickup before the
        // first bar. The ticker applies the same lead-in on every wrap, so each
        // pass hears it while the bars themselves keep their timing.
        if loopEnabled, let start = loopStart, let end = loopEnd, end > start, abs(playhead - start) < 0.05 {
            playhead = max(0, start - leadIn)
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
                if self.loopEnabled, let start = self.loopStart, let end = self.loopEnd, end > start,
                   self.playhead >= end || (!player.isPlaying && end >= self.duration - 0.03) {
                    // The lead-in is part of every pass, not just the first: it is
                    // there so the pickup can be heard, and it only reads as a
                    // pickup if it comes round with the bars.
                    self.seek(to: max(0, start - self.leadIn))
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
        typingBurst = nil
        persistSoon()
    }

    private func recordLinesUndo(_ action: String) {
        typingBurst = nil
        let previous = lines
        undoManager?.registerUndo(withTarget: self) { target in
            target.restoreLines(previous, action: action)
        }
        undoManager?.setActionName(action)
    }

    // MARK: - Writing

    @discardableResult
    func addLine(after id: LyricLine.ID? = nil) -> LyricLine.ID {
        // The end-of-sheet buttons should reuse a trailing blank row rather than
        // stacking a new empty line on every press.
        if id == nil, let last = lines.last,
           last.start == nil,
           last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return last.id
        }
        recordLinesUndo("Add Line")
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
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        recordLinesUndo("Delete Line")
        // The line leaves the sheet, but what it said stays in the history file.
        history.record(lines[index].text, for: id)
        if focusedLineID == id { focusedLineID = nil }
        lines.remove(at: index)
        persistSoon()
    }

    /// Writes a line's text. Pasting a block of lyrics fills the lines below.
    func update(_ id: LyricLine.ID, text: String) {
        guard let index = lines.firstIndex(where: { $0.id == id }), lines[index].text != text else { return }
        // One undo step and one history entry per editing burst rather than per
        // keystroke: the first change to a row keeps the text it had before the
        // row was touched, and leaving the row (or a long pause) starts the next.
        let now = Date()
        let continuesBurst = typingBurst == id
            && (lastTextEdit.map { now.timeIntervalSince($0) < 120 } ?? false)
        if !continuesBurst {
            history.record(lines[index].text, for: id)
            recordLinesUndo("Edit Line")
            typingBurst = id
        }
        lastTextEdit = now
        let wasEmpty = lines[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var pasted = 0
        if text.contains("\n") {
            let parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            lines[index].text = parts[0]
            let extra = parts.dropFirst().map { LyricLine(text: $0, start: nil) }
            lines.insert(contentsOf: extra, at: index + 1)
            pasted = extra.count
        } else {
            lines[index].text = text
        }
        // A line written while a loop is set takes the bar being practised, so
        // it is dedicated to those bars without a separate stamp. A pasted block
        // is dedicated to the same bar, so bulk writing behaves like typing.
        // A fresh line is dedicated wherever the playhead is; an older untimed
        // draft is only re-timed while the playhead is inside the loop, so fixing
        // a draft elsewhere never moves it silently.
        let practisedBar = (playheadInsideLoop || wasEmpty) ? barForWrittenLine : nil
        if !lines[index].text.isEmpty, lines[index].start == nil, let practisedBar {
            lines[index].start = practisedBar
        }
        if pasted > 0, let practisedBar {
            for offset in 1...pasted {
                let extra = index + offset
                guard extra < lines.count, lines[extra].start == nil,
                      !lines[extra].text.isEmpty else { continue }
                lines[extra].start = practisedBar
            }
        }
        persistSoon()
    }

    /// Ends the current typing burst, so the next edit to the same row is a new
    /// undo step and a new history entry.
    func endTextEdit() {
        typingBurst = nil
        lastTextEdit = nil
    }

    /// Puts an earlier text back into a line. The text being replaced is kept as
    /// the newest version first, so a restore can be walked back too.
    func restore(_ version: LineVersion, into id: LyricLine.ID) {
        guard let index = lines.firstIndex(where: { $0.id == id }),
              lines[index].text != version.text else { return }
        recordLinesUndo("Restore Line")
        history.record(lines[index].text, for: id)
        lines[index].text = version.text
        typingBurst = nil
        lastTextEdit = nil
        persistSoon()
    }

    /// Puts a deleted line's text back at the end of the sheet under the id it
    /// had, so its history comes with it and the entry stops reading as deleted.
    func restoreAsNewLine(_ version: LineVersion, from id: LyricLine.ID) {
        guard !lines.contains(where: { $0.id == id }) else { return }
        recordLinesUndo("Add Line")
        lines.append(LyricLine(id: id, text: version.text, start: nil))
        typingBurst = nil
        lastTextEdit = nil
        persistSoon()
    }

    /// Gives one line a time, rounded to the hundredth the `.lrc` keeps.
    private func setTime(_ time: Double?, for id: LyricLine.ID, action: String) {
        guard let index = lines.firstIndex(where: { $0.id == id }), lines[index].start != time else { return }
        // A timing change ends a typing burst, so undoing the next keystroke
        // does not also revert the stamp.
        typingBurst = nil
        let previous = lines[index].start
        undoManager?.registerUndo(withTarget: self) { target in
            target.setTime(previous, for: id, action: action)
        }
        undoManager?.setActionName(action)
        lines[index].start = time
        persistSoon()
    }

    func stamp(_ id: LyricLine.ID, at time: Double? = nil) {
        let raw = time ?? snapped(playhead)
        // Snapping a playhead just after zero can round below it; a line never
        // starts before the track does.
        let value = max(0, (raw * 100).rounded() / 100)
        setTime(value, for: id, action: "Change Timestamp")
    }

    /// Whether a stamp lands on the beat grid: the *Snap to beat* setting.
    var snapping: Bool {
        (UserDefaults.standard.object(forKey: Preference.snapToBeat) as? Bool) ?? true
    }

    /// The playhead pulled onto the nearest quarter of a beat, when the tempo and
    /// the first downbeat are known and snapping is on. Stamping then lands on
    /// the grid rather than a few hundredths off it.
    func snapped(_ time: Double) -> Double {
        guard snapping, let beat = beatLength, let origin = firstBeat else { return time }
        let step = beat / 4
        return origin + ((time - origin) / step).rounded() * step
    }

    /// Stamps the current target without changing other timestamps, then asks
    /// the sheet to reveal the next one.
    func stampAtPlayhead() {
        guard let index = stampTargetIndex else { return }
        stamp(lines[index].id)
        stampPulse += 1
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
        guard let text = Core.readText(at: url) else {
            errorMessage = "Could not open \(url.lastPathComponent)."
            return
        }
        guard let imported = Core.lines(fromLRC: text) else {
            errorMessage = "That file is not a readable .lrc lyric sheet."
            return
        }
        guard !imported.isEmpty else {
            errorMessage = "\(url.lastPathComponent) has no timed lines in it."
            return
        }
        let tags = Core.tags(fromLRC: text)
        recordLinesUndo("Import Lyrics")
        // The sheet is about to be replaced: keep what it said first.
        history.recordAll(lines.map { (id: $0.id, text: $0.text) })
        lines = imported
        // The tags the export writes come back: names fill empty fields, and an
        // offset the file carries replaces ours.
        if title.trimmingCharacters(in: .whitespaces).isEmpty, let value = tags.title {
            title = value
        }
        if artist.trimmingCharacters(in: .whitespaces).isEmpty, let value = tags.artist {
            artist = value
        }
        if let value = tags.offsetMs { offsetMs = value }
        errorMessage = nil
        persistSoon()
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
        let project = projectFile(playhead: playhead)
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
        rememberProject(url)
        persistSoon()
    }

    func openProject(at url: URL) {
        let fileManager = FileManager.default
        guard let data = try? Data(contentsOf: url.appending(path: "project.json")) else {
            errorMessage = "\(url.lastPathComponent) is not a Rustyics project: it has no project.json."
            return
        }
        guard let project = try? JSONDecoder().decode(ProjectFile.self, from: data) else {
            errorMessage = "\(url.lastPathComponent) has a project.json that cannot be read. It may be damaged or from a newer version."
            return
        }

        undoManager?.removeAllActions(withTarget: self)
        detachAudio()
        title = project.title
        artist = project.artist
        bpm = project.bpm ?? ""
        musicalKey = project.musicalKey ?? ""
        offsetMs = project.offsetMs
        notes = project.notes ?? ""
        // The open project replaces this sheet: keep what it said first.
        history.recordAll(lines.map { (id: $0.id, text: $0.text) })
        lines = project.lines
        focusedLineID = nil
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
        rememberProject(url)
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
        loopEnabled = false
        player?.stop()
        player = nil
        ticker?.cancel()
        ticker = nil
        audioURL = nil
        duration = 0
        playhead = 0
        peaks = []
        zoomPeaks = []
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
            notes: notes.isEmpty ? nil : notes,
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
        notes = song.notes ?? ""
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
