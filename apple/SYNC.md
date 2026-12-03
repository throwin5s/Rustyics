# Syncing, when it lands

Nothing syncs yet. What exists today is the shape sync needs, so the day a cloud
engine arrives it is an implementation of one protocol rather than a redesign of
how songs are stored.

## The unit

One song is one folder:

```
Library/<songID>/
  song.json     a SongDocument
  beat.m4a      the beat, copied in
  lyrics.lrc    the same sheet, for anything else to read
```

`SongDocument` (`Rustyics/SongDocument.swift`) is the record. Three fields make
it syncable:

- **`songID`** — a UUID made once and never regenerated. Re-saving, renaming and
  moving a song keep it, so the same song on two devices is one object.
- **`revision`** — a counter bumped on every save, so "which copy is newer" is a
  number rather than a guess from file times.
- **`modifiedAt`** — ISO-8601, so a record is readable outside Swift without
  knowing what epoch `Date` encoded to.

`lines` already carry opaque per-line ids shared with the Windows app, so a line
can be matched across devices without rewriting the sheet.

## What is in place

- The phone app writes this layout for every song (`RustyicsMobile/SongLibrary.swift`).
- `SyncEngine` (`RustyicsMobile/SyncEngine.swift`) is the seam: `songChanged` after
  each debounced save, `songDeleted` on delete. `NoSyncEngine` is the shipping
  implementation and does nothing, because the local folder is already durable.
- The engine is injected at the app's entry point, one line:
  `@State private var library = SongLibrary(sync: CloudKitSyncEngine())`.

## The record on the server

iCloud's private database is the shortest route: no server to run, no account
system to build, and the beat can be a `CKAsset` rather than something a Worker
streams.

| SongDocument  | CloudKit                                   |
| ------------- | ------------------------------------------ |
| record type   | `Song`                                     |
| record name   | `song-<songID>`                            |
| zone          | `RustyicsZone` in the user's private DB    |
| title, artist | `String`                                   |
| bpm, key      | `String?`                                  |
| firstBeat, offsetMs | `Double` / `Int64`                   |
| lines         | `String` (the existing wire format)        |
| beatFile      | `CKAsset` (name kept in `beatFileName`)    |
| revision      | `Int64`                                    |
| modifiedAt    | `Date`                                     |
| deleted       | `Int64` tombstone stamp                    |

The lyrics travel as the tab-separated document `Core.document(from:)` already
produces, so the Rust core parses them on every platform and no schema drift is
possible between what the phone syncs and what the Mac reads.

## The engine

1. **Save → queue.** `songChanged` stores `songID` in a small outbox (one entry
   per song, coalesced), not one per keystroke.
2. **Upload on a settled clock.** A few seconds after the last change, or on
   background, the outbox is drained oldest-first with `CKModifyRecordsOperation`.
   A failed song stays queued; nothing else is blocked by it.
3. **Download on change.** A zone subscription plus `CKFetchRecordZoneChanges`
   with the stored change token. Only changed songs are fetched; the beat asset
   only when its record changed.
4. **Conflicts keep both.** If the incoming `revision` is newer and the local copy
   has unsaved-since-last-sync changes, the local copy is written out as a new
   song titled `Title (conflict, <device>)` rather than overwriting either. Losing
   a half-written line is worse than one duplicate to delete.
5. **Deletes are tombstones** for thirty days, so a delete on one device does not
   come back from another that has not synced yet.

## Battery

The same rules the phone app already follows, applied to the network:

- No polling. Sync runs after a save, on foreground, and on a background task.
- `BGProcessingTask` with `requiresExternalPower = false` and
  `requiresNetworkConnectivity = true`, scheduled opportunistically — not a
  timer, and skipped in Low Power Mode unless the user asked for a manual sync.
- Assets upload only for songs whose beat actually changed, never on a schedule.
- A manual "Sync now" in Settings is the escape hatch, so background work can
  stay conservative.

## What has to change when it lands

1. The Mac adopts `SongDocument` in place of `ProjectFile`. The fields map one to
   one (`audioFile` becomes `beatFile`), so it is a conversion function and a
   `.rustyics` folder that still opens; old projects get a `songID` on first save.
2. `SongLibrary` grows a `RemoteStore` and a merge step; the list shows conflict
   copies with their suffix and a small badge.
3. The Windows app keeps reading `project.json`; it can write `song.json` beside
   it in the same folder when it is ready, which is enough to join the same
   library without a sync client of its own.
