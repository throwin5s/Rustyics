import SwiftUI

/// A slim envelope of the whole track, drawn from the Rust core's peaks, with a
/// drag that seeks. Deliberately redrawn only when the playhead or the peaks
/// change, never on a timeline of its own.
struct MobileWaveform: View {
    let peaks: [Float]
    let progress: Double
    let isLoading: Bool
    /// Called with the fraction of the track under the finger.
    let onSeek: (Double) -> Void

    @State private var dragFraction: Double?

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let height = max(geo.size.height, 1)
            let shown = min(max(dragFraction ?? progress, 0), 1)

            ZStack(alignment: .leading) {
                if peaks.count < 2 {
                    RoundedRectangle(cornerRadius: Theme.tileRadius, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                        .overlay {
                            if isLoading { ProgressView().controlSize(.small) }
                        }
                } else {
                    Canvas { context, size in
                        let envelope = path(for: peaks, size: size)
                        context.fill(envelope, with: .color(Color.white.opacity(0.24)))
                        let played = CGFloat(shown) * size.width
                        guard played > 0 else { return }
                        var clipped = context
                        clipped.clip(to: Path(CGRect(x: 0, y: 0, width: played, height: size.height)))
                        clipped.fill(envelope, with: .color(Theme.accent))
                    }
                }

                Capsule()
                    .fill(Color.white.opacity(0.75))
                    .frame(width: 1.5, height: height)
                    .offset(x: width * CGFloat(shown))
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragFraction = min(max(value.location.x / width, 0), 1)
                    }
                    .onEnded { value in
                        let fraction = min(max(value.location.x / width, 0), 1)
                        onSeek(Double(fraction))
                        dragFraction = nil
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Waveform playback position")
            .accessibilityValue("\(Int((min(max(progress, 0), 1)) * 100)) percent through the track")
        }
    }

    /// A mirrored envelope: along the tops of the peaks, then back along the
    /// bottoms, so the shape reads as one waveform rather than a wall of bars.
    private func path(for peaks: [Float], size: CGSize) -> Path {
        let middle = size.height / 2
        let step = size.width / CGFloat(peaks.count - 1)
        var envelope = Path()

        for index in peaks.indices {
            let point = CGPoint(x: CGFloat(index) * step, y: middle - CGFloat(peaks[index]) * middle * 0.92)
            if index == 0 { envelope.move(to: point) } else { envelope.addLine(to: point) }
        }
        for index in peaks.indices.reversed() {
            envelope.addLine(to: CGPoint(x: CGFloat(index) * step, y: middle + CGFloat(peaks[index]) * middle * 0.92))
        }
        envelope.closeSubpath()
        return envelope
    }
}
