# bentō

bentō is a native, local-first music player for macOS (Swift + SwiftUI, macOS 14+).
Original files always stay where they are — bentō never modifies, moves, renames,
or deletes source music.

## Milestones

- **M1** – App foundation (SwiftPM executable, Universal Binary, signed bundle).
- **M2** – Music sources & discovery: folder picker selection, recursive audio
  discovery (mp3, m4a, aac, wav, aif/aiff, flac, caf), asynchronous metadata
  (title/artist/album/duration) via AVFoundation, background scanning with
  progress/cancellation, and a minimal browsing UI.
  Sources and tracks are **session-only** in M2 (no persistence yet).
- **M3** – Audio playback: double-click-to-play with a session queue snapshot,
  play/pause, previous (restart above 3 s elapsed) / next, seekable progress
  slider, playback-only volume, automatic track advance, graceful skipping of
  missing/unplayable files with anti-loop protection, and a compact player
  bar (replacing the former footer; track count and actions stayed).
  Playback stops at the end of the queue; removing a source that plays
  stops audio (D1); rescans never interrupt playback.

## Build & Launch

Requires Command Line Tools only (no Xcode needed).

```bash
# Build Universal Binary (arm64 + x86_64), bundle, sign and launch
./Scripts/build.sh

# Build and verify only, without launching
./Scripts/build.sh --no-launch

# Launch an already built app
open build/bento.app
```

Verification commands:

```bash
lipo -info build/bento.app/Contents/MacOS/bento   # → x86_64 arm64
plutil -lint build/bento.app/Contents/Info.plist  # → OK
codesign --verify --strict --verbose=1 build/bento.app
```

## Tests (Swift Testing)

This project uses **Swift Testing** (`Testing.framework`), not XCTest, because
XCTest's runtime is bundled with full Xcode rather than Command Line Tools.
The CLT ships Swift Testing whose macro plugin SwiftPM does not load
automatically, hence the extra `-Xswiftc` flag:

```bash
swift test \
  --disable-xctest --enable-swift-testing \
  -Xswiftc -load-plugin-library \
  -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib
```

Tests verify: file filtering, recursive discovery, empty folders, missing
metadata, corrupted files, scan cancellation, inaccessible sources, queue
ordering/navigation, playback state transitions, seeking with clamping,
end-of-track behavior, automatic skipping of missing/unplayable tracks with
anti-loop protection, source removal during playback, stale-operation
invalidation, real AVPlayer fixture playback (wav/aiff/caf/m4a-AAC/m4a-ALAC),
and source-file integrity for both scans and playback (provably read-only).

## Architecture (M2 + M3)

```
Sources/BentoCore/   testable core (models, access, discovery, metadata, ViewModel)
                     + Playback/ (state model, pure PlaybackQueue, AVPlayer engine)
Sources/bento/       thin executable (app entry + SwiftUI placeholder views)
Tests/bentoTests/    Swift Testing suites (temporary fixture factory, integrity checks)
```

Boundaries: `SourceAccessController` (picker + readability) → `SourceScanner`
(read-only recursive walk, symlink-safe, cycle-guarded) → `TrackMetadataReader`
(Async AVFoundation, purely readable) → `MusicLibraryViewModel` (@MainActor
orchestration, concurrency-capped metadata reads) → `PlaybackViewModel`
(@MainActor playback orchestration, queue snapshot, anti-loop) →
`AudioPlaybackEngine` (small protocol; `AVPlayerPlaybackEngine` wraps one
`AVPlayer` with async asset preparation and per-item observers).

## Current limitations (M2/M3)

- Development build is **not sandboxed**; folder access comes from the user's
  explicit choice in the native open panel. Security-scoped bookmarks are a
  future milestone (once sandboxing ships) — none of that infrastructure is
  stubbed in the code.
- Sources, tracks and the playback queue are not stored between launches.
- Table UI and player bar are functional placeholders; the final design is
  created in Figma.
- Network mounts (NAS) work through the same code path (playback included)
  but were not tested on real hardware in development.
- Verified playback formats (automated fixtures): WAV, AIFF, CAF (PCM),
  M4A with AAC and M4A with Apple Lossless. FLAC/CAF/AAC are accepted by
  AVFoundation and discoverable, but real-file playback of FLAC, raw AAC
  (ADTS) and exotic CAF variants still needs manual verification with real
  files; undecodable content fails gracefully (visible error + auto-skip).
- Space toggles play/pause via the window-wide keyboard shortcut on the play
  button; focused text fields natively take precedence. Global media keys,
  mini-player and crossfade are explicitly out of scope for M3.
- Toolchain note: this machine's Command Line Tools (SDK macOS 27.0) ship
  without `libSwiftUIMacros.dylib`, so `@State` cannot compile — the player
  bar and table selection use equivalent `@StateObject`-backed stores
  instead. Reinstalling CLT (full Xcode or a fresh CLT version) restores
  plain `@State`; the views can then be migrated back trivially.
