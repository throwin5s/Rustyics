import SwiftUI

/// Eight seconds either side of the playhead, close up: numbered bars on the
/// beat grid, the loop's span, the stamps already nearby, and a drag that slides
/// the song under a pinned playhead. The whole-track waveform above says where
/// you are in the song; this one says exactly where the next line, or the loop,
/// should start.
struct ZoomStrip: View {
    @Environment(SongStore.self) private var store
    @State private var dragTime: Double?
    @State private var dragOrigin: Double?
    @State private var pressTime: Double?
    @State private var hasMoved = false

    /// How much of the beat the strip shows on either side of the playhead.
    private let reach: Double = 8

    /// How far the pointer must travel sideways before a press becomes a drag
    /// rather than a click. Vertical drift alone cannot change the timeline, so
    /// it must not turn a click into a drag.
    private let dragThreshold: CGFloat = 3

    /// The strip's furniture, named once: the ruler along the top, the marker
    /// under it, and the scrim and times along the foot.
    private enum Band {
        static let numberTop: CGFloat = 1
        static let markerTop: CGFloat = 15
        static let markerBottom: CGFloat = 21
        static let scrim: CGFloat = 14
        static let stamp: CGFloat = 7
        static let edge: CGFloat = 4
        static let inset: CGFloat = 5
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            // The preview time is the playhead for the length of the drag, so
            // the window slides with it and the marker stays at the same point.
            let shown = min(max(dragTime ?? store.playhead, 0), max(store.duration, 0))
            let window = Self.window(playhead: shown, duration: store.duration, reach: reach)
            let start = window.start
            let span = window.span
            let marker = min(max(shown, start), start + span)

