import SwiftUI

/// The songs on the phone, in the order they were last worked on.
struct MobileRootView: View {
    @Environment(SongLibrary.self) private var library
    @State private var path: [String] = []
    @State private var showingSettings = false
    @State private var pendingDelete: SongLibrary.Entry?

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                Theme.Backdrop()
                content
            }
            .navigationTitle("Rustyics")
            .navigationDestination(for: String.self) { songID in
                SongScreen(songID: songID)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingSettings = true } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: newSong) {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("New song")
                }
            }
        }
        .tint(Theme.accent)
        .sheet(isPresented: $showingSettings) {
            MobileSettingsView()
        }
        .confirmationDialog(
            "Delete \(pendingDelete?.name ?? "this song")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let entry = pendingDelete { library.delete(entry.songID) }
                pendingDelete = nil
            }
        } message: {
            Text("The sheet, the beat and the .lrc are removed from this phone.")
        }
        .alert("Rustyics", isPresented: Binding(
            get: { library.errorMessage != nil },
            set: { if !$0 { library.errorMessage = nil } }
        )) {
            Button("OK") { library.errorMessage = nil }
        } message: {
            Text(library.errorMessage ?? "")
        }
        .task { library.refresh() }
    }

    @ViewBuilder
    private var content: some View {
        if library.songs.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVStack(spacing: Theme.tight) {
                    ForEach(library.songs) { entry in
                        Button {
                            path.append(entry.songID)
                        } label: {
                            row(entry)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) { pendingDelete = entry } label: {
                                Label("Delete song", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.margin)
                .padding(.vertical, Theme.block)
            }
            .scrollIndicators(.never)
        }
    }

    private func row(_ entry: SongLibrary.Entry) -> some View {
        HStack(spacing: Theme.block) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.15))
                Image(systemName: entry.hasBeat ? "waveform" : "text.quote")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name)
                    .font(.system(size: 16.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle(entry))
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.3))
        }
        .padding(.horizontal, Theme.block)
        .padding(.vertical, Theme.row)
        .background(.white.opacity(0.05), in: Theme.tile)
        .contentShape(Theme.tile)
    }

    private func subtitle(_ entry: SongLibrary.Entry) -> String {
        var parts: [String] = []
        if !entry.artist.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(entry.artist) }
        parts.append("\(entry.lineCount) lines · \(entry.timedCount) timed")
        parts.append(entry.modifiedAt.formatted(.relative(presentation: .named)))
        return parts.joined(separator: " · ")
    }

    private var emptyState: some View {
        VStack(spacing: Theme.block) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.12))
                Image(systemName: "music.note.list")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 72, height: 72)

            VStack(spacing: Theme.tight) {
                Text("No songs yet")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Start a song, attach its beat, and stamp each line as the track plays.")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: newSong) {
                Label("New song", systemImage: "plus")
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(Theme.accent)
        }
        .padding(Theme.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func newSong() {
        let document = library.create()
        path.append(document.songID)
    }
}
