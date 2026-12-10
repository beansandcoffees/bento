import AppKit
import SwiftUI

// MARK: - Compact icon-only button (Settings gear + close + section Plus)
//
// ONE shared control for the sidebar's compact icon buttons (footer gear,
// panel close, Music Sources ＋, Playlists ＋): identical compact style and
// identical 24 × 24 pt hit area.
//
// Feedback states, in Light AND Dark (dynamic theme tokens):
// - Rest: icon only, no bezel (plain look, like the ＋ section controls).
// - Hover: subtle fill (12 % of the Font & symbols color).
// - Pressed: native SwiftUI `ButtonStyle.isPressed` path, stronger fill
//   (20 %).
// - Cursor (fix/sidebar-interaction review pass): a POINTING HAND across
//   the FULL hit area, declared as a native CURSOR RECT
//   (`M7PointingHandCursorArea` → `resetCursorRects`). History: the first
//   attempt used `NSCursor.push()` inside `onHover` — the handler fired,
//   but `NSHostingView` manages its own cursor rects and resets the
//   cursor on every mouse move, silently overriding the pushed cursor, so
//   the pointing hand never appeared. A cursor rect is MAINTAINED BY
//   APPKIT itself: it shows automatically while the pointer is over the
//   view's bounds and restores the previous cursor on exit — inherently
//   scoped to this control, with no push/pop balancing at all. The host
//   view never intercepts events (hitTest nil), so clicks, hover fills
//   and keyboard focus stay with the SwiftUI button.
// - Keyboard focus: FULLY NATIVE — no `.focusable(true)` registration
//   (an earlier build registered the button as an explicit focusable
//   element, which made the gear the window's INITIAL focus target: the
//   system focus ring appeared at launch before any keyboard interaction).
//   Plain buttons are reached by Tab when keyboard navigation is enabled,
//   the SYSTEM focus ring is the visible indicator on the reached button,
//   and Space/Return activate it — all native AppKit behavior. The
//   bespoke `@Environment(\.isFocused)` ring was removed (it never
//   rendered; the native ring is the reliable, documented path).
//
// All buttons keep their accessibility labels ("Open Settings" /
// "Close Settings" / "Add Music Folder…" / "New Playlist…") and native
// help tooltips.

struct M7IconButton: View {
    let systemImage: String
    let accessibilityDescription: String
    let helpText: String
    let action: () -> Void

    /// False while the button is temporarily non-interactive (the footer
    /// gear is hidden for hit testing while the Settings panel is open):
    /// the cursor-rect host then declares NO pointing hand, so the
    /// standard cursor shows over the footer area instead of a pointing
    /// hand bleeding through the invisible control. The default `true`
    /// keeps the previous initializer shape for every other call site.
    var isInteractive = true

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(M7Color.textPrimary)
                // Compact hit area — identical for every icon button.
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        // Cursor declaration over the FULL button frame (see the class
        // comment for why this is a cursor rect, not push/pop).
        .overlay(M7PointingHandCursorArea(isEnabled: isInteractive))
        .buttonStyle(M7IconButtonStyle())
        .help(helpText)
        .accessibilityLabel(accessibilityDescription)
    }
}

/// Hover / pressed visuals shared by every M7 icon button. The fills
/// derive from the Font & symbols color (see `M7Color.iconButton…`), so
/// they are visible on BOTH surfaces the buttons sit on (window
/// background and card surface) in Light and Dark. The focus indicator is
/// the native system focus ring (drawn around the button whenever it
/// holds keyboard focus). The CURSOR is intentionally NOT handled here:
/// it lives in the `M7PointingHandCursorArea` overlay, where AppKit — not
/// hover bookkeeping — owns the show/restore lifecycle.
struct M7IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        M7IconButtonFeedback(isPressed: configuration.isPressed) {
            configuration.label
        }
    }
}

private struct M7IconButtonFeedback<Content: View>: View {
    let isPressed: Bool
    @ViewBuilder let content: Content

    /// Hover tracking (native mouse-over path; `@State` works in this
    /// toolchain — the historical SwiftUIMacros note is obsolete).
    @State private var isHovered = false

    var body: some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(fill)
            )
            .onHover { isHovered = $0 }
    }

    private var fill: Color {
        if isPressed { return M7Color.iconButtonPressedFill }
        if isHovered { return M7Color.iconButtonHoverFill }
        return .clear
    }
}

// MARK: - Pointing-hand cursor rect (fix/sidebar-interaction review pass)

/// AppKit cursor-rect host for the pointing hand, macOS 14 compatible
/// (SwiftUI's cursor APIs start at macOS 15, and push/pop is defeated by
/// the hosting view's cursor management — see the class comment above).
/// The view is a pass-through: it declares ONE cursor rect for its bounds
/// in `resetCursorRects` (the SUPPORTED AppKit mechanism) and never
/// intercepts events, so clicks, hover fills, tooltips and keyboard focus
/// stay with the SwiftUI button underneath. AppKit shows and restores the
/// cursor itself on pointer enter/leave — nothing to balance, nothing to
/// leak onto unrelated controls (a cursor rect only exists within this
/// 24 × 24 pt host).
final class M7PointingHandCursorHostView: NSView {
    /// False while the wrapped control accepts no input (hidden gear
    /// behind the open Settings panel): no rect is declared.
    var isEnabled = true

    override func resetCursorRects() {
        guard isEnabled else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    // Pure cursor declaration — never take part in AppKit hit testing.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct M7PointingHandCursorArea: NSViewRepresentable {
    var isEnabled = true

    func makeNSView(context: Context) -> M7PointingHandCursorHostView {
        let view = M7PointingHandCursorHostView()
        view.isEnabled = isEnabled
        return view
    }

    func updateNSView(_ nsView: M7PointingHandCursorHostView, context: Context) {
        nsView.isEnabled = isEnabled
        // Re-evaluate the cursor IMMEDIATELY when the flag changes (the
        // gear hides behind the opening Settings panel) — without this
        // invalidation the stale rect would survive until the next window
        // cursor invalidation.
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}
