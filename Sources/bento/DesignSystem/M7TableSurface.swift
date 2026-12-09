import AppKit
import SwiftUI


// MARK: - Native table surface styling (M7)
//
// SwiftUI `Table` exposes no styling API for its AppKit internals. This
// overlay finds the underlying `NSTableView` (+ header view + enclosing
// scroll view) in the same window and applies the M7 surface treatment:
//
// - table/scroll view draw NO background (the themed card shows through),
// - alternating row bands are OFF, including filler rows — stable across
//   focus changes,
// - the native grid is OFF; the visible row rule is the full-width hairline
//   painted on each ROW VIEW's layer at the exact row boundary (AppKit side),
//   so the rule always spans the whole visible table width — per-cell rules
//   stop short whenever the last column does not stretch to the table width
//   (observed after view switches), and row-layer rules cannot have that
//   problem because row views always span the table width,
// - the NATIVE selection highlight is disabled (`.none`): it always paints
//   the system accent (blue). The selection STATE stays fully native (the
//   same binding drives click, multi-select, keyboard navigation, context
//   menus); the visible Vermilion fill is painted on the ROW VIEW layer so
//   it covers the full rendered row and uses EXACTLY the same row
//   boundaries as the row rules (both are derived from the row view's
//   bounds in the same pass) — no vertical offset between band and lines,
// - the stock table header is replaced by a themed subclass that paints an
//   OPAQUE surface band (library card color) over its full height: the
//   header lives INSIDE the clip view as the clip's first subview, so rows
//   scroll beneath it and would show through a transparent header. The
//   themed header is also raised above the row layers via `zPosition` and
//   sized to one track row. Column titles keep the native column rects
//   (alignment + resize tracking untouched).
//
// PERSISTENCE (runtime evidence): SwiftUI re-asserts its own configuration
// (`style`, `rowHeight`, `contentInsets`, alternating colors, backgrounds)
// on every update transaction — clicks, selection changes, scrolling, cell
// recycling. Two rules follow:
//
// 1. Layout-affecting properties (`style`, `rowHeight`, `rowSizeStyle`,
//    `contentInsets`) are deliberately NOT written back. Writing them
//    re-tiles the table, and the previous write-back made the list visibly
//    jump (SwiftUI asserted `.inset` — rows shifted ~5 pt — up to 0.25 s
//    before the correction landed). Their visual impact is absorbed by the
//    themed surface instead.
// 2. Drawing-only properties (alternating colors, backgrounds, grid,
//    selection highlight, header instance) ARE corrected, because
//    re-asserting them never re-tiles. Correction happens synchronously
//    via KVO inside the very transaction that re-asserted them (no visible
//    flash), with the slow timer below as a safety net for everything KVO
//    cannot see: new table instances, newly realized row views, header
//    instance swaps, separator views created before the SwiftUI-level
//    `.listRowSeparator(.hidden)` took effect.
//
// STYLING ONLY: no `target`/`delegate`/`dataSource` changes, no interaction
// bridges, no read-modify-write of selection state (the row fills mirror
// `selectedRowIndexes` read-only).

@MainActor
final class M7TableSurfaceController {

    /// Applies the themed surface to one table. Idempotent: writes only on
    /// drift, so the frequent guard passes are no-ops in the stable state.
    static func applySurface(to table: NSTableView) {
        // NOTE: `style`, `rowHeight`, `rowSizeStyle` and `contentInsets` are
        // deliberately NOT written — see the header comment above.
        if table.usesAlternatingRowBackgroundColors {
            table.usesAlternatingRowBackgroundColors = false
        }
        if table.backgroundColor.cgColor != NSColor.clear.cgColor {
            table.backgroundColor = .clear
        }
        if let scroll = table.enclosingScrollView, scroll.drawsBackground {
            scroll.drawsBackground = false
        }
        if table.intercellSpacing.width != 0 || table.intercellSpacing.height != 0 {
            table.intercellSpacing = NSSize(width: 0, height: 0)
        }
        if table.gridStyleMask != [] {
            table.gridStyleMask = []
        }
        if table.selectionHighlightStyle != .none {
            table.selectionHighlightStyle = .none
        }
        // Style correction LAST (its setter can have side effects on the
        // drawing properties above; the KVO net re-corrects those in the
        // same transaction).
        if table.style != .plain {
            table.style = .plain
        }
        if !(table.headerView is M7TableHeaderView) {
            installThemedHeader(on: table)
        }
        // Sticky header: opaque band in the card color, raised above the
        // row layers (the header is the clip view's FIRST subview, so rows
        // scroll beneath it and must be covered), sized to one track row.
        // Runtime evidence: the header frame height is never re-asserted by
        // SwiftUI (stable 28 pt through a whole interaction session), so
        // this one-time correction does not re-fight a layout value. The
        // correction MUTATES layout (header frame + clip origin), so it
        // must run OUTSIDE any layout pass — inside one, marking the window
        // for another layout pass crashes with a layout-loop exception
        // (observed in the fixture); it is therefore deferred to the next
        // main-queue tick.
        if let header = table.headerView {
            if !header.wantsLayer {
                header.wantsLayer = true
            }
            if header.layer?.zPosition != 100 {
                header.layer?.zPosition = 100
            }
            if abs(header.frame.height - M7Layout.tableHeaderHeight) > 0.5 {
                scheduleHeaderHeightCorrection(table)
            }
        }
        syncRowSurface(table)
        hideNativeRowSeparators(table)
    }

