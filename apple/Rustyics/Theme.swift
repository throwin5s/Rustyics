import SwiftUI

/// One design, used everywhere.
///
/// Surfaces (each column panel, the transport) are 26pt rounded rectangles,
/// the tiles inside them (fields, stats, lyric rows, the waveform) are 16pt,
/// and anything you press is a capsule.
enum Theme {
    static let panelRadius: CGFloat = 26
    static let tileRadius: CGFloat = 18

    /// The window's outer margin, and the gap between everything else.
    static let margin: CGFloat = 20
    static let gap: CGFloat = 16

    static let accent = Color(red: 0.55, green: 0.78, blue: 1.00)
    static let accentDeep = Color(red: 0.36, green: 0.44, blue: 1.00)
    static let warm = Color(red: 1.00, green: 0.66, blue: 0.55)

    /// A column panel or the transport.
    static var panel: RoundedRectangle {
        RoundedRectangle(cornerRadius: panelRadius, style: .continuous)
    }

    /// Something inside a panel: a field, a stat, a row, the waveform.
    static var tile: RoundedRectangle {
        RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
    }

    struct Backdrop: View {
        var body: some View {
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.05, green: 0.06, blue: 0.11),
                        Color(red: 0.09, green: 0.07, blue: 0.16),
                        Color(red: 0.04, green: 0.07, blue: 0.13),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [accentDeep.opacity(0.50), .clear],
                    center: UnitPoint(x: 0.14, y: 0.04),
                    startRadius: 20,
                    endRadius: 560
                )
                RadialGradient(
                    colors: [warm.opacity(0.20), .clear],
                    center: UnitPoint(x: 0.90, y: 0.18),
                    startRadius: 10,
                    endRadius: 460
                )
                RadialGradient(
                    colors: [accent.opacity(0.18), .clear],
                    center: UnitPoint(x: 0.62, y: 1.0),
                    startRadius: 10,
                    endRadius: 580
                )
            }
            .ignoresSafeArea()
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
