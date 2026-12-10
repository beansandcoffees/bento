import SwiftUI
import BentoCore

/// Compact, full-width player bar (M5 Phase 2) — the ONE player interface
/// of the app, spanning the bottom of the main window. It replaces the M4
/// left-column `NowPlayingView` as a visible component (which was deleted);
/// its control logic is carried over unchanged.
///
/// Layout (M7 iteration 2, extended by the playbar layout passes):
///   Headings row (outside card): "Current Song" … "Music Controls"
///   Card: [Artwork] [Title / Artist] [Elapsed | Seek | Duration]
///         [Last] [Pause/Play] [Next] [Shuffle] [Repeat]  [Volume icon | slider]
/// with the button labels (Last / Pause or Play / Next / Shuffle / Repeat)
/// below the 44x44 transport buttons. Shuffle and Repeat (feat/shuffle-
/// repeat) toggle the session modes on the shared playback queue: the
/// active control's icon AND label switch to the Burnt Vermilion accent.
///
/// Width allocation (second playbar layout pass, measurement fixed after
/// review): ALL horizontal sizes are computed by a deterministic allocator
/// (`allocate(contentWidth:…)`) from the width the parent OFFERS to the
/// playbar row. The offered width is measured ONCE at the OUTER container
/// (body VStack) — never at the card itself: the card's own HStack is
/// content-sized, so measuring it would read back the allocator's own
/// result and freeze the layout at the fallback width. One allocation
/// drives BOTH the section headings and the full-width card; the card
/// fills the offered width (never exceeds it), so the surface always spans
/// the playbar and the sum of the fixed children equals the content width
/// exactly:
///   - the seek group fills the remaining width and ends at the deliberate
///     gap (16 pt compact / 28 pt wide, interpolated) before Music Controls,
///   - the volume track grows toward 150 pt and never shrinks as the window
///     widens,
///   - at the 960 pt window minimum (feat/shuffle-repeat raised it from
///     860 pt so the five transport buttons + both sliders fit) both
///     slider tracks share the remaining pool EQUALLY (76.5 pt each);
///     metadata truncates first,
///   - even with hour-long timestamps (h:mm:ss reserves its extra width
///     up front) both sliders keep 61.5 pt at the minimum,
///   - artwork (52 → 68 pt) and the deliberate gap transition smoothly over
///     the content-width range 700…820 pt (window ≈ 1090…1210 pt),
///   - each time label reserves a width that covers every supported time
///     format (5 mono characters for m:ss / mm:ss and the empty "—"; longer
///     h:mm:ss values reserve their extra width up front), so switching
///     between the empty and playing states never moves the controls.
/// The "Music Controls" heading shares the computed cluster width, staying
/// aligned with the first transport button; the volume area stays flush
/// with the card's right inset.
///
/// Metadata (second-pass fix): playing states truncate cleanly on ONE line
/// with the full text in the tooltip. The empty state is keyed to the
/// ALLOCATED metadata width so its copy always fits:
///   - wide (metadata ≥ ≈110 pt): the documented "Nothing Playing" title
///     plus the visible playback hint (ellipsis-truncated if needed),
///   - compact (minimum width): the short "Idle" title; the hint moves
///     into the tooltip, where it is always available.
///
/// - Operates on the shared `PlaybackViewModel`: single playback state, one
///   audio engine, no second queue.
/// - Preserves the M3 keyboard shortcuts: Space toggles play/pause,
///   ⌘←/⌘→ select previous/next (view-attached shortcuts, no event monitors).
/// - Scrubbing keeps the slider at the user's dragged position until the
///   drag ends; the actual seek is issued exactly once when the drag
///   finishes (`ScrubState`, relocated 1:1 from the former player bar).
/// - Loading shows a spinner; failures show a warning icon plus the message
///   in the secondary line (tooltips carry the full text).
/// - Artwork loads on demand for the current track only (via
///   `NowPlayingArtworkStore`); a generic placeholder covers the empty and
///   no-artwork cases. The no-track-selected state degrades to the
///   "Idle"/"Nothing Playing" hint with the transport rules applied.
/// - Fixed, compact height for a stable layout at every supported window
///   size (860 × 480 minimum).
///
/// Note: `@StateObject`-backed stores are used instead of `@State`. The
/// pattern is kept unchanged in the Technical Cleanup; the historical note
/// about Command Line Tools lacking the `SwiftUIMacros` plugin is obsolete.
struct PlayerBarView: View {
    @ObservedObject var viewModel: PlaybackViewModel
    @StateObject private var artworkStore: NowPlayingArtworkStore
    @StateObject private var scrub = ScrubState()