    /// Two-pass deferred correction of the sticky header height (see
    /// `applySurface`). Runs on the next main-queue ticks so it never marks
    /// the window for layout from within a layout pass.
    ///
    /// PASS 1 sets the header band to one track row and marks the table +
    /// scroll view for re-tile. It deliberately does NOT touch the scroll
    /// origin in the same tick: the compensating origin shift read back the
    /// STALE value immediately after `reflectScrolledClipView`, because the
    /// scroll range still reflects the old header height at that moment
    /// (runtime evidence, offscreen fixture). For lists shorter than the
    /// viewport the degenerate scroll range re-clamps the origin to the new
    /// top afterwards; for LONGER lists the stale origin persists — the
    /// first track stayed clipped behind the 50 pt header (22 pt on this
    /// OS) after every list switch.
    ///
    /// PASS 2 re-asserts the top scroll position once the re-tiled scroll
    /// range accommodates the new header height. It ONLY repairs the
    /// untouched fresh-mount state (origin still exactly at the stale
    /// native top): any origin movement in between is user scrolling and
    /// aborts the repair. Bounded retries cover the re-tile lag; no
    /// permanent polling.
    ///
    /// The pending sets are per-table (weakly held): during list switches a
    /// NEW table can need its own correction while a previous table's pass
    /// is still scheduled — a single global flag silently dropped that
    /// second correction.
    private static var pendingHeightCorrections = NSHashTable<NSTableView>.weakObjects()
    private static var pendingTopReassertions = NSHashTable<NSTableView>.weakObjects()
    private static func scheduleHeaderHeightCorrection(_ table: NSTableView) {
        guard !pendingHeightCorrections.contains(table) else { return }
        pendingHeightCorrections.add(table)
        DispatchQueue.main.async { [weak table] in
            if let table { pendingHeightCorrections.remove(table) }
            guard let table, table.window != nil else { return }
            guard let header = table.headerView,
                  abs(header.frame.height - M7Layout.tableHeaderHeight) > 0.5 else { return }
            // The clip origin at the NATIVE top position — where SwiftUI
            // mounted the table (origin = -(native header height)). Only
            // that untouched state is auto-repaired in pass 2.
            let staleTop = -header.frame.height
            let clipOrigin = table.enclosingScrollView?.contentView.bounds.origin.y
            header.frame.size.height = M7Layout.tableHeaderHeight
            table.needsLayout = true
            table.enclosingScrollView?.needsLayout = true
            if let clipOrigin, abs(clipOrigin - staleTop) < 0.5 {
                scheduleTopPositionReassertion(table, staleTop: staleTop, attempt: 0)
            }
        }
    }

    /// PASS 2 — see `scheduleHeaderHeightCorrection`. Re-asserts the top
    /// scroll origin AFTER the height change has been re-tiled; retries on
    /// the next main-queue tick while the scroll range still clamps the
    /// target (the re-tile may lag a tick). Bounded attempts.
    private static func scheduleTopPositionReassertion(
        _ table: NSTableView, staleTop: CGFloat, attempt: Int
    ) {
        guard !pendingTopReassertions.contains(table) else { return }
        pendingTopReassertions.add(table)
        DispatchQueue.main.async { [weak table] in
            if let table { pendingTopReassertions.remove(table) }
            guard attempt < 10, let table, table.window != nil, table.headerView != nil,
                  let scroll = table.enclosingScrollView else { return }
            let clip = scroll.contentView
            let origin = clip.bounds.origin.y
            // The viewport moved since the mount (user scroll or an already
            // correct position) — never fight it.
            guard abs(origin - staleTop) < 0.5 else { return }
            let target = -M7Layout.tableHeaderHeight
            clip.bounds = CGRect(
                origin: NSPoint(x: clip.bounds.origin.x, y: target),
                size: clip.bounds.size
            )
            scroll.reflectScrolledClipView(clip)
            if abs(clip.bounds.origin.y - target) > 0.25 {
                // The scroll range still reflects the old header height
                // (re-tile pending) — retry on the next tick.
                scheduleTopPositionReassertion(table, staleTop: staleTop, attempt: attempt + 1)
            }
        }
    }

