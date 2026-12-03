import SwiftUI

/// The sheet, big: the line at the playhead in the middle, the line before it
/// above and the one after below, over the living backdrop. Click plays and
/// pauses; Escape leaves.
struct StageView: View {
    @Environment(SongStore.self) private var store
    let onClose: () -> Void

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
            .padding(Theme.margin * 2)
        }
        .contentShape(Rectangle())
        .onTapGesture { store.togglePlay() }
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .keyboardShortcut(.cancelAction)
            .help("Leave the stage (Escape)")
            .accessibilityLabel("Leave the stage")
            .padding(Theme.margin)
        }
    }

    private var top: some View {
        HStack(spacing: Theme.row) {
            Theme.Caption(text: store.title.isEmpty ? "Rustyics" : store.title)
            Spacer(minLength: 0)
            Theme.Caption(text: store.isPlaying ? "Playing · click to pause" : "Click to play")
        }
    }

    @ViewBuilder
    private var middle: some View {
        if let index {
            VStack(spacing: Theme.block * 2) {
                Text(previous(index))
                    .font(.system(size: 19, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.38))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 820)

                Text(current(index))
                    .font(.system(size: 46, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.45)
                    .lineLimit(3)
                    .frame(maxWidth: 900)

                Text(next(index))
                    .font(.system(size: 22, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 820)
            }
        } else {
            VStack(spacing: Theme.block) {
                Text("Nothing to sing yet")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Theme.Caption(text: "Write a line in the sheet, attach the beat, then come back here.")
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
                        .frame(width: max(geo.size.width * store.progress, 2))
                }
            }
            .frame(height: 3)

            HStack(spacing: Theme.row) {
                Theme.Caption(text: Core.formatTime(store.playhead))
                Spacer(minLength: 0)
                Theme.Caption(text: Core.formatTime(store.duration))
            }
        }
    }

    /// The line the playhead is inside, or the first timed line when the
    /// playhead is still ahead of the sheet.
    private var index: Int? {
        guard !store.lines.isEmpty else { return nil }
        if let index = store.currentIndex { return index }
        return store.lines.firstIndex { $0.start != nil } ?? store.lines.startIndex
    }

    private func previous(_ index: Int) -> String {
        guard index > store.lines.startIndex else { return " " }
        let text = store.lines[store.lines.index(before: index)].text
        return text.isEmpty ? " " : text
    }

    private func current(_ index: Int) -> String {
        let text = store.lines[index].text
        return text.isEmpty ? "—" : text
    }

    private func next(_ index: Int) -> String {
        guard index + 1 < store.lines.count else { return " " }
        let text = store.lines[index + 1].text
        return text.isEmpty ? " " : text
    }
}
