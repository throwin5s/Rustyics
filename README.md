# Rustyics

A lyric writer for macOS: attach the song, write the lines, stamp them with the
playhead, and export a `.lrc` that any player understands. The window is SwiftUI
with Liquid Glass; the work behind it (waveform peaks, timing, the `.lrc` format)
is a Rust core.

![Rustyics](https://img.shields.io/badge/macOS-26%2B-blue)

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

- Nothing is sandboxed or notarized: the app is ad-hoc signed for local use, and
  it reads audio from wherever you picked it.
- The Rust core owns the text formats, so Swift never parses a timestamp or
  builds a `.lrc` by hand.
