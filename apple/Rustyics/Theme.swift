import SwiftUI

/// One design, used everywhere.
///
/// Surfaces (each column panel, the transport) are 26pt rounded rectangles,
/// the tiles inside them (fields, stats, lyric rows, the waveform) are 18pt,
/// and anything you press is a capsule.
///
/// The palette is fixed. Nothing here reads the clock and nothing is rotated:
/// a deep navy ink, one cool blue for anything you can press, and a single warm
/// glow in the backdrop. A window that stays one colour cannot drift into the
/// clashing combinations a turning colour wheel produces.
enum Theme {
    static let panelRadius: CGFloat = 26
    static let tileRadius: CGFloat = 18

    /// The window's outer margin, and the gap between the panels in it.
    static let margin: CGFloat = 20
    static let gap: CGFloat = 16

    /// The spacing scale. Every gap in the window is one of these:
    /// `inset` is a panel's edge to what sits in it, `block` separates the
    /// blocks inside a panel, `row` separates the things on one line (and the
    /// lyric rows), and `tight` holds a label to the line under it.
    static let inset: CGFloat = 18
    static let block: CGFloat = 12
    static let row: CGFloat = 10
    static let tight: CGFloat = 6

    // MARK: Palette

    /// Anything you can press: button tints, the played part of a waveform, the
    /// stamped time chips. One blue, used everywhere, and never shifted.
    static let accent = Color(red: 0.50, green: 0.72, blue: 0.98)

    /// The backdrop's blue, a step deeper than `accent` so the glow reads as
    /// light in the room rather than as a second accent colour.
    static let accentDeep = Color(red: 0.26, green: 0.34, blue: 0.86)

    /// The one warm note in the window. It lives only in the backdrop, at low
    /// opacity, so the room is not all one temperature.
    static let warm = Color(red: 1.00, green: 0.62, blue: 0.50)

    /// The ink every panel floats on.
    static let ink = Color(red: 0.041, green: 0.047, blue: 0.078)

    /// A column panel or the transport.
    static var panel: RoundedRectangle {
        RoundedRectangle(cornerRadius: panelRadius, style: .continuous)
    }

    /// Something inside a panel: a field, a stat, a row, the waveform.
    static var tile: RoundedRectangle {
        RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
    }

    struct Backdrop: View {
        /// *Living backdrop*: whether the glow breathes at all. It never changes
        /// colour — only the scale of the light moves, once every twenty
        /// seconds, on the render server, so it costs nothing per frame.
        @AppStorage(Preference.livingGradient) private var living = Preference.livingGradientDefault

        @State private var breath: CGFloat = 0

        var body: some View {
            ZStack {
                LinearGradient(
                    colors: [
                        ink,
                        Color(red: 0.067, green: 0.075, blue: 0.122),
                        ink,
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [accentDeep.opacity(0.34), .clear],
                    center: UnitPoint(x: 0.10, y: 0.0),
                    startRadius: 20,
                    endRadius: 620
                )
                RadialGradient(
                    colors: [warm.opacity(0.09), .clear],
                    center: UnitPoint(x: 0.92, y: 0.12),
                    startRadius: 10,
                    endRadius: 520
                )
                RadialGradient(
                    colors: [accent.opacity(0.10), .clear],
                    center: UnitPoint(x: 0.62, y: 1.0),
                    startRadius: 10,
                    endRadius: 640
                )
            }
            // The breathing moves the light a little, so the room feels alive
            // without a single colour changing. Scaled up, so no edge shows.
            .scaleEffect(1 + breath * 0.045)
            .offset(x: breath * 7, y: breath * -4)
            .ignoresSafeArea()
            .onAppear { if living { start() } }
            .onChange(of: living) { _, on in
                if on { start() } else { settle() }
            }
        }

        /// Starts the breath from the plain backdrop, repeating forever.
        private func start() {
            breath = 0
            withAnimation(.easeInOut(duration: 20).repeatForever(autoreverses: true)) {
                breath = 1
            }
        }

        /// One last slow move back to the backdrop's own shape.
        private func settle() {
            withAnimation(.easeInOut(duration: 1.2)) { breath = 0 }
        }
    }

    /// The little all-caps label that titles each block.
    struct SectionLabel: View {
        let text: String

        var body: some View {
            Text(text.uppercased())
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    /// The quiet line under a title or a value.
    struct Caption: View {
        let text: String

        var body: some View {
            Text(text)
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension View {
    /// A glass surface: the panel shape plus the hairline edge that stops the
    /// glass melting into the backdrop.
    func glassPanel() -> some View {
        glassEffect(.regular, in: Theme.panel)
            .overlay {
                Theme.panel
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            }
    }
}
