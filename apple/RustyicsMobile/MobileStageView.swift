import SwiftUI

/// The sheet, big, on a phone held sideways or propped on a stand: the line at
/// the playhead in the middle, the one before it above and the one after below.
/// Tap to play and pause; the stage stays dark so the screen is the light.
struct MobileStageView: View {
    @Environment(SongSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Theme.Backdrop()

            VStack(spacing: Theme.block) {
                top
                Spacer(minLength: 0)
                middle
                Spacer(minLength: 0)
                bottom
            }
            .padding(.horizontal, Theme.margin)
            .padding(.vertical, Theme.block)
        }
        .contentShape(Rectangle())
        .onTapGesture { session.togglePlay() }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Leave the stage")
            .padding(Theme.margin)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .onDisappear { session.saveNow() }
    }

    private var top: some View {
        HStack(spacing: Theme.row) {
            Text(session.title.isEmpty ? "Rustyics" : session.title)
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(session.isPlaying ? "Playing · tap to pause" : "Tap to play")
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(.white.opacity(0.5))
        }
        .padding(.trailing, 40)
    }

    @ViewBuilder
    private var middle: some View {
        if let index {
            VStack(spacing: Theme.block * 2) {
                Text(previous(index))
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.38))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)

                Text(current(index))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.4)
                    .lineLimit(4)

                Text(next(index))
                    .font(.system(size: 19, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
        } else {
            VStack(spacing: Theme.block) {
                Text("Nothing to sing yet")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Write a line in the sheet, attach the beat, then come back here.")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var bottom: some View {
        VStack(spacing: Theme.tight) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: max(geo.size.width * session.progress, 2))
                }
            }
            .frame(height: 3)

            HStack(spacing: Theme.row) {
                Text(Core.formatTime(session.playhead))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.6))
                Spacer(minLength: 0)
                Text(Core.formatTime(session.duration))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
    }

    /// The line the playhead is inside, or the first timed line when the
    /// playhead is still ahead of the sheet.
    private var index: Int? {
        guard !session.lines.isEmpty else { return nil }
        if let index = session.currentIndex { return index }
        return session.lines.firstIndex { $0.start != nil } ?? session.lines.startIndex
    }

    private func previous(_ index: Int) -> String {
        guard index > session.lines.startIndex else { return " " }
        let text = session.lines[session.lines.index(before: index)].text
        return text.isEmpty ? " " : text
    }

    private func current(_ index: Int) -> String {
        let text = session.lines[index].text
        return text.isEmpty ? "—" : text
    }

    private func next(_ index: Int) -> String {
        guard index + 1 < session.lines.count else { return " " }
        let text = session.lines[index + 1].text
        return text.isEmpty ? " " : text
    }
}