    /// Width OFFERED by the parent to the whole playbar row, measured at
    /// the OUTER container (see `OfferedWidthKey`). `nil` until the first
    /// layout pass; the fallback is the offered width of the 960 pt window
    /// minimum, so the pre-measurement frame can never overflow.
    @State private var measuredOfferedWidth: CGFloat?

    /// Stable card height — M7 Build 1: documented "Playbar 932x84 px",
    /// raised to 96 pt in the first playbar layout pass (+12 pt starting
    /// value; the width resizes with the window). Must not change with
    /// track text lengths.
    /// Minimum window height is unchanged; the width minimum was raised in
    /// feat/shuffle-repeat so five labeled transport buttons and BOTH
    /// sliders stay usable (see `minimumContentWidth`).
    private static let barHeight: CGFloat = 96
    /// M7 iteration 3: enlarged transport button faces 36x36 pt; first
    /// playbar layout pass: 44x44 pt (+8 pt).
    private static let controlButtonSide: CGFloat = 44
    /// Label-frame width for "Shuffle": the bundled IBM Plex Mono Regular
    /// at 12 pt renders it 50.4 pt wide (7 × 7.2 pt monospace advance), so
    /// the 44 pt button-face frame truncates it ("Shuff…"). The label gets
    /// its own wider frame and stays CENTERED under the 44 pt button face
    /// (the VStack centers the narrower button inside the group). Every
    /// other label (Last/Play/Pause/Next ≤ 36 pt, "Repeat" 43.2 pt) fits
    /// the 44 pt frame.
    private static let shuffleLabelWidth: CGFloat = 52
    /// Horizontal breathing room between transport button groups; the
    /// separator's VISIBLE clearances to the Next and Shuffle button
    /// faces are exactly this wide (see `transportModeGapWidth`).
    private static let transportButtonSpacing: CGFloat = 14
    /// Total width of the Next↔Shuffle separator element. The 1 pt line
    /// sits 14 pt (standard button spacing) from the NEXT button face.
    /// On the right, the wider 52 pt "Shuffle" label frame adds a 4 pt
    /// inset before the VISIBLE 44 pt face — that slack INCREASES the
    /// clearance, so the element's trailing slack must be 14 − 4 = 10 pt:
    /// 14 + 1 + 10 = 25 pt. Both visible clearances (Next face → line,
    /// line → Shuffle face) then match the standard 14 pt button spacing.
    private static let transportModeGapWidth =
        2 * transportButtonSpacing + 1 - (shuffleLabelWidth - controlButtonSide) / 2

    // MARK: Width-allocation constants (second playbar layout pass)

