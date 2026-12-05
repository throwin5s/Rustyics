import SwiftUI

/// The peaks the Rust core computed, drawn as a filled envelope: the played part
/// in the accent colour, the rest faint. Dragging anywhere seeks the track.
struct WaveformView: View {
    @Environment(SongStore.self) private var store
    @State private var dragTime: Double?

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let height = max(geo.size.height, 1)
            let shown = dragTime ?? store.playhead
            let ratio = store.duration > 0
                ? CGFloat(min(max(shown / store.duration, 0), 1))
                : 0

            ZStack(alignment: .leading) {
                if let start = store.loopStart, let end = store.loopEnd, end > start, store.duration > 0 {
                    let left = width * CGFloat(start / store.duration)
                    let right = width * CGFloat(end / store.duration)
                    Rectangle()
                        .fill(Theme.accent.opacity(store.loopEnabled ? 0.10 : 0.04))
                        .frame(width: max(right - left, 1), height: height)
                        .offset(x: left)
                        .allowsHitTesting(false)
                }

                if store.peaks.isEmpty {
                    RoundedRectangle(cornerRadius: Theme.tileRadius, style: .continuous)
                        .fill(Color.white.opacity(0.03))
                        .overlay {
                            if store.isLoading {
                                ProgressView().controlSize(.small)
                            }
                        }
                } else {
                    Canvas { context, size in
                        draw(context: &context, size: size, ratio: ratio)
                    }
                }

                if let beat = store.beatLength, let origin = store.firstBeat, store.duration > 0 {
                    Canvas { context, size in
                        // Bars only, and only when they are far enough apart to
                        // read as a ruler: a line per beat across a whole song
                        // is the striped wall this strip should never be.
                        let bar = beat * 4
                        guard size.width * bar / store.duration >= 5 else { return }
                        var bars = Path()
                        let count = max(0, Int((store.duration - origin) / bar) + 1)
                        for index in 0..<count {
                            let time = origin + Double(index) * bar
                            guard time >= 0, time <= store.duration else { continue }
                            let x = size.width * time / store.duration
                            bars.move(to: CGPoint(x: x, y: 0))
                            bars.addLine(to: CGPoint(x: x, y: size.height))
                        }
                        context.stroke(bars, with: .color(.white.opacity(0.14)), lineWidth: 1)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }

                if store.duration > 0, !store.lines.isEmpty {
                    Canvas { context, size in
                        // A blue tick per written line, so lyrics are visible even
                        // when the zoom is looking at another part of the song.
                        var ticks = Path()
                        for line in store.writtenLines {
                            guard let start = line.start, start >= 0, start <= store.duration else { continue }
                            let x = size.width * start / store.duration
                            ticks.move(to: CGPoint(x: x, y: size.height))
                            ticks.addLine(to: CGPoint(x: x, y: max(0, size.height - 5)))
                        }
                        context.stroke(ticks, with: .color(Theme.accent.opacity(0.85)), lineWidth: 1.5)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }

                if store.hasAudio {
                    Capsule()
                        .fill(Color.white.opacity(0.75))
                        .frame(width: 1.5, height: height)
                        .offset(x: width * ratio)
                        .allowsHitTesting(false)
                }

                if let dragTime {
                    let bubbleX = min(max(width * CGFloat(min(max(dragTime / store.duration, 0), 1)), 38), max(width - 38, 38))
                    Text(Core.formatTime(dragTime, hundredths: true))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.7), in: Capsule())
                        .position(x: bubbleX, y: 18)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Waveform playback position")
            .accessibilityValue(Core.formatTime(store.playhead))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: store.skip(1)
                case .decrement: store.skip(-1)
                @unknown default: break
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { event in
                        guard store.duration > 0 else { return }
                        dragTime = seekTime(event.location.x, width: width)
                    }
                    .onEnded { event in
                        guard store.duration > 0 else {
                            dragTime = nil
                            return
                        }
                        store.seek(to: seekTime(event.location.x, width: width))
                        dragTime = nil
                    }
            )
        }
    }

    private func seekTime(_ x: CGFloat, width: CGFloat) -> Double {
        let fraction = min(max(x / width, 0), 1)
        return Double(fraction) * store.duration
    }

    private func draw(context: inout GraphicsContext, size: CGSize, ratio: CGFloat) {
        let peaks = store.peaks
        guard peaks.count > 1 else { return }
        let envelope = path(for: peaks, size: size)

        // Faint enough to stay a background at any card height: the waveform
        // now grows to fill the column, and the same fill that read as a hairline
        // at 80pt turns into a bright slab across 400.
        context.fill(envelope, with: .color(Color.white.opacity(0.16)))

        guard ratio > 0 else { return }
        var played = context
        played.clip(to: Path(CGRect(x: 0, y: 0, width: size.width * ratio, height: size.height)))
        played.fill(envelope, with: .color(Theme.accent))
    }

    /// A mirrored envelope: along the tops of the peaks, then back along the
    /// bottoms, so the shape reads as one waveform instead of a wall of bars.
    private func path(for peaks: [Float], size: CGSize) -> Path {
        let middle = size.height / 2
        let step = size.width / CGFloat(peaks.count - 1)
        var envelope = Path()

        for index in peaks.indices {
            let x = CGFloat(index) * step
            let height = CGFloat(peaks[index]) * middle * 0.92
            let point = CGPoint(x: x, y: middle - height)
            if index == 0 {
                envelope.move(to: point)
            } else {
                envelope.addLine(to: point)
            }
        }
        for index in peaks.indices.reversed() {
            let x = CGFloat(index) * step
            let height = CGFloat(peaks[index]) * middle * 0.92
            envelope.addLine(to: CGPoint(x: x, y: middle + height))
        }
        envelope.closeSubpath()
        return envelope
    }
}
