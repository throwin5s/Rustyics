import AppKit
import SwiftUI

/// A line's earlier texts, newest first, with what it says now at the top — or,
/// with no line, the recent texts of every line, including ones since deleted.
/// The point is the one thing undo cannot do: bring text back after the window
/// was quit, or after the undo stack has moved on.
struct LineHistorySheet: View {
    /// The line to show, or nil for every line's recent history.
    let lineID: String?
    @Environment(SongStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var copiedID: String?
    @State private var notice: String?

    private var line: LyricLine? {
        guard let lineID else { return nil }
        return store.lines.first { $0.id == lineID }
    }

    private var versions: [LineVersion] {
        guard let lineID else { return [] }
        return store.history.versions(for: lineID)
    }

    /// Every stored version, newest first, labelled by the line it belongs to.
    private var recent: [Recent] {
        store.history.entries
            .flatMap { id, list in list.map { (id, $0) } }
            .sorted { $0.1.at > $1.1.at }
            .prefix(60)
            .map { id, version in
                let index = store.lines.firstIndex { $0.id == id }
                return Recent(
                    lineID: id,
                    version: version,
                    label: index.map { "Line \($0 + 1)" } ?? "Deleted line",
                    isLive: index != nil
                )
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.block) {
            HStack(spacing: Theme.row) {
                Theme.SectionLabel(text: "Line history")
                Spacer(minLength: Theme.row)
                Button("Done") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.accent)
                    .keyboardShortcut(.defaultAction)
            }

            if let notice {
                Theme.Caption(text: notice)
                    .transition(.opacity)
            }

            if lineID == nil {
                Theme.Caption(text: "Earlier texts from every line, newest first.")
                if recent.isEmpty { empty } else { allLines }
            } else {
                current
                if versions.isEmpty {
                    empty
                } else {
                    ScrollView {
                        LazyVStack(spacing: Theme.tight) {
                            ForEach(versions) { version in
                                card(version, live: line != nil)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    Theme.Caption(text: "One entry is kept each time you start typing in a line, and again when you restore one. They are kept on disk, so quitting does not lose them.")
                }
            }
        }
        .padding(Theme.inset + Theme.tight)
        .frame(width: 540, height: 470)
        .background { Theme.Backdrop() }
        .preferredColorScheme(.dark)
        .animation(.easeOut(duration: 0.2), value: notice)
    }

    private var current: some View {
        VStack(alignment: .leading, spacing: Theme.tight) {
            Theme.Caption(text: line == nil ? "This line is no longer in the sheet" : "Now")
            Text(currentText)
                .font(.system(size: 15, design: .rounded))
                .foregroundStyle(.white.opacity(line?.text.isEmpty == false ? 0.92 : 0.45))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(Theme.block)
        .background(Color.white.opacity(0.05), in: Theme.tile)
    }

    private var currentText: String {
        guard let line else { return "Its earlier texts are below; copy one, or add it back as a line." }
        return line.text.isEmpty ? "This line is empty." : line.text
    }

    private var allLines: some View {
        ScrollView {
            LazyVStack(spacing: Theme.tight) {
                ForEach(recent) { entry in
                    card(entry.version, label: entry.label, live: entry.isLive, owner: entry.lineID)
                }
            }
        }
        .scrollIndicators(.never)
    }

    private var empty: some View {
        VStack(spacing: Theme.row) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(Theme.accent)
            Text("Nothing earlier yet")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Text("Before each edit, a line's text is kept here. Type in a line — even to replace all of it — and the text it had before will appear.")
                .font(.system(size: 12.5, design: .rounded))
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Theme.block)
    }

    /// One earlier text. `owner` is the line it belongs to when the sheet is
    /// listing every line; `live` says whether that line still exists.
    private func card(
        _ version: LineVersion,
        label: String? = nil,
        live: Bool,
        owner: String? = nil
    ) -> some View {
        let target = owner ?? lineID
        let targetText = target.flatMap { id in store.lines.first { $0.id == id }?.text }
        return VStack(alignment: .leading, spacing: Theme.row) {
            if let label {
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(live ? 0.65 : 0.42))
                    .padding(.horizontal, Theme.row)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.06), in: Capsule())
            }

            Text(version.text)
                .font(.system(size: 14, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            HStack(spacing: Theme.row) {
                Text(relative(version.at))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
                Text(version.at, format: .dateTime.hour().minute())
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.32))

                Spacer(minLength: 0)

                Button { copy(version) } label: {
                    Text(copiedID == version.id ? "Copied" : "Copy")
                        .frame(minWidth: 44)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .help("Put this text on the clipboard, to use in any line")
                .accessibilityLabel("Copy the version from \(relative(version.at))")

                if live, let target {
                    Button("Restore") { store.restore(version, into: target) }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .tint(Theme.accent)
                        .disabled(targetText == version.text)
                        .help("Put this text back in the line")
                        .accessibilityLabel("Restore the version from \(relative(version.at))")
                } else {
                    Button("Add as a line") { add(version, from: target) }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .tint(Theme.accent)
                        .help("Put this text back at the end of the sheet, as a new line")
                        .accessibilityLabel("Add the version from \(relative(version.at)) as a line")
                }
            }
        }
        .padding(Theme.block)
        .background(Color.white.opacity(0.04), in: Theme.tile)
    }

    /// Adds a deleted line back and says so, since the entry then turns into a
    /// live line and its label changes.
    private func add(_ version: LineVersion, from id: String?) {
        guard let id else { return }
        store.restoreAsNewLine(version, from: id)
        notice = "Added to the end of the sheet."
        Task {
            try? await Task.sleep(for: .seconds(2))
            if notice == "Added to the end of the sheet." { notice = nil }
        }
    }

    private func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: .now)
    }

    private func copy(_ version: LineVersion) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(version.text, forType: .string)
        copiedID = version.id
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            if copiedID == version.id { copiedID = nil }
        }
    }
}

/// One entry in the all-lines list: a version, the line it belonged to, and
/// whether that line is still in the sheet.
private struct Recent: Identifiable {
    let lineID: String
    let version: LineVersion
    let label: String
    let isLive: Bool

    var id: String { lineID + "/" + version.id }
}