    /// Card horizontal padding — applied ONCE around the card and
    /// subtracted EXACTLY ONCE when converting the measured offered width
    /// into the content width.
    private static let cardHorizontalPadding: CGFloat = 14
    /// Artwork side: 52 pt at the compact minimum, 68 pt at normal/wide
    /// widths; interpolated smoothly over the transition zone.
    private static let artworkCompact: CGFloat = 52
    private static let artworkWide: CGFloat = 68
    /// Deliberate gap between the seek group and the Music Controls area:
    /// 16 pt compact, 28 pt wide; interpolated over the same zone.
    private static let gapCompact: CGFloat = 16
    private static let gapWide: CGFloat = 28
    /// Smooth artwork/gap transition zone in CONTENT width: 700…820 pt
    /// (window ≈ 990…1110 pt).
    private static let transitionStart: CGFloat = 700
    private static let transitionSpan: CGFloat = 120
    /// Metadata (title/artist) width: grows with the window between the
    /// compact floor and the long-standing 260 pt cap; truncates FIRST when
    /// space is scarce. The floor is sized for the compact empty-state
    /// title "Idle" (4 mono characters ≈ 28.8 pt) on one line.
    private static let metadataFloor: CGFloat = 32
    private static let metadataMax: CGFloat = 260
    /// Metadata width needed by the wide empty-state title "Nothing
    /// Playing" (15 mono characters = 108 pt + pad). Below it the empty
    /// state switches to "Idle" and moves the hint into the tooltip.
    private static let idleTitleRequiredWidth: CGFloat = 110
    /// Sought width of the slider-track PAIR: the volume track targets
    /// 150 pt and the seek track keeps the same baseline, so metadata only
    /// grows beyond its floor once both tracks reach their targets.
    private static let soughtTrackPairWidth: CGFloat = 300
    /// Volume track target; below it the pool is split equally with the
    /// seek track (equal usable widths at the window minimum).
    private static let volumeTrackMax: CGFloat = 150
    /// IBM Plex Mono 12 pt advance = 0.6 em ⇒ 7.2 pt per character.
    private static let timeCharWidth: CGFloat = 7.2
    /// Every supported time format except h:mm:ss fits 5 characters
    /// (m:ss, mm:ss) — and the empty state ("0:00" / "—") does too — so a
    /// 5-character reservation keeps the geometry IDENTICAL between the
    /// empty and playing states.
    private static let timeFloorChars = 5
    /// Small safety pad on top of the character arithmetic.
    private static let timePadding: CGFloat = 2
    /// Content width of the 960 pt window minimum (960 − 262 outer column
    /// insets − 28 card padding; raised from 860/570 in feat/shuffle-
    /// repeat so the five labeled transport buttons fit while both slider
    /// tracks keep ≈86 pt each); also the measurement fallback.
    private static let minimumContentWidth: CGFloat = 698

    init(viewModel: PlaybackViewModel) {
        self.viewModel = viewModel
        _artworkStore = StateObject(wrappedValue: NowPlayingArtworkStore())
    }