            Canvas { context, size in
                // The array the strip actually draws decides whether it can draw,
                // so a file opened a moment ago never leaves a stale guard.
                let peaks = store.zoomPeaks.isEmpty ? store.peaks : store.zoomPeaks
                guard peaks.count > 1, store.duration > 0 else { return }
                drawEnvelope(&context, size: size, peaks: peaks, start: start, span: span, marker: marker)
                drawLoop(&context, size: size, start: start, span: span)
                drawGrid(&context, size: size, start: start, span: span)
                drawScrim(&context, size: size)
                drawStamps(&context, size: size, start: start, span: span)
                drawPlayhead(&context, size: size, x: x(of: marker, start: start, span: span, width: width))
                drawEdges(&context, size: size, start: start, span: span)
            }
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                if let dragTime {
                    let bubbleX = x(of: min(max(dragTime, start), start + span), start: start, span: span, width: width)
                    Text(bubbleText(dragTime))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.72), in: Capsule())
                        .position(x: min(max(bubbleX, 52), max(width - 52, 52)), y: 34)
                        .allowsHitTesting(false)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { event in
                        guard store.duration > 0 else { return }
                        // The playhead at the press is the anchor: the song moves
                        // with the finger from there, rather than the marker
                        // jumping to it. The press point is kept separately, so
                        // a click without a drag still seeks to what was clicked.
                        if dragOrigin == nil {
                            dragOrigin = store.playhead
                            pressTime = time(at: event.startLocation.x, start: start, span: span, width: width)
                        }
                        if abs(event.translation.width) >= dragThreshold {
                            hasMoved = true
                        }
                        guard let origin = dragOrigin else { return }
                        dragTime = Self.scrubbed(
                            from: origin,
                            translation: event.translation.width,
                            width: width,
                            span: span,
                            duration: store.duration
                        )
                    }
                    .onEnded { _ in
                        defer { resetDrag() }
                        guard store.duration > 0 else { return }
                        if hasMoved, let dragTime {
                            store.seek(to: dragTime)
                        } else if let pressTime {
                            store.seek(to: pressTime)
                        }
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("The beat around the playhead")
        .accessibilityValue(Core.formatTime(store.playhead))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: store.seek(to: store.snapped(store.playhead + 0.1))
            case .decrement: store.seek(to: store.snapped(store.playhead - 0.1))
            @unknown default: break
            }
        }
    }

    // MARK: - Geometry

    private func x(of time: Double, start: Double, span: Double, width: CGFloat) -> CGFloat {
        CGFloat(min(max((time - start) / span, 0), 1)) * width
    }

    private func time(at x: CGFloat, start: Double, span: Double, width: CGFloat) -> Double {
        let fraction = Double(min(max(x / width, 0), 1))
        let value = start + span * fraction
        return min(max(value, 0), store.duration > 0 ? store.duration : value)
    }

    // MARK: - Drag

    private func bubbleText(_ time: Double) -> String {
        var text = Core.formatTime(time, hundredths: true)
        if let bar = store.barNumber(at: time) {
            text += " · Bar \(bar)"
        }
        return text
    }

    /// The playhead a horizontal drag lands on. The strip holds still and the
    /// song moves with the finger, so dragging right reaches back in time by the
    /// same distance: one full width of the strip is exactly one span.
    static func scrubbed(from origin: Double, translation: CGFloat, width: CGFloat, span: Double, duration: Double) -> Double {
        let limit = max(duration, 0)
        guard width > 0, span > 0 else { return min(max(origin, 0), limit) }
        let travelled = Double(translation) / Double(width) * span
        return min(max(origin - travelled, 0), limit)
    }

    private func resetDrag() {
        dragTime = nil
        dragOrigin = nil
        pressTime = nil
        hasMoved = false
    }

    // MARK: - Window

    /// The time the strip shows, and where it starts. The span stays fixed (the
    /// whole track when it is shorter than the window), so away from the ends
    /// the playhead sits at the strip's centre and the song travels under it:
    /// that is what a drag scrolls. Inside the first or last 8 s the window
    /// cannot go further without showing silence, so the playhead moves across
    /// the strip instead; a track shorter than the window is all end, so its
    /// playhead always moves. A span that grew from 8 s to 16 s over the intro
    /// rescaled every column on every frame, which is part of what made the
    /// strip look like it was moving at random.
    static func window(playhead: Double, duration: Double, reach: Double) -> (start: Double, span: Double) {
        guard duration > 0, reach > 0 else { return (max(0, playhead - reach), max(reach * 2, 0.5)) }
        let span = min(duration, reach * 2)
        let start = min(max(playhead - span / 2, 0), max(0, duration - span))
        return (start, span)
    }

    // MARK: - Drawing

    /// One page of the strip's shape: the loudest peak in each slice of a grid
    /// fixed in song time. The page starts on a multiple of `step`, so a slice
    /// always covers the same audio however the window moves; the drawing just
    /// slides the page across the view. Sampling slices from the window instead
    /// changed every column's peak on every frame, which is the flicker this
    /// grid removes.
    struct Grid {
        let values: [Float]
        /// The song-wide index of the page's first cell.
        let page: Int
        let step: Double

        /// Where a cell's centre lands in the strip, in points. Derived from
        /// the song-wide cell index, so a cell is in the same place whichever
        /// page carries it.
        func position(of cell: Int, start: Double, span: Double, width: CGFloat) -> CGFloat {
            guard step > 0, span > 0 else { return 0 }
            return CGFloat(((Double(page + cell) + 0.5) * step - start) / span) * width
        }
    }

    /// `columns + 3` cells: one beyond each edge as well as the visible ones.
    /// The polygon then crosses both edges between two real cells, so the
    /// outermost column is interpolated like the rest instead of switching
    /// between values when the page advances.
    static func grid(from peaks: [Float], columns: Int, start: Double, span: Double, duration: Double) -> Grid {
        guard peaks.count > 1, columns > 0, duration > 0, span > 0 else {
            return Grid(values: [], page: 0, step: 0)
        }
        let step = span / Double(columns)
        guard step > 0 else { return Grid(values: [], page: 0, step: 0) }
        // The cell's index is its place on the song-wide grid. Its bounds are
        // built from that index alone, never from the page's offset, so the
        // same cell gets bit-identical edges on every frame.
        let page = Int((start / step).rounded(.down)) - 1
        let last = Double(peaks.count - 1)
        var values = [Float](repeating: 0, count: columns + 3)
        for cell in 0...columns + 2 {
            let index = page + cell
            let lower = Double(index) * step
            let upper = Double(index + 1) * step
            let from = min(max(Int((lower / duration * last).rounded(.down)), 0), peaks.count - 1)
            let through = min(max(Int((upper / duration * last).rounded(.up)), from), peaks.count - 1)
            var peak: Float = 0
            for bucket in from...through {
                peak = max(peak, peaks[bucket])
            }
            values[cell] = peak
        }
        return Grid(values: values, page: page, step: step)
    }

    private func drawEnvelope(_ context: inout GraphicsContext, size: CGSize, peaks: [Float], start: Double, span: Double, marker: Double) {
        guard peaks.count > 1, store.duration > 0 else { return }
        // Two columns per point. At one per two points the fine array was
        // collapsed to ~150 samples across the window, and the waveform read as
        // a sawtooth comb however good the peaks were.
        let columns = max(Int(size.width * 2), 2)
        let grid = Self.grid(from: peaks, columns: columns, start: start, span: span, duration: store.duration)
        guard grid.values.count == columns + 3, grid.step > 0 else { return }
        let middle = size.height / 2
        var top: [CGPoint] = []
        var bottom: [CGPoint] = []
        top.reserveCapacity(grid.values.count)
        bottom.reserveCapacity(grid.values.count)
        for (cell, value) in grid.values.enumerated() {
            let height = CGFloat(value) * middle * 0.86
            let point = grid.position(of: cell, start: start, span: span, width: size.width)
            top.append(CGPoint(x: point, y: middle - height))
            bottom.append(CGPoint(x: point, y: middle + height))
        }
        var envelope = Path()
        envelope.addLines(top + bottom.reversed())
        envelope.closeSubpath()

        context.fill(envelope, with: .color(Color.white.opacity(0.16)))

        let played = x(of: marker, start: start, span: span, width: size.width)
        guard played > 0 else { return }
        var clipped = context
        clipped.clip(to: Path(CGRect(x: 0, y: 0, width: played, height: size.height)))
        // Clear enough to keep the peaks' shape readable; the old solid accent
        // hid the waveform behind a slab.
        clipped.fill(envelope, with: .color(Theme.accent.opacity(0.5)))
    }

    /// The loop, where it falls in the window: a tinted band with an edge at
    /// each end, so the bars being practised are obvious at a glance.
    private func drawLoop(_ context: inout GraphicsContext, size: CGSize, start: Double, span: Double) {
        guard let loopStart = store.loopStart, let loopEnd = store.loopEnd, loopEnd > loopStart else { return }
        let left = x(of: loopStart, start: start, span: span, width: size.width)
        let right = x(of: loopEnd, start: start, span: span, width: size.width)
        guard right > left else { return }
        context.fill(
            Path(CGRect(x: left, y: 0, width: right - left, height: size.height)),
            with: .color(Theme.accent.opacity(store.loopEnabled ? 0.10 : 0.04))
        )
        // An edge only where the loop really has one: a boundary clamped to the
        // window's edge would draw a line that does not exist in the song.
        var edge = Path()
        let visibleStart = loopStart >= start && loopStart <= start + span
        let visibleEnd = loopEnd >= start && loopEnd <= start + span
        if visibleStart {
            edge.move(to: CGPoint(x: left, y: 0))
            edge.addLine(to: CGPoint(x: left, y: size.height))
        }
        if visibleEnd {
            edge.move(to: CGPoint(x: right, y: 0))
            edge.addLine(to: CGPoint(x: right, y: size.height))
        }
        context.stroke(edge, with: .color(Theme.accent.opacity(store.loopEnabled ? 0.65 : 0.3)), lineWidth: 1)
    }

    private func drawGrid(_ context: inout GraphicsContext, size: CGSize, start: Double, span: Double) {
        guard store.duration > 0 else { return }

        guard let beat = store.beatLength, let origin = store.firstBeat, beat > 0.01 else {
            drawSeconds(&context, size: size, start: start, span: span)
            return
        }

        // A song's intro can sit before the first downbeat: there are no bars
        // there, so the window falls back to seconds rather than to nothing.
        guard origin <= start + span else {
            drawSeconds(&context, size: size, start: start, span: span)
            return
        }

        // Bars are numbered from the first downbeat; nothing before it is a bar,
        // so neither a line nor a number is drawn there (a negative "bar -34"
        // over the intro was the ugliest thing on the strip).
        let beatSpacing = size.width * beat / span
        // Bars that already hold lyrics get a marked number and a tab, so a bar
        // that is spoken for is never a guess.
        let barSpacing = size.width * beat * 4 / span
        let numberStride = barSpacing < 34 ? 2 : 1
        let lyricBars = Set(store.lyricBars)
        var beats = Path()
        var bars = Path()
        var index = max(0, Int(floor((start - origin) / beat)))
        let lastIndex = Int(ceil((start + span - origin) / beat))
        while index <= lastIndex {
            let time = origin + Double(index) * beat
            let number = index / 4 + 1
            let isBar = index % 4 == 0
            index += 1
            guard time >= start - 0.001, time <= start + span + 0.001 else { continue }
            let point = x(of: time, start: start, span: span, width: size.width)
            if isBar {
                bars.move(to: CGPoint(x: point, y: 0))
                bars.addLine(to: CGPoint(x: point, y: size.height))
                // Keep a number near the right edge inside the strip.
                let fits = point + 24 <= size.width
                let hasLyrics = lyricBars.contains(number)
                if (number - 1) % numberStride == 0 {
                    context.draw(
                        Text("\(number)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(hasLyrics ? Theme.accent : .white.opacity(0.65)),
                        at: CGPoint(x: fits ? point + 3 : point - 3, y: Band.numberTop),
                        anchor: fits ? .topLeading : .topTrailing
                    )
                }
                if hasLyrics {
                    // A tab on the bar line itself: still visible where a number
                    // is squeezed by the strip's edge.
                    context.fill(
                        Path(CGRect(x: point - 1.5, y: 0, width: 3, height: 2)),
                        with: .color(Theme.accent)
                    )
                }
            } else if beatSpacing >= 12 {
                // Beat ticks only when they have room to read; at speed they
                // turned into a barcode.
                beats.move(to: CGPoint(x: point, y: 0))
                beats.addLine(to: CGPoint(x: point, y: size.height))
            }
        }
        context.stroke(beats, with: .color(.white.opacity(0.12)), lineWidth: 1)
        context.stroke(bars, with: .color(.white.opacity(0.28)), lineWidth: 1)
    }

    /// One faint tick a second, for the parts of a song the bar grid cannot
    /// describe: before the first downbeat, or with no tempo set at all.
    private func drawSeconds(_ context: inout GraphicsContext, size: CGSize, start: Double, span: Double) {
        var seconds = Path()
        var time = start.rounded(.up)
        while time <= start + span {
            let point = x(of: time, start: start, span: span, width: size.width)
            seconds.move(to: CGPoint(x: point, y: 0))
            seconds.addLine(to: CGPoint(x: point, y: size.height))
            // Every second is too many labels; every other one is a ruler.
            if Int(time) % 2 == 0, abs(time - time.rounded()) < 0.01 {
                let fits = point + 25 <= size.width
                context.draw(
                    Text("\(Int(time))s")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6)),
                    at: CGPoint(x: fits ? point + 3 : point - 3, y: Band.numberTop),
                    anchor: fits ? .topLeading : .topTrailing
                )
            }
            time += 1
        }
        context.stroke(seconds, with: .color(.white.opacity(0.10)), lineWidth: 1)
    }

    /// A dark foot to the strip, so the times and the stamp ticks under the
    /// waveform stay legible whatever the peaks are doing there.
    private func drawScrim(_ context: inout GraphicsContext, size: CGSize) {
        context.fill(
            Path(CGRect(x: 0, y: size.height - Band.scrim, width: size.width, height: Band.scrim)),
            with: .linearGradient(
                Gradient(colors: [.clear, .black.opacity(0.38)]),
                startPoint: CGPoint(x: 0, y: size.height - Band.scrim),
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )
    }

    private func drawStamps(_ context: inout GraphicsContext, size: CGSize, start: Double, span: Double) {
        var ticks = Path()
        for line in store.lines {
            guard let time = line.start, time >= start, time <= start + span else { continue }
            let point = x(of: time, start: start, span: span, width: size.width)
            ticks.move(to: CGPoint(x: point, y: size.height - Band.stamp))
            ticks.addLine(to: CGPoint(x: point, y: size.height))
        }
        context.stroke(ticks, with: .color(Theme.accent.opacity(0.9)), lineWidth: 2)
    }

    private func drawPlayhead(_ context: inout GraphicsContext, size: CGSize, x: CGFloat) {
        var line = Path()
        line.move(to: CGPoint(x: x, y: Band.markerTop))
        line.addLine(to: CGPoint(x: x, y: size.height))
        context.stroke(line, with: .color(.white.opacity(0.85)), lineWidth: 1.5)

        // The marker sits in its own band under the bar numbers, so the two
        // never cover each other.
        var head = Path()
        head.move(to: CGPoint(x: x - 4.5, y: Band.markerTop))
        head.addLine(to: CGPoint(x: x + 4.5, y: Band.markerTop))
        head.addLine(to: CGPoint(x: x, y: Band.markerBottom))
        head.closeSubpath()
        context.fill(head, with: .color(.white.opacity(0.9)))
    }

    private func drawEdges(_ context: inout GraphicsContext, size: CGSize, start: Double, span: Double) {
        let font = Font.system(size: 10, weight: .medium, design: .monospaced)
        context.draw(
            Text(Core.formatTime(start, hundredths: true))
                .font(font)
                .foregroundStyle(.white.opacity(0.68)),
            at: CGPoint(x: Band.inset, y: size.height - Band.edge),
            anchor: .bottomLeading
        )
        context.draw(
            Text(Core.formatTime(start + span, hundredths: true))
                .font(font)
                .foregroundStyle(.white.opacity(0.68)),
            at: CGPoint(x: size.width - Band.inset, y: size.height - Band.edge),
            anchor: .bottomTrailing
        )
    }
}