    /// Replaces the stock header with a themed one: opaque surface band,
    /// plain column titles; native column geometry and resize hit-areas
    /// are untouched (column tracking lives in NSTableHeaderView's
    /// hit-testing, which this subclass does not override).
    static func installThemedHeader(on table: NSTableView) {
        guard let old = table.headerView else { return }
        let themed = M7TableHeaderView()
        themed.frame = old.frame
        table.headerView = themed
        for column in table.tableColumns {
            if !(column.headerCell is M7TableHeaderCell) {
                let themedCell = M7TableHeaderCell()
                themedCell.attributedStringValue = column.headerCell.attributedStringValue
                column.headerCell = themedCell
            }
        }
    }

    /// Row surface pass: paints the Vermilion selection fill AND the
    /// full-width bottom rule on each ROW VIEW's layer. Both derive from
    /// `rowView.bounds` in the SAME pass, so the band and the rules share
    /// exactly the same row boundaries (no vertical offset). The rule is
    /// omitted beneath the actual last row (`numberOfRows - 1`), so there
    /// is exactly one separator between adjacent tracks and nothing under
    /// the last track — independent of which rows are currently visible.
    ///
    /// Row-layer rules are full width BY CONSTRUCTION: row views always
    /// span the whole table width, while per-cell rules stop short whenever
    /// the last column does not stretch to the table width (observed after
    /// view switches). Selection behavior itself is untouched — the fill
    /// mirrors `selectedRowIndexes` read-only.
    static func syncRowSurface(_ table: NSTableView) {
        let selected = table.selectedRowIndexes
        let lastRow = table.numberOfRows - 1
        for row in 0..<min(table.numberOfRows, 512) {
            guard let rowView = table.rowView(atRow: row, makeIfNecessary: false) else { continue }
            if !rowView.wantsLayer { rowView.wantsLayer = true }
            guard let layer = rowView.layer else { continue }
            layer.backgroundColor = selected.contains(row)
                ? M7Color.selectionFillCG.cgColor
                : NSColor.clear.cgColor
            // The full-width rule at the row's bottom edge. Managed as a
            // named sublayer so the frequent passes are idempotent (find →
            // update frame/visibility instead of re-creating).
            let ruleLayer: CALayer
            if let existing = layer.sublayers?.first(where: { $0.name == "m7RowRule" }) {
                ruleLayer = existing
            } else {
                ruleLayer = CALayer()
                ruleLayer.name = "m7RowRule"
                ruleLayer.backgroundColor = M7Color.rowSeparatorCG.cgColor
                ruleLayer.allowsEdgeAntialiasing = false
                layer.addSublayer(ruleLayer)
            }
            let height = layer.bounds.height
            ruleLayer.frame = CGRect(x: 0, y: height - 1, width: layer.bounds.width, height: 1)
            // Coordinates of a layer-backed flipped view are flipped as
            // well (verified in the isolated runtime session: the hairline
            // sits at the row's bottom edge, not at its top).
            ruleLayer.isHidden = row == lastRow
        }
    }

    /// Hides the table's private native separator-drawing subviews
    /// (`_NSTableRowSeparatorDrawingView`): SwiftUI's `Table` draws its own
    /// inset row separators even with `.plain` style and an empty grid
    /// mask, producing a second, shorter line slightly above the real row
    /// boundary. The visible rule is the full-width row-layer hairline
    /// painted by `syncRowSurface`; `.listRowSeparator(.hidden)` removes
    /// this view at the source for rows realized afterwards — this hide
    /// covers the rows realized before that modifier is applied, and is
    /// idempotent (runs on every guard pass, no-op in the stable state).
    static func hideNativeRowSeparators(_ table: NSTableView) {
        for row in 0..<min(table.numberOfRows, 512) {
            guard let rowView = table.rowView(atRow: row, makeIfNecessary: false) else { continue }
            for subview in rowView.subviews
            where String(describing: type(of: subview)).contains("Separator") {
                subview.isHidden = true
            }
        }
    }
}

// MARK: - Themed header (no white bezel)