    var body: some View {
        // M7 iteration 2: the two documented area titles ("Current Song" /
        // "Music Controls") sit ABOVE and OUTSIDE the player card, each
        // leading-aligned with its controls group (shared computed cluster
        // width). The card contains the controls only. Buttons carry their
        // labels BELOW (Last / Pause or Play / Next / Shuffle / Repeat);
        // Play/Pause follows the live playback state, Shuffle/Repeat follow
        // the session modes (accent-colored icon + label when active).
        let a = allocation
        return VStack(alignment: .leading, spacing: 8) {
            areaHeadings(a)
            playerCard(a)
        }
        // Measured at the OUTER container: this VStack fills the width the
        // parent offers (the heading row's Spacer keeps it at the offered
        // width regardless of the allocation), so the preference reports
        // the OFFERED width — never the card's own content-sized result.
        // The card itself is therefore NOT measured any more; the previous
        // self-measurement froze the layout at the fallback width.
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: OfferedWidthKey.self, value: geo.size.width)
            }
        )
        .onPreferenceChange(OfferedWidthKey.self) { measuredOfferedWidth = $0 }
        .onAppear {
            artworkStore.update(forTrack: viewModel.currentTrack)
        }
        .onChange(of: viewModel.currentTrack) { _, track in
            artworkStore.update(forTrack: track)
        }
    }

    // MARK: - Width allocation (deterministic)

    /// One row of the allocation: every horizontal size the playbar needs,
    /// computed once per offered width. Both the section headings and the
    /// full-width card consume THIS ONE allocation; all card children use
    /// its widths as FIXED frames, so their sum equals the content width
    /// exactly and no flexible HStack negotiation remains.
    private struct PlaybarAllocation: Equatable {
        let artworkSide: CGFloat
        let metadataWidth: CGFloat
        let elapsedWidth: CGFloat
        let seekTrackWidth: CGFloat
        let volumeTrackWidth: CGFloat
        let durationWidth: CGFloat
        /// Deliberate gap between the seek group and Music Controls.
        let controlsGap: CGFloat
        /// Width of the Music Controls cluster (transport + volume),
        /// shared with the heading alignment above the card.
        let controlsWidth: CGFloat
    }

    /// The allocation for the current measured offered width and time
    /// labels. The horizontal card padding is subtracted EXACTLY ONCE here.
    private var allocation: PlaybarAllocation {
        Self.allocate(
            contentWidth: measuredOfferedWidth.map { $0 - 2 * Self.cardHorizontalPadding }
                ?? Self.minimumContentWidth,
            elapsedWidth: reservedTimeWidth(viewModel.elapsedText),
            durationWidth: reservedTimeWidth(viewModel.durationText)
        )
    }

    /// Reserved width of ONE time label. The floor of 5 mono characters
    /// (5 × 7.2 pt = 36 pt + pad = 38 pt) covers m:ss, mm:ss and the empty
    /// state; an h:mm:ss value (7 characters) reserves its extra width as
    /// soon as the track loads instead of silently consuming the seek track.
    private func reservedTimeWidth(_ text: String) -> CGFloat {
        (Self.timeCharWidth * CGFloat(max(text.count, Self.timeFloorChars)))
            .rounded(.up) + Self.timePadding
    }

    /// Deterministic width allocator — a pure function of the card content
    /// width and the two reserved time-label widths.
    ///
    /// Budget (all values in pt, content width `I`):
    ///   reserve = artwork + 12 (↔metadata) + 12 (↔seek)
    ///           + elapsed + 6 + duration + 6        (time cluster)
    ///           + gap + 333                          (controls, non-track)
    ///     with 333 = transport (4 × 44 + 52 + 3 × 14 + 25, the 25 pt
    ///                Next↔Shuffle separator element incl. its 1 pt line
    ///                and the Shuffle face inset) + cluster spacing 16
    ///                + speaker icon 16 + icon↔slider 6
    ///   metadata = clamp(I − reserve − 300, 32, 260)
    ///   pool     = I − reserve − metadata
    ///   volume   = min(150, pool / 2)     (equal split below the target)
    ///   seek     = pool − volume          (absorbs the rest, ends at the gap)
    private static func allocate(
        contentWidth: CGFloat,
        elapsedWidth: CGFloat,
        durationWidth: CGFloat
    ) -> PlaybarAllocation {
        // Smooth compact→wide transition of artwork and gap.
        let t = min(max((contentWidth - transitionStart) / transitionSpan, 0), 1)
        let artworkSide = (artworkCompact + (artworkWide - artworkCompact) * t).rounded()
        let controlsGap = (gapCompact + (gapWide - gapCompact) * t).rounded()

        let transportWidth = 4 * controlButtonSide + shuffleLabelWidth
            + 3 * transportButtonSpacing + transportModeGapWidth      // 295
        let controlsNonTrack = transportWidth + 16 + 16 + 6          // 333
        let timeClusterWidth = elapsedWidth + 6 + durationWidth + 6
        let reserve = artworkSide + 12 + 12 + timeClusterWidth
            + controlsGap + controlsNonTrack

        let metadataWidth = min(
            metadataMax,
            max(metadataFloor, contentWidth - reserve - soughtTrackPairWidth)
        )
        let trackPool = contentWidth - reserve - metadataWidth
        let volumeTrackWidth = min(volumeTrackMax, trackPool / 2)
        let seekTrackWidth = trackPool - volumeTrackWidth

        return PlaybarAllocation(
            artworkSide: artworkSide,
            metadataWidth: metadataWidth,
            elapsedWidth: elapsedWidth,
            seekTrackWidth: seekTrackWidth,
            volumeTrackWidth: volumeTrackWidth,
            durationWidth: durationWidth,
            controlsGap: controlsGap,
            controlsWidth: controlsNonTrack + volumeTrackWidth
        )
    }

    // MARK: - Documented area titles (M7)

    private func areaTitle(_ text: String) -> some View {
        Text(text)
            .font(M7Type.playbarAreaTitle)
            .foregroundStyle(M7Color.textPrimary)
    }

    /// Heading row above the card: "Current Song" at the card's left edge,
    /// "Music Controls" leading-aligned above its cluster (shared computed
    /// width ⇒ the heading always sits over the first transport button).
    /// Its trailing edge matches the card's content trailing edge (both use
    /// the same horizontal padding).
    private func areaHeadings(_ a: PlaybarAllocation) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            areaTitle("Current Song")
            Spacer(minLength: 12)
            areaTitle("Music Controls")
                .frame(width: a.controlsWidth, alignment: .leading)
        }
        .padding(.horizontal, Self.cardHorizontalPadding)
    }

    /// The player card: artwork + metadata + seek on the left, deliberate
    /// gap, then transport + volume on the right. All groups are VERTICALLY
    /// CENTERED in the card; every child uses a FIXED allocated width, so
    /// the row fills the content width exactly and the volume area stays
    /// flush with the right card inset. The row FILLS the width offered by
    /// the parent (and never exceeds it — `.maxWidth: .infinity` clamps to
    /// the proposal, so a stale measurement cannot lock the layout wide);
    /// the card surface is attached after so it always covers the full
    /// card. The card is NOT self-measured.
    private func playerCard(_ a: PlaybarAllocation) -> some View {
        HStack(alignment: .center, spacing: 0) {
            currentSongCluster(a)
            Color.clear
                .frame(width: a.controlsGap, height: 1)
                .accessibilityHidden(true)
            musicControlsCluster(a)
                .frame(width: a.controlsWidth, alignment: .leading)
        }
        // Both bounds make the row fully flexible: it reports the CURRENT
        // offered width (clamped proposal) instead of inheriting the fixed
        // children's sum as a hard minimum. Without `minWidth: 0` the last
        // measured width propagated upward as the playbar's — and thus the
        // window content's — minimum width, freezing an oversized layout
        // during and after downsizing (resize regression, third pass).
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Self.cardHorizontalPadding)
        .frame(height: Self.barHeight, alignment: .center)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(M7Color.surface)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Documented areas (M7)

    /// "Current Song" controls group: artwork, metadata, seek.
    private func currentSongCluster(_ a: PlaybarAllocation) -> some View {
        HStack(alignment: .center, spacing: 12) {
            artworkView(side: a.artworkSide)
            metadata(a)
            seekCluster(a)
        }
    }

    /// "Music Controls" controls group: transport + volume. The fixed
    /// width is shared with the heading alignment above.
    private func musicControlsCluster(_ a: PlaybarAllocation) -> some View {
        HStack(alignment: .center, spacing: 16) {
            transportControls
            volumeControls(trackWidth: a.volumeTrackWidth)
        }
    }

    // MARK: - Artwork (FigCraft "Album Cover Empty")

    /// 52 pt at the compact minimum, 68 pt at normal/wide widths (pass 2);
    /// the placeholder fills the same square, the note symbol stays at its
    /// pass-1 size (20 pt).
    private func artworkView(side: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(M7Color.albumCoverFill)
            if let image = artworkStore.artwork {
                Image(image, scale: 1, orientation: .up,
                      label: Text("Album artwork"))
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 20))
                    .foregroundStyle(M7Color.albumCoverSymbol)
            }
            if artworkStore.isLoading && artworkStore.artwork == nil {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    // MARK: - Metadata (title / artist, plus loading & failure feedback)

    private var isFailed: Bool {
        if case .failed = viewModel.state { return true }
        return false
    }

    private var failureMessage: String? {
        if case .failed(let message) = viewModel.state { return message }
        return nil
    }

    /// The empty-state playback hint. Visible in the wide empty mode;
    /// exposed as a tooltip in the compact mode (and always as a tooltip on
    /// the empty-state titles).
    private var playbackHint: String { "Double-click a track to play." }

    /// Title/artist/empty-state copy at the allocated width. Every text is
    /// single-line (`lineLimit(1)`) with the full text in the tooltip.
    ///
    /// The EMPTY state is keyed to the ALLOCATED metadata width so its copy
    /// always fits on one line:
    ///   - metadata ≥ `idleTitleRequiredWidth` (≈110 pt): the documented
    ///     "Nothing Playing" title plus the visible hint (it may truncate
    ///     with an ellipsis; the tooltip carries the full text),
    ///   - below that (compact minimum): the short "Idle" title —
    ///     "Nothing Playing" (15 mono characters ≈ 108 pt) cannot fit one
    ///     line at the 32 pt floor — and the hint lives in the tooltip.
    /// Both modes use the SAME width allocation as the playing states
    /// (standard timestamps reserve identical widths), so the controls
    /// never move when playback starts or stops.
    private func metadata(_ a: PlaybarAllocation) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if let track = viewModel.currentTrack {
                    Text(track.displayTitle)
                        // M7: Playbar "Song" — 12 pt, Regular.
                        .font(M7Type.song)
                        .foregroundStyle(M7Color.textPrimary)
                        .lineLimit(1)
                        .help(track.displayTitle)
                } else if a.metadataWidth >= Self.idleTitleRequiredWidth {
                    Text("Nothing Playing")
                        .font(M7Type.song)
                        .foregroundStyle(M7Color.textPrimary)
                        .lineLimit(1)
                        .help(playbackHint)
                } else {
                    Text("Idle")
                        .font(M7Type.song)
                        .foregroundStyle(M7Color.textPrimary)
                        .lineLimit(1)
                        .help(playbackHint)
                }
                if case .loading = viewModel.state {
                    ProgressView()
                        .controlSize(.mini)
                        .fixedSize()
                }
            }
            secondaryLine(a)
        }
        .frame(width: a.metadataWidth, alignment: .leading)
    }

    /// Secondary line: artist name, or the failure message/notification.
    /// In the compact empty mode nothing is shown — the hint is exposed as
    /// a tooltip on the "Idle" title instead.
    @ViewBuilder
    private func secondaryLine(_ a: PlaybarAllocation) -> some View {
        if isFailed {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle")
                    .imageScale(.small)
                    .foregroundStyle(.orange)
                    .help(failureMessage ?? "Playback failed")
                Text(failureMessage ?? "Playback failed")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(failureMessage ?? "")
            }
        } else if let artist = viewModel.currentTrack?.artist {
            Text(artist)
                .font(M7Type.song)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(artist)
        } else if viewModel.currentTrack == nil,
                  a.metadataWidth >= Self.idleTitleRequiredWidth {
            Text(playbackHint)
                .font(M7Type.song)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(playbackHint)
        }
    }

    // MARK: - Transport controls (labeled 44x44 buttons)

    private var canNavigate: Bool { viewModel.currentTrack != nil }

    /// Play is possible while a track is loaded/paused, or when the queue
    /// still points at something that can be (re)started after a stop.
    /// Disabled during loading and failures.
    private var canTogglePlay: Bool {
        switch viewModel.state {
        case .playing, .paused:
            return true
        case .stopped:
            return viewModel.queue.currentIndex != nil
        case .loading, .failed:
            return false
        }
    }

    /// Second pass: wider horizontal breathing room between the transport
    /// buttons (10 → 14 pt). feat/shuffle-repeat: five groups — Last /
    /// Pause/Play / Next, then the 1 pt separator with a 14 pt visible
    /// clearance to BOTH faces (Next and Shuffle; the separator element is
    /// 25 pt wide — the Shuffle label frame's 4 pt face inset adds to the
    /// right-hand clearance, so the element's trailing slack is 10 pt),
    /// then Shuffle / Repeat. The group widths (4 × 44 + 52 + 25 with
    /// 3 × 14 gaps = 295 pt) are part of the allocation's fixed reserve
    /// and match the children exactly. The two sub-rows + zero outer
    /// spacing keep the regular inter-button gaps at exactly 14 pt; the
    /// separator replaces the Next↔Shuffle gap.
    private var transportControls: some View {
        HStack(alignment: .center, spacing: 0) {
            HStack(alignment: .center, spacing: Self.transportButtonSpacing) {
                labeledControlButton(
                    icon: "backward.fill",
                    label: "Last",
                    iconSize: 14
                ) {
                    viewModel.skipToPrevious()
                }
                .disabled(!canNavigate)
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .accessibilityLabel("Previous track")

                labeledControlButton(
                    icon: playIcon,
                    label: playLabel,
                    iconSize: 18
                ) {
                    viewModel.togglePlayPause()
                }
                .disabled(!canTogglePlay)
                .keyboardShortcut(" ", modifiers: [])
                .accessibilityLabel(playAccessibilityLabel)

                labeledControlButton(
                    icon: "forward.fill",
                    label: "Next",
                    iconSize: 14
                ) {
                    viewModel.skipToNext()
                }
                .disabled(!canNavigate)
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .accessibilityLabel("Next track")
            }

            transportModeSeparator

            HStack(alignment: .center, spacing: Self.transportButtonSpacing) {
                // feat/shuffle-repeat: session mode toggles AFTER Next. They
                // stay enabled regardless of the playback state (both modes
                // may be set before playback starts); the active state is
                // carried by the accent-colored icon + label AND the
                // VoiceOver value, never by color alone (the repeat icon
                // also switches repeat → repeat.1 for Repeat One).
                labeledControlButton(
                    icon: "shuffle",
                    label: "Shuffle",
                    iconSize: 14,
                    isActive: viewModel.shuffleEnabled,
                    labelWidth: Self.shuffleLabelWidth
                ) {
                    viewModel.toggleShuffle()
                }
                .help("Shuffle")
                .accessibilityLabel("Shuffle")
                .accessibilityValue(viewModel.shuffleEnabled ? "On" : "Off")

                labeledControlButton(
                    icon: repeatIcon,
                    label: "Repeat",
                    iconSize: 14,
                    isActive: viewModel.repeatMode != .off
                ) {
                    viewModel.cycleRepeat()
                }
                .help(repeatTooltip)
                .accessibilityLabel("Repeat")
                .accessibilityValue(repeatAccessibilityValue)
            }
        }
    }

    /// 1 pt vertical separator between the transport buttons (Next) and the
    /// mode toggles (Shuffle). Color: the SAME appearance-aware token as
    /// the track list row separators (`M7Color.rowSeparator` — 10 % of the
    /// Font & symbols base, Light Warm Graphite / Dark Mate Ivory), so the
    /// line follows a theme switch immediately. Geometry: the element is
    /// `transportModeGapWidth` (25 pt) wide and shaped like the labeled
    /// button groups (44 pt face band + 6 pt gap + one-line label row, the
    /// invisible space placeholder keeps the SAME typography height), so
    /// under the shared `.center` alignment the 44 pt line matches the
    /// button faces' height and vertical position and ends above the
    /// labels. The line is offset 14 pt from the element's leading edge:
    /// 14 pt visible clearance to Next; the element's trailing slack of
    /// 10 pt plus the 4 pt Shuffle face inset gives 14 pt to the Shuffle
    /// face. Pure decoration: no
    /// hit testing, no accessibility focus, no tooltip.
    private var transportModeSeparator: some View {
        VStack(spacing: 6) {
            Color.clear
                .frame(
                    width: Self.transportModeGapWidth,
                    height: Self.controlButtonSide
                )
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(M7Color.rowSeparator)
                        .frame(width: 1)
                        .padding(.leading, Self.transportButtonSpacing)
                }
            Text(verbatim: " ")
                .font(M7Type.playbarButtonLabel)
                .lineLimit(1)
                .frame(width: Self.transportModeGapWidth, alignment: .center)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Repeat Off and All share the `repeat` symbol; Repeat One uses
    /// `repeat.1` so all three modes stay distinguishable at a glance.
    private var repeatIcon: String {
        viewModel.repeatMode == .one ? "repeat.1" : "repeat"
    }

    private var repeatAccessibilityValue: String {
        switch viewModel.repeatMode {
        case .off: return "Off"
        case .all: return "All"
        case .one: return "One"
        }
    }

    private var repeatTooltip: String {
        "Repeat: \(repeatAccessibilityValue)"
    }

    /// One documented playbar control: a 44×44 filled icon button with its
    /// label rendered BELOW, button + label forming one vertically centered
    /// group. The icon follows native SF Symbols; Play/Pause follows the
    /// live state via `playIcon`; Shuffle/Repeat (feat/shuffle-repeat)
    /// switch icon AND label to the Burnt Vermilion accent while active.
    /// The label frame is pinned on ONE line; its width defaults to the
    /// 44 pt button face ("Shuffle" needs `shuffleLabelWidth` — the mono
    /// label would truncate at 44) and a wider frame stays CENTERED under
    /// the button face, so all groups share one height and the buttons
    /// stay vertically aligned.
    private func labeledControlButton(
        icon: String,
        label: String,
        iconSize: CGFloat,
        isActive: Bool = false,
        labelWidth: CGFloat = Self.controlButtonSide,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 6) {
            Button(action: action) {
                Image(systemName: icon)
                    .font(.system(size: iconSize, weight: .semibold))
                    .frame(
                        width: Self.controlButtonSide,
                        height: Self.controlButtonSide
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(M7Color.controlButtonFill)
                    )
                    .foregroundStyle(
                        isActive ? M7Color.accent : M7Color.controlButtonSymbol
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text(label)
                .font(M7Type.playbarButtonLabel)
                .foregroundStyle(
                    isActive ? M7Color.accent : M7Color.textPrimary
                )
                .lineLimit(1)
                .frame(width: labelWidth, alignment: .center)
        }
    }

    private var playIcon: String {
        viewModel.state == .playing ? "pause.fill" : "play.fill"
    }

    /// Button label under the Play/Pause control follows the live state.
    /// "Pause" (5 mono characters = 36 pt) still fits the pinned 44 pt
    /// label width.
    private var playLabel: String {
        viewModel.state == .playing ? "Pause" : "Play"
    }

    private var playAccessibilityLabel: String {
        viewModel.state == .playing ? "Pause" : "Play"
    }

    // MARK: - Time + seek slider

    private var canSeek: Bool {
        viewModel.duration != nil
            && (viewModel.state == .playing || viewModel.state == .paused)
    }

    private var seekSpan: Double {
        max(0.001, viewModel.duration ?? 0)
    }

    /// While scrubbing the slider shows the dragged value; periodic playback
    /// updates are suppressed until the drag ends, then a single seek fires.
    private var seekSliderBinding: Binding<Double> {
        Binding(
            get: {
                scrub.isActive
                    ? scrub.position
                    : min(max(viewModel.elapsed, 0), seekSpan)
            },
            set: { scrub.isActive = true; scrub.position = $0 }
        )
    }

    /// Elapsed | seek | duration with ALLOCATED fixed widths. The time
    /// labels are pinned to their reserved widths (leading for elapsed,
    /// trailing for duration), so the empty state ("0:00" / "—") and any
    /// m:ss / mm:ss playback state occupy exactly the same geometry — the
    /// controls never move when playback starts. The seek track fills the
    /// remaining width up to the deliberate gap before Music Controls.
    private func seekCluster(_ a: PlaybarAllocation) -> some View {
        HStack(spacing: 6) {
            Text(viewModel.elapsedText)
                .font(M7Type.song)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: a.elapsedWidth, alignment: .leading)
            Slider(
                value: seekSliderBinding,
                in: 0 ... seekSpan,
                onEditingChanged: { editing in
                    if editing {
                        scrub.isActive = true
                    } else {
                        viewModel.seek(to: scrub.position)
                        scrub.isActive = false
                    }
                }
            )
            .disabled(!canSeek)
            // M7 iteration 3: Burnt Vermilion applied LOCALLY to the active
            // seek track (no global tint — sidebar menus stay neutral).
            .tint(M7Color.accent)
            .frame(width: a.seekTrackWidth)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(viewModel.elapsedText) of \(viewModel.durationText)")
            Text(viewModel.durationText)
                .font(M7Type.song)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: a.durationWidth, alignment: .trailing)
        }
    }

    // MARK: - Volume

    /// Speaker icon + volume slider at the allocated track width (target
    /// 150 pt, equal split with the seek track at the window minimum). The
    /// icon keeps its fixed 16 pt width so the cluster width (shared with
    /// the heading alignment) stays exact.
    private func volumeControls(trackWidth: CGFloat) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.wave.2.fill")
                .frame(width: 16)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { viewModel.volume },
                    set: { viewModel.setVolume($0) }
                ),
                in: 0 ... 1
            )
            .frame(width: trackWidth)
            // M7 iteration 3: Burnt Vermilion applied LOCALLY to the volume
            // track (no global tint — sidebar menus stay neutral).
            .tint(M7Color.accent)
            .accessibilityLabel("Volume")
        }
    }
}

/// Reports the width OFFERED by the parent to the whole playbar row
/// (headings + card). Measured at the OUTER container — the previous card
/// self-measurement read the card's own content-sized result (the card
/// HStack has no flexible child any more) and froze the layout at the
/// fallback width. Read-only measurement — it never affects layout.
private struct OfferedWidthKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = value ?? nextValue()
    }
}

/// Interaction state of the seek slider (drag position), wrapped in a tiny
/// observable object so it does not fight the periodic playback updates.
/// Carried over unchanged from the M4 Now Playing implementation.
@MainActor
final class ScrubState: ObservableObject {
    @Published var isActive = false
    @Published var position: Double = 0
}
