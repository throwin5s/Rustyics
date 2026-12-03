import SwiftUI

/// Eight seconds either side of the playhead, close up: numbered bars on the
/// beat grid, the loop's span, the stamps already nearby, and a drag that seeks.
/// The whole-track waveform above says where you are in the song; this one says
/// exactly where the next line, or the loop, should start.
struct ZoomStrip: View {
    @Environment(SongStore.self) private var store
    @State private var dragTime: Double?

    /// How much of the beat the strip shows on either side of the playhead.
    private let reach: Double = 8

    /// The strip's furniture, named once: the ruler along the top, the marker
    /// under it, and the scrim and times along the foot.
    private enum Band {
        static let numberTop: CGFloat = 2
        static let markerTop: CGFloat = 12
        static let markerBottom: CGFloat = 18
        static let scrim: CGFloat = 14
        static let stamp: CGFloat = 7
        static let edge: CGFloat = 4
        static let inset: CGFloat = 5
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let start = max(0, store.playhead - reach)
            let end = store.duration > 0 ? min(store.duration, store.playhead + reach) : store.playhead + reach
            let span = max(end - start, 0.5)
            let marker = min(max(dragTime ?? store.playhead, start), start + span)

            Canvas { context, size in
                guard store.peaks.count > 1, store.duration > 0 else { return }
                drawEnvelope(&context, size: size, start: start, span: span, marker: marker)
                drawLoop(&context, size: size, start: start, span: span)
                drawGrid(&context, size: size, start: start, span: span)
                drawScrim(&context, size: size)
                drawStamps(&context, size: size, start: start, span: span)
                drawPlayhead(&context, size: size, x: x(of: marker, start: start, span: span, width: width))
                drawEdges(&context, size: size, start: start, span: span)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { event in
                        guard store.duration > 0 else { return }
                        dragTime = time(at: event.location.x, start: start, span: span, width: width)
                    }
                    .onEnded { event in
                        guard store.duration > 0 else {
                            dragTime = nil
                            return
                        }
                        store.seek(to: time(at: event.location.x, start: start, span: span, width: width))
                        dragTime = nil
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

    // MARK: - Drawing

    private func drawEnvelope(_ context: inout GraphicsContext, size: CGSize, start: Double, span: Double, marker: Double) {
        let peaks = store.peaks
        guard peaks.count > 1, store.duration > 0 else { return }
        let columns = max(Int(size.width / 3), 2)
        let middle = size.height / 2
        var top: [CGPoint] = []
        var bottom: [CGPoint] = []
        top.reserveCapacity(columns)
        bottom.reserveCapacity(columns)
        for column in 0..<columns {
            let fraction = Double(column) / Double(columns - 1)
            let time = start + span * fraction
            let bucket = Int((time / store.duration) * Double(peaks.count - 1))
            let height = CGFloat(peaks[min(max(bucket, 0), peaks.count - 1)]) * middle * 0.86
            let point = size.width * CGFloat(fraction)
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
            with: .color(Theme.accent.opacity(0.10))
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
        context.stroke(edge, with: .color(Theme.accent.opacity(0.65)), lineWidth: 1)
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
                let fits = point + 21 <= size.width
                let hasLyrics = lyricBars.contains(number)
                context.draw(
                    Text("\(number)")
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(hasLyrics ? Theme.accent : .white.opacity(0.5)),
                    at: CGPoint(x: fits ? point + 3 : point - 3, y: Band.numberTop),
                    anchor: fits ? .topLeading : .topTrailing
                )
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
                let fits = point + 22 <= size.width
                context.draw(
                    Text("\(Int(time))s")
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.42)),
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
        let font = Font.system(size: 8.5, weight: .medium, design: .monospaced)
        context.draw(
            Text(Core.formatTime(start, hundredths: true))
                .font(font)
                .foregroundStyle(.white.opacity(0.5)),
            at: CGPoint(x: Band.inset, y: size.height - Band.edge),
            anchor: .bottomLeading
        )
        context.draw(
            Text(Core.formatTime(start + span, hundredths: true))
                .font(font)
                .foregroundStyle(.white.opacity(0.5)),
            at: CGPoint(x: size.width - Band.inset, y: size.height - Band.edge),
            anchor: .bottomTrailing
        )
    }
}
