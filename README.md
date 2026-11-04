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
metadata, corrupted files, scan cancellation, inaccessible sources, and
source-file integrity (scans are provably read-only).

## Architecture (M2)

```
Sources/BentoCore/   testable core (models, access, discovery, metadata, ViewModel)
Sources/bento/       thin executable (app entry + SwiftUI placeholder views)
Tests/bentoTests/    Swift Testing suites (temporary fixture factory, integrity checks)
```

Boundaries: `SourceAccessController` (picker + readability) → `SourceScanner`
(read-only recursive walk, symlink-safe, cycle-guarded) → `TrackMetadataReader`
(Async AVFoundation, purely readable) → `MusicLibraryViewModel` (@MainActor
orchestration, concurrency-capped metadata reads).

## Current limitations (M2)

- Development build is **not sandboxed**; folder access comes from the user's
  explicit choice in the native open panel. Security-scoped bookmarks are a
  future milestone (once sandboxing ships) — none of that infrastructure is
  stubbed in the code.
- Sources/tracks are not stored between launches.
- Table UI is a functional placeholder; the final design is created in Figma.
- Network mounts (NAS) work through the same code path but were not tested on
  real hardware in development.
