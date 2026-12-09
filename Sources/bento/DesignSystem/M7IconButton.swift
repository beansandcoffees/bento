import SwiftUI

// MARK: - Compact icon-only button (Settings gear + close)
//
// ONE shared control for the two icon buttons of the sidebar settings
// flow (footer gear, panel close): identical compact style and identical
// 24 × 24 pt hit area.
//
// Feedback states, in Light AND Dark (dynamic theme tokens):
// - Rest: icon only, no bezel (plain look, like the ＋ section controls).
// - Hover: subtle fill (12 % of the Font & symbols color).
// - Pressed: native SwiftUI `ButtonStyle.isPressed` path, stronger fill
//   (20 %).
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
// Both buttons keep their accessibility labels ("Open Settings" /
// "Close Settings") and native help tooltips.

struct M7IconButton: View {
    let systemImage: String
    let accessibilityDescription: String
    let helpText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(M7Color.textPrimary)
                // Compact hit area — identical for gear and close.
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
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
/// holds keyboard focus).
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
