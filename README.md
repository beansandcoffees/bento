# bentō

**bentō** is a native, local-first music player for macOS by **mū:mechanics**.
It organizes the music that is already on your Mac — and never touches it:
original files always stay where they are. bentō never modifies, moves,
renames, or deletes source music. Built with native Swift + SwiftUI. No
third-party code dependencies. Ships as a Universal binary for Intel and
Apple Silicon Macs. Free download.

## Features

### Library
- Add any folder as a **music source** — bentō discovers audio files
  recursively (mp3, m4a, aac, wav, aif/aiff, flac, caf) in the background,
  with progress and cancellation
- Metadata (title, artist, album, duration) is read asynchronously via
  AVFoundation; embedded album artwork loads on demand for the current track
- Music sources persist across launches and are rescanned automatically at
  startup; temporarily unavailable sources (an offline NAS or external
  drive) stay registered and can be rescanned later
- Strictly read-only over your files: both scanning and playback have been
  verified by automated tests to never write to, or modify, a source file
- Library data lives locally in `Application Support/bento/library.json`,
  written atomically with an automatic last-known-good backup; corrupted
  data is never silently overwritten

### All My Music & playlists
- **All My Music** is the authoritative curated collection; a track may live
  in many playlists, and playlist membership is always a subset of My Music
- Adding a track to a playlist imports it into My Music in one step;
  removing a track from My Music removes it from every containing playlist
  (behind a confirmation dialog)
- Optional emojis for playlists; collapsible sidebar sections

### Playback
- Double-click any track to play; play/pause, previous/next, a seekable
  progress slider, playback-only volume, automatic track advance, plus
  **Shuffle** and **Repeat** in the player bar
- Missing or unplayable files are skipped gracefully (with anti-loop
  protection); rescans never interrupt ongoing playback
- Playback stops at the end of the queue

### Appearance
- Light, Dark, and System theme options that follow or override the macOS
  appearance, persisted across launches
- The interface is set in **IBM Plex Mono** with a custom bentō wordmark

## Requirements

- A Mac with macOS 14.0 (Sonoma) or later
- Intel or Apple Silicon — no Rosetta 2 required

## Installation

1. Download the latest bentō ZIP archive from the
   [latest GitHub release](https://github.com/beansandcoffees/bento/releases/latest).
2. Unzip the archive and drag **bento.app** into your **Applications**
   folder.
3. Launch bentō from Applications. See *First Launch & Gatekeeper* below if
   macOS asks for confirmation.

## First Launch & Gatekeeper

bentō is ad-hoc signed but **not notarized**. Because of this, macOS may
block the first launch of the official download with the message that the
app "cannot be verified". To allow it:

1. If a warning dialog appears, click **Done** (do not move it to Trash).
2. Open **System Settings → Privacy & Security** and scroll to the
   **Security** section.
3. Next to the message about bentō being blocked, click **Open Anyway**,
   then confirm with **Open**.

This manual approval is required only for the first launch: macOS may ask
for approval again after an update. After that, bentō starts normally.

## Getting Started

1. In the sidebar, find the **Music Sources** section and click the **＋**
   button next to its title.
2. Choose a folder that contains your music in the open panel.
3. bentō registers the folder and scans it in the background; discovered
   tracks appear in **All My Music**.

Your files are only read, never written — the folder stays exactly as it
is, and you can remove the source at any time.

## Building from Source

### Development requirements

- macOS with Command Line Tools or full Xcode (no Xcode requirement is
  encoded in the build script; the package manifest requires Swift Tools
  5.9)
- No third-party code dependencies

### Build the app bundle

```sh
./Scripts/build.sh               # universal build (arm64 + x86_64), bundle,
                                 # sign and launch -> build/bento.app
./Scripts/build.sh --no-launch   # build and verify only, without launching
open build/bento.app             # launch an already built app
```

The script compiles the app twice (arm64 and x86_64 release passes), merges
the two thin binaries with `lipo` into a single Universal executable,
generates the app icon with the native `sips`/`iconutil` tools, and ad-hoc
signs the bundle after the merge. No paid Apple Developer account is
required for local use.

### Run the tests

The project uses **Swift Testing** (`Testing.framework`), not XCTest,
because XCTest's runtime is bundled with full Xcode rather than the
standalone Command Line Tools:

```sh
swift test --disable-xctest --enable-swift-testing
```

Note: if a compile with interleaved errors occurs, delete `.build/out` once
before re-running; `-j 1` is another stable fallback.

## Verifying the Build

```sh
lipo -info build/bento.app/Contents/MacOS/bento
# expected output: x86_64 arm64
```

```sh
plutil -lint build/bento.app/Contents/Info.plist   # -> OK
codesign --verify --strict --verbose=1 build/bento.app
```

## Architecture & Testing Notes

- `Sources/BentoCore/` holds the testable core (models, source access,
  discovery, metadata, view models, the AVPlayer playback engine, and the
  persistence layer); `Sources/bento/` is the thin executable with the
  SwiftUI views. One shared `AppModel` is handed to every window, so a
  second window cannot fork persistence state.
- Track identity is the `(sourceID, relativePath)` pair, persisted as a
  stable reference; the library document uses schema version 2, with a
  one-time v1→v2 migration guarded by an immutable pre-migration snapshot.
- The test suites cover discovery, metadata, scanning, playback state and
  queue behavior, artwork extraction, persistence roundtrips, backup
  recovery, schema migration, My Music/playlist membership rules, and a
  read-only integrity guarantee over the whole scan and playback pipeline.
- The Universal binary (x86_64 + arm64) is verified automatically by the
  build script (`lipo`, signature check); the minimum deployment target is
  macOS 14.0. This does not imply that every macOS release from 14.0 onward
  has been individually exercised.

## Limitations

- bentō is ad-hoc signed and not notarized, so the first launch — and any
  updated build — may require manual approval (see *First Launch &
  Gatekeeper* above)
- The development build is **not sandboxed**; folder access comes from the
  user's explicit choice in the native open panel (security-scoped
  bookmarks are reserved for a future step)
- Sources persist across launches, but track runtimes (queue, playing
  state) are session-only by design; scanned tracks reappear via rescan at
  startup
- Renaming or moving a file inside its source makes the old reference
  resolve as "unavailable" — no fuzzy matching, no silent substitution
- Network mounts (NAS) work through the same code path (playback included)
  but have not been tested on real hardware
- Verified playback formats (automated fixtures): WAV, AIFF, CAF (PCM),
  M4A with AAC and M4A with Apple Lossless; FLAC and raw AAC (ADTS) are
  discoverable but their real-file playback still needs manual verification
- No external artwork download, ever; unsupported or corrupt embedded
  artwork falls back to a generic placeholder

## License

bentō is free and **source-available**, not open-source in the OSI sense.
The source code is publicly readable under the
[MIT License](LICENSE) with the
[Commons Clause License Condition v1.0](LICENSE): use, modification, and
redistribution are free of charge, but selling the software itself is not
permitted. See the [LICENSE](LICENSE) file for the complete license texts.

Third-party license notices are preserved: bentō bundles the **IBM Plex
Mono** typefaces by IBM Corp., licensed under the SIL Open Font License
1.1 — the complete license text is kept in
[`Sources/bento/Fonts/OFL.txt`](Sources/bento/Fonts/OFL.txt).

## Credits

bentō is designed and developed by **mū:mechanics**.

IBM Plex Mono © 2017 IBM Corp. with Reserved Font Name "Plex", licensed
under the SIL Open Font License, Version 1.1.
