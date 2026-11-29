# Rustyics

A lyric writer for macOS and Windows: attach the song, write the lines, stamp
them with the playhead, and export a `.lrc` that any player understands. The Mac
window is SwiftUI with Liquid Glass; the Windows window is native Rust with
egui. Both sit on the same Rust core for waveform peaks, timing and the `.lrc`
format.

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
  Rustyics.xcodeproj  the app (macOS 26.0 deployment target, arm64, ad-hoc signed)
  Rustyics/
    RustyicsApp.swift the window
    ContentView.swift header, two columns, file pickers, export panel
    AudioPanel.swift  attach/drop zone, track details, timing tools
    WaveformView.swift the drawn peaks, drag to seek
    LyricsEditor.swift the sheet: rows, stamp chips, follow-the-playhead
    PlayerBar.swift   the floating glass transport
    SongStore.swift   the attached audio, the playhead and the sheet
    Core.swift        the Swift face of the Rust core
    Models.swift      LyricLine, SongFile
    Theme.swift       backdrop and accents
    Rustyics-Bridging-Header.h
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

## Using it

1. **Attach audio** — drop a file on the card, or use *Attach Audio*. MP3, M4A,
   WAV, AIFF and FLAC all play through AVFoundation, and the waveform is decoded
   in the background.
2. **Write the sheet** — a line per row. Return opens the next line; pasting a
   block of lyrics fills the rows below.
3. **Time it** — press play, click a line's time chip (or the *Stamp* button in
   the transport) to give it the playhead. Clicking a stamped chip jumps back to
   that moment. *Auto-time lines* spreads the finished sheet evenly across the
   track if you would rather fix it up afterwards.
4. **Export** — the ↥ button in the lyrics panel writes a `.lrc` with `[ti:]`,
   `[ar:]` and one `[mm:ss.xx]` line per timed line; ↧ reads one back.
5. **Save the project** — *Save* writes a `.rustyics` folder holding
   `project.json`, a copy of the beat and `lyrics.lrc`. Saving again writes back
   into that same folder, and *Open* loads one. The app keeps working state in
   `~/Library/Application Support/Rustyics/session.json` a moment after each
   change, so quitting without saving does not lose the sheet either.

## Windows app

Download `Rustyics-Windows-x64.zip` from the repository's **Releases** page,
unzip it anywhere, and run `Rustyics.exe`. There is no installer and nothing is
installed system-wide. The executable is not code-signed, so Windows SmartScreen
may ask you to confirm the first launch (**More info** → **Run anyway**). It needs
Windows 10 or 11 with normal OpenGL 3.3 graphics support.

The Windows version has the same workflow in a native window: attach or drop a
beat, play and seek on the waveform, write and stamp lines, auto-time, import and
export `.lrc`, and save `.rustyics` projects (including BPM, key and the first
beat). Beat and Timing are separate tabs, so neither needs scrolling at the
normal window size.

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
`x86_64-pc-windows-gnu` target; the GitHub Actions workflow also builds the
executable on `windows-latest` for every change under `windows/` or `src/`.

## A project folder

```
Save Test.rustyics/
  project.json     the sheet, the track details and the beat's file name
  Ping.aiff        the copied beat, whatever it was called
  lyrics.lrc       the same lyrics, ready for any player
```

The beat is copied in, so the project keeps playing even if the original moves.
Re-saving a project that already holds the beat carries it through the replace.

## Design

One set of shapes, used everywhere: every panel — the two cards on the left, the
lyrics sheet and the transport — is a 26pt rounded rectangle with a hairline edge
(`Theme.panel`, `.glassPanel()`), whatever sits inside them (fields, stats, lyric
rows, the waveform) is 16pt (`Theme.tile`), and anything you press is a capsule
(`.buttonStyle(.glass)`, the timestamp chips). The left column hugs its two cards
and scrolls if the window is short, rather than stretching a panel into hollow
space, and the sheet ends with an *Add a line* row instead of a gap.

## Notes

- Nothing is sandboxed or notarized: the Mac app is ad-hoc signed for local use,
  and both apps read audio from wherever you picked it.
- The Rust core owns the text formats, so Swift never parses a timestamp or
  builds a `.lrc` by hand.
- The Windows app decodes the whole beat into memory so seeking and the waveform
  are instant; very long tracks therefore use correspondingly more RAM.
