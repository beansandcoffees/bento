import SwiftUI
import BentoCore

/// Identity of the artwork a cover cell must display: the display row id
/// (runtime track identity) PLUS the stable `(sourceID, relativePath)` ref,
/// so a reused cell can never treat artwork of a different track OR source
/// as current. `TrackRef` equality covers both coordinates.
struct RowArtworkKey: Equatable {
    let rowID: UUID
    let stableRef: TrackRef?
}

/// One cover-table cell (M8 track-list columns): 28 × 28 pt square with the
/// shared music-note placeholder treatment (same tokens as the playbar:
/// `albumCoverFill` / `albumCoverSymbol`, scaled down from the playbar's
/// 20 pt @ 52–68 pt to 12 pt @ 28 pt) and a 4 pt corner radius.
///
/// Row-reuse safety: SwiftUI `Table` recycles cell content, so the cell
/// carries its own identity guard:
/// - The shown image is bound to `loadedKey`; a re-render with a different
///   key shows the placeholder IMMEDIATELY (before any load runs), so
///   artwork of a previously displayed row is never visible.
/// - The load runs in `.task(id:)` — changing the row cancels the pending
///   load of the previous row. A late result is discarded via
///   `Task.isCancelled`; the shared decode has already been cached by
///   `TrackArtworkCache` for the next pass.
/// - Cache hits render synchronously in the first pass (no flicker);
///   cancelled requests never mark a track as missing (that guard lives in
///   the cache, which only caches results of completed decodes).
struct TrackCoverCell: View {
    let rowID: UUID
    let stableRef: TrackRef?
    /// nil ⇒ unresolved/missing file: the placeholder stays permanently.
    let fileURL: URL?
    let cache: TrackArtworkCache

    @State private var image: CGImage?
    /// Key the currently displayed image belongs to (nil ⇒ placeholder).
    @State private var loadedKey: RowArtworkKey?

    private var key: RowArtworkKey {
        RowArtworkKey(rowID: rowID, stableRef: stableRef)
    }

    var body: some View {
        ZStack {
            Rectangle().fill(M7Color.albumCoverFill)
            if let image, loadedKey == key {
                Image(image, scale: 1, orientation: .up, label: Text("Album artwork"))
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 12))
                    .foregroundStyle(M7Color.albumCoverSymbol)
            }
        }
        .frame(width: M7Layout.trackCoverSize, height: M7Layout.trackCoverSize)
        .clipShape(RoundedRectangle(cornerRadius: M7Layout.trackCoverCornerRadius))
        .task(id: key) {
            await loadArtwork()
        }
    }

    private func loadArtwork() async {
        // Synchronous reset BEFORE any await: a reused cell never keeps the
        // previous row's artwork, even for the first frame.
        image = nil
        loadedKey = nil
        guard let fileURL else { return } // placeholder stays

        // Synchronous fast paths — no await, no flicker:
        if let cached = cache.cachedImage(for: rowID) {
            image = cached
            loadedKey = key
            return
        }
        if cache.isKnownMissing(rowID) { return } // placeholder stays

        let result = await cache.artwork(for: rowID, fileURL: fileURL)
        // The cell was reused (or disappeared) while loading: this result
        // belongs to a replaced request — discard it here. The shared cache
        // has already stored the decode outcome for the next pass.
        guard !Task.isCancelled else { return }
        image = result
        loadedKey = key
    }
}
