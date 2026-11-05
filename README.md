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
- **M4** – Two-column layout: the main window's left column holds the music
  sources (top) and a dedicated Now Playing section (bottom) that integrates
  ALL playback controls — the former bottom player bar was retired. The right
  column (≈70 %, min 240/max 380 pt left) keeps the native track table as
  primary content with a subtle playing/paused/loading indicator in the
  first column. Embedded album artwork loads on demand for the current track
  only (AVFoundation + ImageIO thumbnails off the main thread, bounded
  in-memory cache, generic placeholder when absent); scans stay artwork-free.
- **M5 Phase 1** – Persistence & stable identity: sources survive restarts
  (`Application Support/bento/library.json`, atomic writes + last-known-good
  backup, schema versioning; corrupted data is never silently overwritten —
  the store falls back to its backup or enters a read-only-safe mode that
  leaves the on-disk data untouched). Sources are restored with their
  original persistent IDs at launch and rescanned automatically; temporarily
  unavailable sources (offline NAS/drive) stay registered and can be
  rescanned later. Explicitly `Remove Source` retires the record (identity +
  root URL) instead of deleting it, so future collection references for that
  source stay resolvable. Tracks carry a persistent `stableRef`
  (`TrackRef = sourceID + relativePath`) next to the per-scan runtime `id`;
  it is byte-stable across rescans and restarts. My Music and Playlists
  fields exist in the document schema but remain empty until later M5
  phases.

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