/// Opaque sticky table header: paints the library card surface over the
/// FULL header band (rows scrolling beneath it disappear behind it), then
/// draws only the column titles (the superclass paints the white
/// `headerColor` band). Column titles are drawn from the header cells'
/// attributed strings, so font/attributes stay the system ones; the title
/// column rects match the table's cell rects exactly. Sorting is not used
/// by this table (no sort descriptors), so no indicator drawing is needed.
/// Column resize tracking lives in NSTableHeaderView's hit-testing, which
/// this subclass does not override — resizing keeps working.
final class M7TableHeaderView: NSTableHeaderView {

    override func draw(_ dirtyRect: NSRect) {
        // Opaque band in the card color, over the whole header height and
        // width (full-width, also beyond the column area).
        M7Color.surfaceCG.setFill()
        bounds.fill()
        for index in 0 ..< (tableView?.tableColumns.count ?? 0) {
            let rect = headerRect(ofColumn: index)
            guard rect.intersects(dirtyRect) else { continue }
            guard let cell = tableView?.tableColumns[index].headerCell else { continue }
            let title = cell.attributedStringValue
            if !title.string.isEmpty {
                let size = title.size()
                let origin = NSPoint(x: rect.minX + 4, y: rect.midY - size.height / 2)
                title.draw(at: origin)
            }
        }
    }
}

/// NSTableHeaderCell variant whose own drawing is transparent — used only
/// so the header view can hand off the title text (attributes preserved via
/// `attributedStringValue`).
final class M7TableHeaderCell: NSTableHeaderCell {}

// MARK: - SwiftUI bridge

struct M7TableSurfaceStyler: NSViewRepresentable {

    func makeNSView(context: Context) -> NSView {
        SurfaceStylingView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    @MainActor
    private final class SurfaceStylingView: NSView {

        /// Slow safety-net guard (see the file header for what it corrects
        /// and why KVO alone is not enough). The check is a handful of
        /// property reads plus compare-then-write; the interval is a
        /// compromise between immediacy and negligible cost.
        private var guardTimer: Timer?
        /// The table currently KVO-observed.
        private var observedTable: NSTableView?
        private var observations: [NSKeyValueObservation] = []

        override func layout() {
            super.layout()
            styleEnclosedTables()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                DispatchQueue.main.async { [weak self] in
                    self?.styleEnclosedTables()
                }
            }
            restartGuard()
        }

        private func restartGuard() {
            guardTimer?.invalidate()
            guardTimer = nil
            observedTable = nil
            observations.removeAll()
            guard window != nil else { return }

            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self, self.window != nil else {
                        // The styling view left the window (e.g. SwiftUI
                        // replaced the table identity) — retire the guard.
                        timer.invalidate()
                        return
                    }
                    self.styleEnclosedTables()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            guardTimer = timer

            styleEnclosedTables()
        }

        private func styleEnclosedTables() {
            guard let contentView = window?.contentView else { return }
            let tables = allDescendants(of: contentView).compactMap { $0 as? NSTableView }
            for table in tables {
                observeTable(table)
                M7TableSurfaceController.applySurface(to: table)
            }
        }

        /// KVO on the properties SwiftUI re-asserts during interaction.
        /// All corrected properties are drawing-only (never re-tile), and
        /// the synchronous correction happens inside the same transaction
        /// that re-asserted them — no visible flash.
        private func observeTable(_ table: NSTableView) {
            guard observedTable !== table else { return }
            observedTable = table
            observations.removeAll()
            func observe<T>(_ keyPath: KeyPath<NSTableView, T>) {
                observations.append(table.observe(keyPath, options: []) { [weak self] _, _ in
                    MainActor.assumeIsolated {
                        self?.styleEnclosedTables()
                    }
                })
            }
            observe(\.usesAlternatingRowBackgroundColors)
            observe(\.backgroundColor)
            observe(\.gridStyleMask)
            observe(\.selectionHighlightStyle)
            observe(\.intercellSpacing)
            observe(\.headerView)
            observe(\.selectedRowIndexes)
            observe(\.style)
            if let scroll = table.enclosingScrollView {
                observations.append(scroll.observe(\.drawsBackground, options: []) { [weak self] _, _ in
                    MainActor.assumeIsolated {
                        self?.styleEnclosedTables()
                    }
                })
            }
        }

        private func allDescendants(of view: NSView) -> [NSView] {
            var result: [NSView] = []
            var stack: [NSView] = [view]
            while let current = stack.popLast() {
                result.append(current)
                stack.append(contentsOf: current.subviews)
            }
            return result
        }
    }
}
