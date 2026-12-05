# Rustyics

A lyric writer for macOS, Windows and iPhone: attach the song, write the lines,
stamp them with the playhead, and export a `.lrc` that any player understands.
The Mac window is SwiftUI with Liquid Glass; the Windows window is native Rust
with egui; the phone is SwiftUI built for a screen you hold. All three sit on the
same Rust core for waveform peaks, timing and the `.lrc` format.

![Rustyics](https://img.shields.io/badge/macOS-26%2B-blue)
![Rustyics](https://img.shields.io/badge/Windows-10%2F11-0078D4)

[**Download the Windows build**](https://github.com/throwin5s/Rustyics/releases/latest)
— unzip `Rustyics-Windows-x64.zip` and run `Rustyics.exe`.

## Layout

```
Cargo.toml            the Rust core, built twice: staticlib for the app, rlib for tests
src/
  lib.rs              module list
  peaks.rs            waveform buckets, fed chunk by chunk as AVFoundation decodes
  lrc.rs              lyric lines, the wire format, timing labels, .lrc read and write
  ffi.rs              the C surface the Swift app links against, panic-safe
apple/
  Rustyics.xcodeproj  two targets: Rustyics (macOS 26, host Mac, ad-hoc signed) and
                      RustyicsMobile (iOS 26, device and arm64 simulator)
  Rustyics/
    RustyicsApp.swift the window and the settings scene
    ContentView.swift header, two columns, file pickers, the stage overlay
    AudioPanel.swift  the beat card: file, tempo, both waveforms, loop, one menu
    CardSheets.swift the song details and the ideas pad, in sheets
    WaveformView.swift the whole track's peaks, drag to seek
    ZoomStrip.swift   eight seconds around the playhead: numbered bars, the loop
                      band, the stamps nearby, drag to scroll the song under
                      the marker
    LoopPanel.swift   the loop's bars, the buttons that move it, and the lead-in
    LyricsEditor.swift the sheet: rows, stamp chips, nudges, follow-the-playhead
    StageView.swift   the line big over the beat
    PlayerBar.swift   the floating glass transport
    SongStore.swift   the attached audio, the playhead, the sheet and the notes
    Core.swift        the Swift face of the Rust core
    Models.swift      LyricLine, SongFile, ProjectFile
    SongDocument.swift the sync-ready song record (shared with the phone)
    Theme.swift       backdrop, palette, spacing and accents
    Preferences.swift the two keys the settings are kept under
    SettingsView.swift the settings window
    Rustyics-Bridging-Header.h
  RustyicsMobile/
    RustyicsMobileApp.swift the phone app: one library, one window
    MobileRootView.swift the songs on the phone, in last-worked order
    SongScreen.swift  the sheet, the beat strip and the transport under the thumb
    MobileStageView.swift the line big, full screen
    MobileSheets.swift song details, ideas, export and settings
    MobileWaveform.swift the slim whole-track envelope, drag to seek
    SongLibrary.swift one folder per song, keyed by a stable id
    SongSession.swift playback, stamping and saving for one open song
    AudioSession.swift the playback session, held only while the beat plays
    SyncEngine.swift  the seam a cloud engine will come through
  SYNC.md             how songs will sync
windows/
  Cargo.toml          the Windows app, a separate crate on the same core
  src/main.rs         window, tabs, lyric sheet, transport, dialogs
  src/audio.rs        decode once to stereo, play through cpal, seek by position
  src/analysis.rs     tempo and key suggestions, key reference
  src/project.rs      project folders, staging save, session recovery
  src/model.rs        lyric lines and the JSON shapes shared with the Mac
```

## Building

The Xcode project has a "Build Rust core" phase that runs `cargo build --release`
before compiling Swift, so building the app is enough. Requirements: Xcode 26 or
newer and Rust from <https://rustup.rs>.

Open `apple/Rustyics.xcodeproj` and press ⌘R, or from the project root:

```sh
xcodebuild -project apple/Rustyics.xcodeproj -scheme Rustyics \
  -configuration Debug -derivedDataPath build build
open build/Build/Products/Debug/Rustyics.app
```

The core also runs on its own:

```sh
cargo test                       # peaks, timing, .lrc read/write
```

The phone is the `RustyicsMobile` scheme in the same project. Its "Build Rust
core" phase builds the core for the platform being built —
`aarch64-apple-ios-sim` for the simulator, `aarch64-apple-ios` for a device —
and the target links the matching archive:

```sh
xcodebuild -project apple/Rustyics.xcodeproj -scheme RustyicsMobile \
  -configuration Debug -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/ios build
xcrun simctl install booted build/ios/Build/Products/Debug-iphonesimulator/Rustyics.app
xcrun simctl launch booted dev.rustyics.app.mobile
```

The simulator needs no Apple account. A personal iPhone needs a development team
in the target's signing settings — a free Apple ID installs builds that expire
after seven days; TestFlight needs the paid program.

## Using it

1. **Attach audio** — drop a file on the card, or use *Choose File…*. MP3, M4A,
   WAV, AIFF and FLAC all play through AVFoundation, and the waveform is decoded
   in the background. The circular arrow beside the file name replaces the beat;
   if a first beat or loop is set, it asks first.
2. **Write the sheet** — a line per row. Return opens the next line; pasting a
   block of lyrics fills the rows below.
3. **Time it** — two strips, and they do different jobs. *Track* is the whole
   song; *Zoom* is the eight seconds either side of the playhead, with numbered
   bars, the loop's band and a drag that slides the song beneath a pinned
   marker. Press play, then click a line's *Stamp* chip (or press ⌘T) to give it
   the playhead. *Stamp next* outlines the row it will use; editing an untimed row
   targets that row, and blank rows are skipped otherwise. After a stamp the sheet
   scrolls to the next untimed written line. A stamped chip jumps back to that moment, and
   the − and + chips that appear on hover or focus move it a tenth of a second
   either way.
4. **Snap to the beat** — with *Snap to beat* on (the default, in *Settings*) and
   a BPM and first beat set, a stamp lands on the nearest quarter beat of that
   grid instead of a few hundredths off it.
5. **Everything else is in the card's ⋯ menu** — *Song details* (title, artist,
   key, lyric offset), *Notes*, *Auto-time lines* and *Clear timestamps*. BPM, tap
   tempo, first beat and *Suggest* sit in the *Tempo* row under the file.
6. **Export** — the sheet's ⋯ menu writes a `.lrc` with `[ti:]`, `[ar:]` and one
   `[mm:ss.xx]` line per timed line, and reads one back.
7. **Save the project** — the *Project* menu or *File > Save* (⌘S) writes a
   `.rustyics` folder holding `project.json`, a copy of the beat and `lyrics.lrc`.
   Saving again writes back into that same folder; *Save As…*, *Open Project…* and
   *Open Recent* live in the Project menu, whose label reads *Saved* or *Unsaved*.
   *File* also carries *Open Project…* (⌘O) and *Save As…*, so the shortcuts work
   before the Project menu is opened. Working state is kept
   in `~/Library/Application Support/Rustyics/session.json` a moment after each
   change, so quitting without saving does not lose the sheet either.
8. **Sing along** — *Stage* (⇧⌘S, or the arrow button in the transport) puts the
   line at the playhead big in the middle of the window, the line before above it
   and the line after below. Click plays and pauses, Escape closes it.
9. **Make it yours** — *Settings* (⌘,) holds *Living backdrop* (the glow breathes
   slowly; the colours never change, and it is off by default) and *Snap to beat*.

### Loops

The *Loop* panel under the zoom strip shows the bars being practised —
`Bars 12–13 · 2 bars` — with the exact times in its tooltip. When the loop is
off the bar grid (before the first beat, before a tempo is set, or with a start
or end in the middle of a bar), the status shows its exact times instead. The *Loop* menu sets
1, 2, 4 or 8 whole bars from the bar under the playhead, or puts a start and end
at the playhead. The `−1 bar` and `+1 bar` buttons move the loop without changing
its length (`⌥⌘←` and `⌥⌘→`); the menu also moves it two bars. *Start at the
playhead* marks only a start: the panel says *Choose an end* until the end is
set. The switch beside the status turns a complete loop on or off, and *Lead-in*
(shown once both ends exist) hears a quarter, half or whole second before the
first bar on every pass, so the pickup is there each time while the bars
themselves keep their timing.

### Bars and lyrics

A timed line belongs to the bar its time falls in, and the zoom strip marks those
bars: the number turns blue and a small tab sits on the bar line, so a bar that
already has lyrics is never a guess. Only lines with text count as lyrics, so
clearing one removes its mark. The whole-song strip above it marks every written
line with a small blue tick, so lyrics are visible even when the zoom is looking
at another part of the song. With a loop set, writing gives the line the bar being
practised — the bar under the playhead while the playhead is inside the loop,
otherwise the loop's first bar — so lyrics written during a loop are dedicated to
those bars and show up marked straight away. A line getting its first text is
always dedicated; editing an older untimed draft only re-times it while the
playhead is inside the loop, and a line's ⋯ menu can put it in the loop's bar
outright. Lines written in the same bar share that bar's start time: a bar-level
stamp, not a karaoke-accurate one. The loop panel shows how many written lines its
bars hold and its badge names them on hover, *Bars → Bars with lyrics* lists bars
by their first line and jumps the loop to one, and a line's ⋯ menu can loop that line's bar.

### Line history

Every line keeps what it said before you started editing it, so a line typed over
by accident is not lost. Each edit session adds one entry — the text the line had
before the first keystroke — and a line with history grows a small clock button
beside it (and a *Line history…* item in its ⋯ menu) listing those texts with
**Restore** and **Copy**. The sheet's own ⋯ menu opens the same history for every
line at once, newest first, where a line deleted by mistake can be **added back**.
The entries are written beside the session in Application Support, so they are
still there after a quit, when undo is not.

## Shortcuts

- `Space` play or pause (outside a text field), `⌘P` play or pause
- `⌘T` stamp the next untimed written line
- `⌥←` / `⌥→` back or forward ten seconds
- `⌥⌘←` / `⌥⌘→` move the loop back or on a bar
- `⇧⌘S` the stage, `Escape` leaves it
- `⌘,` settings, `⌘S` save a project, `⌘O` open one

## iPhone

The phone app is a library of songs rather than one open sheet. Each song is its
own folder — `song.json`, a copy of the beat and a `lyrics.lrc` — keyed by an id
that never changes, which is what a cloud sync will follow later (see
[`apple/SYNC.md`](apple/SYNC.md)). Nothing syncs yet.

1. **New song** — the `+` in the library. The title is the first thing on the
   song screen; the beat is attached from Files, and it is copied into the app so
   it keeps playing after the picker is gone.
2. **Write and stamp** — a row per line, one under the other. Tapping a line's
   time chip stamps it at the playhead, or jumps there once it has a time. *Stamp*
   in the transport times the next untimed line.
3. **The beat strip** under the header is the whole track: drag anywhere on it to
   seek. Tapping *Attach a beat* when it is empty opens the picker.
4. **Stage** — the arrow in the header gives the line at the playhead the whole
   screen, the line before above it and the line after below. Tap to play and
   pause.
5. **The ⋯ menu** holds song details (BPM, key, tap tempo, first beat, *Suggest
   BPM & key*, lyric offset), the ideas pad, importing and exporting `.lrc`, and
   auto-timing or clearing the timestamps.

It is built not to eat the battery:

- Playback continues with the screen off (the `audio` background mode, with the
  playback session held only while the beat is playing), and the playhead is
  polled ten times a second — four in Low Power Mode — and only while the app is
  in the foreground.
- The backdrop is still by default, on both platforms, and it never changes
  colour: only the glow moves, slowly, when *Living backdrop* is on. A still
  window is also the cheapest thing this app can draw.
- Waveforms redraw when the peaks or the playhead change, never on a timeline of
  their own, and the peaks are computed once per beat, off the main thread.

## Windows app

**Rustyics for Windows 0.3.0** is the current build, and the repository's
**Releases** page has it two ways:

- **Installer** — `Rustyics-Setup-0.3.0.exe`. Installs into *Program Files*, adds
  a Start Menu entry (and an optional desktop icon), and registers Rustyics in
  *Settings → Apps* so it can be removed like anything else. Running a newer
  installer upgrades that same install instead of adding a second copy, and it
  closes a running Rustyics first.
- **Portable zip** — `Rustyics-Windows-x64.zip`. Unzip it anywhere and run
  `Rustyics.exe`; nothing is installed system-wide.

Neither is code-signed, so SmartScreen may ask about the first launch (**More
info** → **Run anyway**), and the installer shows the usual Windows permission
prompt. Windows 10 or 11 with normal OpenGL 3.3 graphics support is required.

**Updating** happens inside the app. The version button in the header opens
*About*, which asks GitHub for the newest release — offering its installer where
there is one, otherwise the zip — and the check also runs once quietly at launch,
so a newer build shows up as an *Update* button in the header. The installer
closes Rustyics and replaces it in place; the zip is a drop-in replacement.
Either way projects and the recovered session stay where they are, and nothing but
that version request leaves the app: no ids, no usage, no project.

The Windows version has the same workflow in a native window: attach or drop a
beat, play and seek on the waveform, write and stamp lines, auto-time, import and
export `.lrc`, and save `.rustyics` projects (including BPM, key and the first
beat). Beat and Timing are separate tabs, so neither needs scrolling at the
normal window size. It has no stage, zoom strip or notes editor yet, but it
keeps the notes pad a Mac project carries when it saves.

Supported audio: MP3, WAV, FLAC, OGG and AAC. M4A is not supported in this
version. Projects and session recovery live in the same formats as the Mac app;
the session file is `%APPDATA%\Rustyics\session.json`.

Shortcuts: Space plays or pauses, `S` stamps the next untimed line, `←`/`→` seek
five seconds, `Ctrl+S` saves, `Ctrl+O` opens, `Ctrl+Z` undoes a line or timing
change, and `H` opens the guide.

To build it yourself on Windows:

```sh
cargo build --release --manifest-path windows/Cargo.toml
# windows/target/release/Rustyics.exe
```

On macOS the same build can be cross-compiled with the MinGW toolchain and the
`x86_64-pc-windows-gnu` target:

```sh
rustup target add x86_64-pc-windows-gnu
CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER=x86_64-w64-mingw32-gcc \
  cargo build --release --target x86_64-pc-windows-gnu \
  --manifest-path windows/Cargo.toml
# windows/target/x86_64-pc-windows-gnu/release/Rustyics.exe
```

The GitHub Actions workflow builds and tests the executable on `windows-latest` for
every change under `windows/` or `src/`, and a tag named `windows-v*` attaches the
zip and the installer to a release, which is what the in-app check reads. The
installer is [Inno Setup](https://jrsoftware.org/isinfo.php) and is built from
`windows/installer/Rustyics.iss`:

```sh
ISCC.exe /DAppVersion=0.3.0 windows\installer\Rustyics.iss
# windows/dist/Rustyics-Setup-0.3.0.exe
```

## A project folder

```
Save Test.rustyics/
  project.json     the sheet, the notes pad, the track details, the beat's file name
  Ping.aiff        the copied beat, whatever it was called
  lyrics.lrc       the same lyrics, ready for any player
```

The beat is copied in, so the project keeps playing even if the original moves.
Re-saving a project that already holds the beat carries it through the replace.

## Design

One set of shapes, used everywhere: every panel — the card on the left, the
lyrics sheet and the transport — is a 26pt rounded rectangle with a hairline edge
(`Theme.panel`, `.glassPanel()`), whatever sits inside them (fields, stats, lyric
rows, the waveforms) is 18pt (`Theme.tile`), and anything you press is a capsule
(`.buttonStyle(.glass)`, the timestamp chips). Spacing is one scale and nothing
else: `Theme.gap` (16) between panels, `Theme.inset` (18) from a panel's edge to
what sits in it, `Theme.block` (12) between the blocks inside a panel,
`Theme.row` (10) between the things on one line and between the lyric rows, and
`Theme.tight` (6) between a label and the line under it. Titles and their quiet
lines are `Theme.SectionLabel` and `Theme.Caption`, so no view picks its own size
for them.

The card beside the sheet is only the beat: the file, the whole track, the eight
seconds around the playhead with numbered bars, and the loop — which bars it
covers, the buttons that move it one or two bars, and the lead-in that plays the
pickup before the first bar. Tempo and the first downbeat sit in the Tempo row;
the song's details, the ideas pad and auto-time are one ⋯ menu in its header,
with *Song details* and *Notes* opening as small sheets of their own, so nothing
on the card competes with the waveform. Each strip carries its own small label and a line saying what it is, so
which waveform is which is never a question. The sheet's header keeps one ⋯ menu too, for import,
export and following the playhead, and one *Add Line*. The two columns share one
top line and one bottom line: the Beat card fills its column like the sheet beside
it, so the strip of backdrop above the transport is the same under both.

The palette is fixed: a deep navy ink, one cool blue for anything you can press,
and a single warm glow in the backdrop. Nothing reads the clock and nothing is
hue-rotated, so a sheet, the stage and the window behind it are always the same
colour, and the interface cannot drift into a combination nobody chose. *Living
backdrop* only lets the glow breathe, over twenty seconds, and is off by default.

## Notes

- Nothing is sandboxed or notarized: the Mac app is ad-hoc signed for local use,
  and both apps read audio from wherever you picked it.
- The Rust core owns the text formats, so Swift never parses a timestamp or
  builds a `.lrc` by hand.
- The Windows app decodes the beat once to a temporary 16-bit PCM file and keeps
  a twenty-second window in memory, so playback memory stays flat however long
  the track is. Playback uses that 16-bit copy, and a seek or loop wrap resumes
  once the next window is read (a few tens of milliseconds). The file is about
  10 MB per minute at CD quality (more at higher sample rates). It is removed
  when the beat is replaced or the app closes; a crash can leave it in the
  system temp folder.
- `notes` is the one key of `project.json` older projects do not have; a missing
  one reads as an empty pad.