**Reliable, verified procedure (M5 Phase 6, CLT 27.0 / Swift 6.4):** load the
Testing macro plugin explicitly from the command line. Repeated runs of the
FULL suite (154 tests) pass reliably this way, while plain `swift test`
intermittently fails to load the `TestingMacros` plugin ("plugin for module
'TestingMacros' not found") — the same flaky in-process mechanism that earlier
motivated manifest-level workarounds. The toolchain path is deliberately NOT
encoded in `Package.swift`: an absolute path in the manifest would break
portability between machines (CLT vs. full Xcode) and toolchain versions.

```bash
swift test \
  --disable-xctest --enable-swift-testing \
  -Xswiftc -load-plugin-library \
  -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib
```

Plain `swift test` (no flags) is still accepted — it passes in many invocations
and is a quick smoke check, but treat a hard compile failure above as the known
flake, not a code regression, and re-run with the command above before
triaging.

Note: if a compile with interleaved errors occurs, delete `.build/out` once
before re-running; `-j 1` is another stable fallback.

Tests verify: file filtering, recursive discovery, empty folders, missing
metadata, corrupted files, scan cancellation, inaccessible sources, queue
ordering/navigation, playback state transitions, seeking with clamping,
end-of-track behavior, automatic skipping of missing/unplayable tracks with
anti-loop protection, source removal during playback, stale-operation
invalidation, real AVPlayer fixture playback (wav/aiff/caf/m4a-AAC/m4a-ALAC),
source-file integrity for both scans and playback (provably read-only),
on-demand artwork extraction (ID3 APIC fixture, bounded thumbnails, corrupt
payload tolerance), artwork-store stale-load invalidation plus caching,
and (M5 Phase 1) `TrackRef` identity validation/serialization, JSON
persistence roundtrips with atomic writes, backup recovery, unsupported-
schema and corruption rejection without data overwrites, explicit write-
failure reporting, source restoration with stable IDs across restarts,
retirement/re-add identity reuse, duplicate prevention, and the untouched-
files guarantee over the whole persistence pipeline.

Note: `swift test` without the flags above can intermittently fail to load
the `TestingMacros` plugin (a flaky in-process mechanism); the command above
loads the plugin library explicitly and is the reliable invocation. If a
compile with interleaved errors occurs, delete `.build/out` once before
re-running; `-j 1` is another stable fallback.

## Architecture (M2 + M3 + M4 + M5)

```
Sources/BentoCore/   testable core (models, access, discovery, metadata, ViewModel)
                     + Playback/ (state model, pure PlaybackQueue, AVPlayer engine)
                     + Core/Persistence/ (LibraryDocument models + BentoLibraryStore)
Sources/bento/       thin executable: AppModel (ONE shared store + model graph,
                     M5 Phase 6) + SwiftUI views
Tests/bentoTests/    Swift Testing suites (temporary fixture factory, integrity checks)
```

Shared app state (M5 Phase 6): `BentoApp` owns ONE `AppModel` (`@StateObject`)
— one `BentoLibraryStore` (single writer), one `MusicLibraryViewModel` (one
scan pipeline per source), one `PlaybackViewModel`/`AVPlayer`, one
`LibraryNavigationModel`, one `CollectionsViewModel`, one `PlaylistsViewModel`
— handed to every window, so a second window cannot fork persistence state or
lost-change-on-save scenarios. The sidebar navigation destination is shared by
design; per-window track-table selection stays local.

Boundaries: `SourceAccessController` (picker + readability) → `SourceScanner`
(read-only recursive walk, symlink-safe, cycle-guarded) → `TrackMetadataReader`
(Async AVFoundation, purely readable) → `MusicLibraryViewModel` (@MainActor
orchestration, concurrency-capped metadata reads) → `PlaybackViewModel`
(@MainActor playback orchestration, queue snapshot, anti-loop) →
`AudioPlaybackEngine` (small protocol; `AVPlayerPlaybackEngine` wraps one
`AVPlayer` with async asset preparation and per-item observers).

M5 identity & persistence: `TrackRef` (validated `sourceID` +
root-relative POSIX path; escaping/malformed paths are rejected at
construction AND at decoding) → `SourceRecord` / `PlaylistRecord` /
`LibraryDocument` (schema version 1; playlists + myMusic fields reserved) →
`BentoLibraryStore` (@MainActor; atomic `Data.write(.atomic)` writes to
`library.json` + a `library.json.bak` last-known-good copy; explicit
LoadResults/SaveResults; read-only safe mode after unrecoverable loads that
never overwrites damaged data; no debouncing — every user-initiated change
persists immediately). `MusicLibraryViewModel` takes an optional store:
nil = exact M4 session behavior (all existing flows/tests unchanged);
with a store it restores sources at init (original IDs, automatic scan for
accessible sources, `unavailable` state for offline ones) and persists
source additions/removals right away. Removal RETIRES the `SourceRecord`
into `document.retiredSources` (identity + root URL kept for future orphan
resolution; re-adding the same folder revives the original ID).

M4 playback presentation: `LibraryView` renders a GeometryReader-sized
two-column layout — left column = `SourceSectionView` + `NowPlayingView`
(controls relocated from the retired `PlayerBarView`, shared
`PlaybackViewModel`), right column = the native `Table` in `TrackListView`
with a first-column playing indicator. Artwork flows
`TrackArtworkLoader` (AVFoundation + ImageIO, off-main, bounded thumbnails)
→ `NowPlayingArtworkStore` (@MainActor, session-token invalidation, small
in-memory cache) → `NowPlayingView`.

## Current limitations (M2–M5 Phase 1)

- Development build is **not sandboxed**; folder access comes from the user's
  explicit choice in the native open panel. Security-scoped bookmarks are a
  future milestone (once sandboxing ships) — the `SourceRecord.bookmark`
  field is reserved and stays `nil` in Phase 1; none of that infrastructure
  is active in the code.
- Sources persist across launches (M5 Phase 1); tracks/filenames reappear via
  rescan at startup. Track *runtimes* (`Track.id`, queue, playing state) are
  still session-only by design. My Music and Playlists are schema-reserved
  but not yet implemented.
- Track identity is the `(sourceID, relativePath)` pair: renaming or moving a
  file inside its source makes the old reference resolve as "unavailable" in
  a future collection context — no fuzzy matching, no silent substitution.
- bentō's persistence data lives in `Application Support/bento/` only; a
  corrupted primary file is recovered from the backup in memory and only
  rewritten at the next user-initiated change; unrecoverable data is never
  overwritten (read-only safe mode).
- Table, source list and Now Playing are functional placeholders; the final
  design is created in Figma.
- Network mounts (NAS) work through the same code path (playback included)
  but were not tested on real hardware in development.
- Verified playback formats (automated fixtures): WAV, AIFF, CAF (PCM),
  M4A with AAC and M4A with Apple Lossless. FLAC/CAF/AAC are accepted by
  AVFoundation and discoverable, but real-file playback of FLAC, raw AAC
  (ADTS) and exotic CAF variants still needs manual verification with real
  files; undecodable content fails gracefully (visible error + auto-skip).
- Artwork support follows AVFoundation's `.commonIdentifierArtwork` mapping
  (verified automated: ID3v2 APIC/PNG in mp3). Unsupported or corrupt
  embedded artwork falls back to a generic placeholder. No external artwork
  download, ever.
- Space toggles play/pause via the window-wide keyboard shortcut on the play
  button; focused text fields natively take precedence. Global media keys,
  mini-player and crossfade are explicitly out of scope for M3.
- Toolchain note: this machine's Command Line Tools (SDK macOS 27.0) ship
  without `libSwiftUIMacros.dylib`, so `@State` cannot compile — the
  Now Playing/playing indicator logic and table selection use equivalent
  `@StateObject`-backed stores instead. Reinstalling CLT (full Xcode or a
  fresh CLT version) restores plain `@State`; the views can then be migrated
  back trivially.
