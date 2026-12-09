import AppKit
import SwiftUI

// MARK: - Native table surface + live table metrics (M7 iterations 2/3)
//
// SwiftUI `Table` exposes no styling API for its AppKit internals. This
// overlay finds the underlying `NSTableView` (+ header view + enclosing
// scroll view) in the same window and applies the M7 surface treatment:
//
// - table/scroll view/header draw NO background (themed card shows through),
// - alternating row bands are OFF, including filler rows — stable across
//   focus changes (the Build 2 screenshots showed the unused area changing
//   when the table gained focus),
// - the native grid is OFF: row rules are drawn by SwiftUI instead (cell
//   rules + the decorative rhythm below the last row), because the native
//   grid proved unreliable between real rows (missing) while painting in
//   filler space,
// - the NATIVE selection highlight is disabled (`.none`): it always paints
//   the system accent (blue) and cannot be recolored without subclassing
//   NSTableRowView. The selection STATE stays fully native (the same
//   binding drives click, multi-select, keyboard navigation, context
//   menus); the visible fill is drawn by SwiftUI cells using the shared
//   Vermilion selection color. Playback behavior is untouched.
// - a fixed 42 pt row height keeps the generous mockup rhythm.
//
// STYLING ONLY: no `target`/`delegate`/`dataSource` changes, no interaction
// bridges. Styling is reapplied on every layout pass (idempotent) because
// SwiftUI may recreate the underlying AppKit views at any time.
//
// The same overlay publishes the live metrics (header height, row height)
// so the SwiftUI-drawn decorative rule rhythm below the last row can align
// exactly with the real row grid.

/// Live metrics of the underlying `NSTableView`, published for the
/// SwiftUI-drawn decorative rules (header height determines where the row
/// grid starts inside the scroll viewport). The row pitch is NOT derived
/// from the AppKit `rowHeight` (SwiftUI overrides it) — the authoritative
/// pitch is `M7Layout.tableRowPitch`, enforced by the cell content.
@MainActor
final class M7TableMetrics: ObservableObject {
    @Published var headerHeight: CGFloat = 25
    @Published var rowHeight: CGFloat = M7Layout.tableRowPitch
}

struct M7TableSurfaceStyler: NSViewRepresentable {

    let metrics: M7TableMetrics

    func makeNSView(context: Context) -> NSView {
        let view = SurfaceStylingView()
        view.metrics = metrics
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? SurfaceStylingView)?.metrics = metrics
    }

    @MainActor
    private final class SurfaceStylingView: NSView {

        weak var metrics: M7TableMetrics?

        override func layout() {
            super.layout()
            styleEnclosedTables()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                self?.styleEnclosedTables()
            }
        }

        private func styleEnclosedTables() {
            guard let contentView = window?.contentView else { return }
            for case let table as NSTableView in allDescendants(of: contentView) {
                applySurface(to: table)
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

        @MainActor
        private func applySurface(to table: NSTableView) {
            // Flat, blended table: no border, header without background.
            table.style = .plain
            // Kill the alternating gray bands (real rows AND fillers) so
            // the surface stays identical before/after focus changes.
            table.usesAlternatingRowBackgroundColors = false
            // Transparent table + scroll view background: the themed card
            // beneath shows through everywhere.
            table.backgroundColor = .clear
            table.enclosingScrollView?.drawsBackground = false
            table.enclosingScrollView?.contentInsets = NSEdgeInsets()
            // M7 iteration 4: intercell spacing 0 removes the white gaps
            // between the per-cell selection strips (screenshot evidence:
            // separated strips instead of one continuous band) and lets the
            // per-cell rules run continuously across the whole row.
            table.intercellSpacing = NSSize(width: 0, height: 0)
            // The native grid paints unreliably (filler-only) and would
            // fight the SwiftUI rules; it is fully replaced.
            table.gridStyleMask = []
            // The native selection paint is always the system accent
            // (blue); the visible selection is drawn by the SwiftUI cells
            // (shared Vermilion fill). Selection STATE stays native.
            table.selectionHighlightStyle = .none
            // Attempt the target pitch on the AppKit side as well; the
            // AUTHORITATIVE pitch is enforced by the cell content
            // (`M7Layout.tableRowPitch` minHeight), because SwiftUI derives
            // the actual row height from the cell content and overrides
            // this value.
            table.rowSizeStyle = .custom
            table.rowHeight = M7Layout.tableRowPitch
            // Transparent header background so it blends into the panel.
            if let header = table.headerView {
                header.wantsLayer = true
                header.layer?.backgroundColor = NSColor.clear.cgColor
            }
            // Publish the LIVE header height for the decorative rule
            // rhythm. The row pitch is the enforced design constant — the
            // configured AppKit `rowHeight` is NOT published, because
            // SwiftUI's content-driven sizing overrides it (Build 3
            // evidence: configured 42 pt while rows rendered ≈ 17 pt).
            if let metrics {
                let headerHeight = table.headerView?.frame.height ?? 25
                if metrics.headerHeight != headerHeight {
                    metrics.headerHeight = headerHeight
                }
            }
        }
    }
}
