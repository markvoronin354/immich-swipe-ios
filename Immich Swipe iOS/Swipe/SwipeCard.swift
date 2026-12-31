import AVFoundation
import SwiftUI

/// One photo card, laid out like the Android app: action buttons in the corners the user chose.
/// Deciding is done by swiping, by the bottom bar, or by tapping the edges.
struct SwipeCard: View {
    let asset: Asset
    let imageRequest: URLRequest
    var rotation = 0
    /// Changing it reloads the image, once an applied rotation has changed it on the server.
    var imageRevision = 0
    /// The original image, drawn over the preview once it has loaded.
    var fullResolutionRequest: URLRequest?
    /// The player whose video should be drawn over the preview, when this card is the playing video.
    var player: AVPlayer?
    /// The pending gesture outcome, for the stamp. Nil when not dragging past a threshold.
    var intent: SwipeIntent?
    /// 0…1, how far the drag is towards committing, for the stamp's opacity.
    var intentStrength: Double = 0
    /// The buttons drawn over this card, so the stamp can stay clear of them.
    var buttonLayout: CardButtonLayout?
    /// Nil for the card waiting behind, which shows no controls.
    var actions: SwipeCardActions?
    /// Which of the controls are away, by a long press or until a tap; still laid out, so nothing else moves.
    var controlsVisibility = CardControlsVisibility()
    /// Pinch zoom of the media (1 = fitted) and how far it has been dragged while zoomed.
    var zoom: CGFloat = 1
    var pan: CGSize = .zero
    /// Reports whether the original is still downloading.
    var isLoadingOriginal: Binding<Bool>?
    /// Plays the photo if it's a GIF. Only the top card does, so two aren't decoded at once.
    var animates = false

    /// The card's corners, and those of the photo or video on it, which may not reach the card's own.
    fileprivate static let cornerRadius: CGFloat = 28

    /// How far the size pill reaches down from the card's top edge, so the swipe badges can stay clear of it.
    @State private var sizePillBottom: CGFloat = 0

    var body: some View {
        ZStack {
            CardMedia(preview: imageRequest, original: fullResolutionRequest, player: player, rotation: rotation, isLoadingOriginal: isLoadingOriginal, animates: animates, revision: imageRevision)
                .scaleEffect(zoom)
                .offset(pan)

            if let actions {
                // An overlay on the card's own size, so a long row of corner buttons can't widen the card.
                Color.clear.overlay {
                    CardControls(asset: asset, actions: actions, visibility: controlsVisibility)
                }
            }

            if let intent {
                let insets = IntentStamp.cardInsets(for: intent, layout: buttonLayout, isVideo: asset.type == .video)
                // Each badge keeps its usual spot unless the size pill reaches it: then 12 pt past the pill.
                let clearOfSizePill = sizePillBottom > 0 && !controlsVisibility.pillsHidden ? sizePillBottom + 12 : 0
                IntentStamp(action: intent.action, isCommitted: intentStrength >= 1)
                    // Android: up to 90% opaque.
                    .opacity(intentStrength * 0.9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: intent.stampAlignment)
                    .padding(.top, max(insets.top, clearOfSizePill))
                    .padding(.horizontal, insets.side)
                    .allowsHitTesting(false)
            }
        }
        .onPreferenceChange(SizePillBottomKey.self) { sizePillBottom = $0 }
        // The bars around a fitted asset. Android fills them with the card's container colour, a light grey in
        // light mode (surfaceContainerHighest); dark mode stays black.
        .background(Self.barColor)
        .clipShape(.rect(cornerRadius: Self.cornerRadius))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
    }

    /// Made outside the main actor on purpose: SwiftUI resolves dynamic colours on its render thread, and a
    /// provider closure formed in `body` would be main-actor isolated and trap when called there.
    private nonisolated static let barColor = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .black : .systemGray5
    })
}

/// Where the size pill ends, measured from the card's top edge. Nothing is reported while there's no pill.
private struct SizePillBottomKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// What the on-card buttons do, and where they sit. Supplied by the deck screen.
struct SwipeCardActions {
    var layout: CardButtonLayout
    var rotate: () -> Void
    var openInImmich: () -> Void
    /// Opens the other of app / web, on a long press of the Immich button.
    var openInImmichElsewhere: () -> Void
    var fullscreen: () -> Void
    var isMuted: Bool
    var toggleMute: () -> Void
    var isDownloading: Bool
    var download: () -> Void
    var shareItem: ShareableAsset
    var isFullResolution: Bool
    /// The original is on its way; the button shows a spinner until it arrives.
    var isLoadingFullResolution = false
    var toggleFullResolution: () -> Void
    /// Full resolution stays on for the next photos too, so the button shows a lock.
    var isFullResolutionLocked = false
    var toggleFullResolutionLock: () -> Void = {}
    /// The file size, set only while the deck is sorted by size.
    var sizeText: String?
    /// The deck's player, set only while it is playing this card's video.
    var video: DeckVideoPlayer?
    /// Opens the details panel, or shuts it if it's open. Set by the card stack, which owns the panel.
    var toggleDetails: () -> Void = {}
    /// Set only on the top card, which is the only one with a LIVE pill.
    var showsLivePill = false
    var toggleLivePhoto: () -> Void = {}
    /// Opens the people editor for the photo (Android's `onEditPeople`).
    var editPeople: () -> Void = {}
}

/// The preview, the original over it when asked for, and the playing video over both, all turned in
/// 90° steps and sized so they still fit the card when sideways.
private struct CardMedia: View {
    let preview: URLRequest
    let original: URLRequest?
    let player: AVPlayer?
    let rotation: Int
    var isLoadingOriginal: Binding<Bool>?
    var animates = false
    var revision = 0
    /// The angle drawn. `rotation` wraps from 270° back to 0°, which would spin the photo backwards, so
    /// this keeps counting up and only ever turns clockwise.
    @State private var turned: Double?

    var body: some View {
        GeometryReader { geometry in
            let sideways = rotation % 180 != 0
            ZStack {
                RemoteImage(request: preview, animates: animates, revision: revision, cornerRadius: SwipeCard.cornerRadius)
                if let original {
                    RemoteImage(request: original, maxPixelSize: 4096, isOverlay: true, isLoading: isLoadingOriginal, cornerRadius: SwipeCard.cornerRadius)
                }
                if let player {
                    PlayerSurface(player: player, cornerRadius: SwipeCard.cornerRadius)
                }
            }
            .frame(
                width: sideways ? geometry.size.height : geometry.size.width,
                height: sideways ? geometry.size.width : geometry.size.height
            )
            .rotationEffect(.degrees(turned ?? Double(rotation)))
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(.snappy, value: rotation)
            // `turned` follows `rotation` a render later, so it needs its own animation.
            .animation(.snappy, value: turned)
            .onChange(of: rotation) { old, new in
                turned = (turned ?? Double(old)) + Double((new - old + 360) % 360)
            }
        }
    }
}

/// The corner buttons. Drawn beside the card rather than inside it when the card carries tap and drag
/// gestures, because those gestures would otherwise take the touches meant for the buttons.
struct CardControls: View {
    let asset: Asset
    let actions: SwipeCardActions
    var visibility = CardControlsVisibility()

    @State private var topLeftSize: CGSize = .zero
    @State private var topRightSize: CGSize = .zero
    @State private var sizeWidth: CGFloat = 0
    @State private var sizeHeight: CGFloat = 0
    @State private var bottomLeftSize: CGSize = .zero
    @State private var bottomRightSize: CGSize = .zero
    @State private var infoSize: CGSize = .zero

    var body: some View {
        // The card's size, from the space it offers: the controls' own size grows with a row too long to fit,
        // so measuring that would never shrink the buttons.
        GeometryReader { proxy in
            controls(in: proxy.size)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        // The card's own corners, so what slides away goes past its edge rather than over what is beside it.
        .clipShape(.rect(cornerRadius: 28))
    }

    private func controls(in cardSize: CGSize) -> some View {
        // Smaller and closer together when a corner's stack wouldn't otherwise fit the card.
        let metrics = actions.layout.metrics(fitting: CGSize(width: cardSize.width - 16, height: cardSize.height - 16), isVideo: asset.type == .video)
        let cardWidth = cardSize.width
        // A gap only between two corners that both have buttons, as `metrics(fitting:)` counts it. Stack spacing
        // would also add one beside an empty corner, pushing a full row past the card's inset.
        let isVideo = asset.type == .video
        func gap(_ first: IconPosition, _ second: IconPosition) -> CGFloat {
            [first, second].allSatisfy { !actions.layout.buttons(in: $0, isVideo: isVideo).isEmpty } ? metrics.spacing : 0
        }
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                CornerButtons(corner: .topLeft, asset: asset, actions: actions, spacing: metrics.spacing)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { topLeftSize = $0 }
                    .modifier(SlidesAway(isAway: visibility.buttonsHidden, offset: ControlsMotion.pastCorner(size: topLeftSize, corner: .topLeft, inset: 8)))
                Spacer(minLength: gap(.topLeft, .topRight))
                CornerButtons(corner: .topRight, asset: asset, actions: actions, spacing: metrics.spacing)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { topRightSize = $0 }
                    .modifier(SlidesAway(isAway: visibility.buttonsHidden, offset: ControlsMotion.pastCorner(size: topRightSize, corner: .topRight, inset: 8)))
            }

            // The taller of the two side columns decides how close the rows may come.
            Spacer(minLength: max(gap(.topLeft, .bottomLeft), gap(.topRight, .bottomRight)))

            HStack(alignment: .bottom, spacing: 0) {
                CornerButtons(corner: .bottomLeft, asset: asset, actions: actions, spacing: metrics.spacing)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { bottomLeftSize = $0 }
                    .modifier(SlidesAway(isAway: visibility.buttonsHidden, offset: ControlsMotion.pastCorner(size: bottomLeftSize, corner: .bottomLeft, inset: 8)))
                Spacer(minLength: gap(.bottomLeft, .bottomRight))
                CornerButtons(corner: .bottomRight, asset: asset, actions: actions, spacing: metrics.spacing)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { bottomRightSize = $0 }
                    .modifier(SlidesAway(isAway: visibility.buttonsHidden, offset: ControlsMotion.pastCorner(size: bottomRightSize, corner: .bottomRight, inset: 8)))
            }
        }
        .environment(\.cardButtonSize, metrics.size)
        // 8 pt, the same inset as the centred pills, so the buttons' outer edges line up with them.
        .padding(8)
        // The size while sorting by size, top centre for photos and videos alike, as on Android.
        .overlay(alignment: .top) {
            if let sizeText = actions.sizeText {
                let clearance = clearance(of: sizeWidth, cardWidth: cardWidth, from: (.topLeft, topLeftSize), (.topRight, topRightSize))
                Text(sizeText)
                    .modifier(CardPillText())
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { sizeWidth = $0.width; sizeHeight = $0.height }
                    .modifier(SlidesAway(isAway: visibility.pillsHidden, offset: ControlsMotion.pastEdge(height: sizeHeight, atTop: true)))
                    .padding(.top, clearance)
                    .animation(.snappy, value: clearance)
                    .preference(key: SizePillBottomKey.self, value: clearance + sizeHeight)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if asset.type == .video, let video = actions.video, video.duration > 0 {
                let clearance = clearance(of: infoSize.width, cardWidth: cardWidth, from: (.bottomLeft, bottomLeftSize), (.bottomRight, bottomRightSize))
                TimePill(video: video)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { infoSize = $0 }
                    .modifier(SlidesAway(isAway: visibility.pillsHidden, offset: ControlsMotion.pastEdge(height: infoSize.height, atTop: false)))
                    .padding(.bottom, clearance)
                    .animation(.snappy, value: clearance)
            } else if asset.isLivePhoto, actions.showsLivePill {
                let clearance = clearance(of: infoSize.width, cardWidth: cardWidth, from: (.bottomLeft, bottomLeftSize), (.bottomRight, bottomRightSize))
                LivePill(action: actions.toggleLivePhoto)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { infoSize = $0 }
                    .modifier(SlidesAway(isAway: visibility.pillsHidden, offset: ControlsMotion.pastEdge(height: infoSize.height, atTop: false)))
                    .padding(.bottom, clearance)
                    .animation(.snappy, value: clearance)
            }
        }
        .overlay {
            // While the video is paused from its time pill, as on Android.
            if let video = actions.video, !video.isPlaying {
                Image(systemName: "pause.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 64, height: 64)
                    .modifier(CardPillBackground())
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    // Goes with the pills on a long press.
                    .opacity(visibility.pillsHidden ? 0 : 1)
                    .animation(.easeInOut(duration: 0.3), value: visibility.pillsHidden)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.8)),
                        removal: .opacity.combined(with: .scale(scale: 1.2))
                    ))
            }
        }
        .animation(.snappy, value: actions.video?.isPlaying)
    }

    /// How far a centred pill sits from the card's top or bottom edge: 8 pt, as on Android, or, when it
    /// would overlap a corner's buttons on that edge, past them with a gap of 8 pt (`clearOfCornerButtons`).
    /// Buttons that have hidden by themselves leave the pill their place.
    private func clearance(of pillWidth: CGFloat, cardWidth: CGFloat, from first: (IconPosition, CGSize), _ second: (IconPosition, CGSize)) -> CGFloat {
        if visibility.pillsTakeButtonsRoom { return 8 }
        let isVideo = asset.type == .video
        // A corner that has lost its buttons may keep its last measured size, so empty corners count as zero.
        let sizes = [first, second].map { actions.layout.buttons(in: $0.0, isVideo: isVideo).isEmpty ? .zero : $0.1 }
        let corner = sizes.map(\.width).max() ?? 0
        let room = (cardWidth - pillWidth) / 2 - 8
        guard corner > 0, corner > room else { return 8 }
        return 8 + (sizes.map(\.height).max() ?? 0) + 8
    }
}

/// Slides a control past the card's edge by `offset` as it fades, and back the same way (Android's
/// `controlsSlideOut`). With Reduce Motion on it only fades. It stays laid out, so nothing else moves.
private struct SlidesAway: ViewModifier {
    let isAway: Bool
    let offset: CGSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .offset(isAway && !reduceMotion ? offset : .zero)
            .opacity(isAway ? 0 : 1)
            .allowsHitTesting(!isAway)
            .accessibilityHidden(isAway)
            .animation(reduceMotion ? .easeInOut(duration: 0.3) : .smooth(duration: 0.45), value: isAway)
    }
}

/// The "LIVE" pill on a live photo, on the card and in the fullscreen viewer. A tap plays the motion clip, or
/// stops it while it plays. As tall as the video time pill and wider than the size pill, so it is easy to hit.
struct LivePill: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: "LIVE")
                .font(.subheadline.bold())
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .frame(minWidth: 72, minHeight: 32)
                .modifier(CardPillBackground())
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

/// Play/pause and "0:12 / 1:30" (`PlayPauseTimePill`). Tapping it is the only way to pause the card's
/// video, as on Android. Shown once the player knows the length, so only on the top card.
private struct TimePill: View {
    let video: DeckVideoPlayer

    var body: some View {
        Button(action: video.togglePlayPause) {
            HStack(spacing: 8) {
                Image(systemName: video.isPlaying ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                Text("\(Self.mediaTime(video.currentTime)) / \(Self.mediaTime(video.duration))")
                    .monospacedDigit()
            }
            .font(.subheadline.bold())
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .padding(.vertical, 4)
            .frame(minHeight: 32)
            .modifier(CardPillBackground())
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(video.isPlaying ? "Pause" : "Play")
        .accessibilityValue(Text("\(Self.mediaTime(video.currentTime)) of \(Self.mediaTime(video.duration))"))
    }

    /// "1:05", or "1:02:05" past an hour, as on Android (`formatMediaTime`).
    static func mediaTime(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0))
        let (hours, minutes, secs) = (total / 3600, (total / 60) % 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}

private struct CardPillText: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.caption.bold())
            .monospacedDigit()
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .modifier(CardPillBackground())
    }
}

/// The card buttons' blurred material rather than Liquid Glass, which swells while the card moves.
private struct CardPillBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .foregroundStyle(.white)
            .background(.black.opacity(0.35), in: .capsule)
            .background(.ultraThinMaterial, in: .capsule)
            .overlay { Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 0.5) }
    }
}

/// The pill behind a corner's connected buttons, in the same material as the single buttons.
private struct MergedPill: ViewModifier {
    let isMerged: Bool
    let buttonCount: Int
    let isHorizontal: Bool

    @Environment(\.cardButtonSize) private var buttonSize

    func body(content: Content) -> some View {
        if isMerged {
            content
                .background(.black.opacity(0.35), in: .capsule)
                .background(.ultraThinMaterial, in: .capsule)
                .overlay { Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 0.5) }
                // A hairline at each seam, inset from the pill's edges as on Android. It takes no layout room.
                .overlay {
                    Canvas { context, size in
                        let inset = buttonSize / 4
                        var seams = Path()
                        for index in 1..<buttonCount {
                            let at = buttonSize * CGFloat(index)
                            seams.move(to: isHorizontal ? CGPoint(x: at, y: inset) : CGPoint(x: inset, y: at))
                            seams.addLine(to: isHorizontal ? CGPoint(x: at, y: size.height - inset) : CGPoint(x: size.width - inset, y: at))
                        }
                        context.stroke(seams, with: .color(.white.opacity(0.2)), lineWidth: 1)
                    }
                    .allowsHitTesting(false)
                }
        } else {
            content
        }
    }
}

/// The buttons assigned to one corner, stacked the way the user chose.
private struct CornerButtons: View {
    let corner: IconPosition
    let asset: Asset
    let actions: SwipeCardActions
    var spacing = CardButtonLayout.fullMetrics.spacing

    var body: some View {
        let buttons = actions.layout.buttons(in: corner, isVideo: asset.type == .video)
        if !buttons.isEmpty {
            // Connected buttons sharing a corner touch and sit in one pill; a lone button looks the same either way.
            let merged = buttons.count > 1 && actions.layout.style == .connected
            let gap = actions.layout.style == .separate ? spacing : 0
            let stack = actions.layout.orientation == .vertical
                ? AnyLayout(VStackLayout(alignment: corner.isLeading ? .leading : .trailing, spacing: gap))
                : AnyLayout(HStackLayout(alignment: corner.isTop ? .top : .bottom, spacing: gap))
            stack {
                ForEach(buttons, id: \.self) { button in
                    view(for: button)
                }
            }
            .environment(\.cardButtonMerged, merged)
            .modifier(MergedPill(isMerged: merged, buttonCount: buttons.count, isHorizontal: actions.layout.orientation == .horizontal))
        }
    }

    @ViewBuilder
    private func view(for button: CardButton) -> some View {
        switch button {
        case .fullscreen:
            CardIconButton(title: "Full Screen", systemImage: "arrow.up.left.and.arrow.down.right", action: actions.fullscreen)
        case .info:
            CardIconButton(title: "Details", systemImage: CardButton.info.symbol, action: actions.toggleDetails)
        case .rotate:
            CardIconButton(title: "Rotate", systemImage: "arrow.clockwise", action: actions.rotate)
        case .immich:
            // Not a Button: a Button only fires on release, and holding should open the other mode once the press
            // is long enough. A completed long press cancels the tap, so only one of the two runs.
            CardIconLabel(title: "Open in Immich", systemImage: "arrow.up.forward.square")
                .contentShape(.circle)
                .onTapGesture(perform: actions.openInImmich)
                .onLongPressGesture(minimumDuration: 0.4, perform: actions.openInImmichElsewhere)
                .accessibilityAddTraits(.isButton)
        case .mute:
            CardIconButton(
                title: actions.isMuted ? "Unmute" : "Mute",
                systemImage: actions.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                action: actions.toggleMute
            )
        case .download:
            if actions.isDownloading {
                CardIconLabel(title: "Downloading", isBusy: true)
            } else {
                CardIconButton(title: "Download", systemImage: "arrow.down.to.line", action: actions.download)
            }
        case .share:
            ShareLink(item: actions.shareItem, preview: SharePreview(actions.shareItem.fileName)) {
                CardIconLabel(title: "Share", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.plain)
        case .fullResolution:
            // Not a Button, for the same reason as the Immich one: holding it locks full resolution on.
            CardIconLabel(
                title: "Full-res",
                systemImage: CardGlyph.hd,
                isActive: actions.isFullResolution,
                isBusy: actions.isLoadingFullResolution,
                isLocked: actions.isFullResolutionLocked
            )
            .contentShape(.circle)
            .modifier(FullResolutionPress(
                isOn: actions.isFullResolution,
                isLocked: actions.isFullResolutionLocked,
                toggle: actions.toggleFullResolution,
                toggleLock: actions.toggleFullResolutionLock
            ))
        case .people:
            CardIconButton(title: "People", systemImage: CardButton.people.symbol, action: actions.editPeople)
        }
    }
}

/// A tap turns full resolution on or off, and holding locks it on, or turns it off when it already stays on.
/// Shared by the card's button and the full-screen viewer's.
struct FullResolutionPress: ViewModifier {
    let isOn: Bool
    let isLocked: Bool
    let toggle: () -> Void
    let toggleLock: () -> Void

    @State private var holds = 0

    func body(content: Content) -> some View {
        content
            .onTapGesture(perform: toggle)
            .onLongPressGesture(minimumDuration: 0.4) {
                holds += 1
                toggleLock()
            }
            .sensoryFeedback(.impact, trigger: holds)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            .accessibilityValue(isLocked ? Text("Stays on", comment: "VoiceOver value of the Full-res button while full resolution stays on for the next photos too.") : Text(verbatim: ""))
            .accessibilityAction(.default, toggle)
            .accessibilityAction(named: isLocked
                ? Text("Turn Off Full Resolution", comment: "VoiceOver action of the Full-res button, while full resolution stays on for the next photos too.")
                : Text("Keep Full Resolution On", comment: "VoiceOver action of the Full-res button: shows the next photos in full resolution too."), toggleLock)
    }
}

/// A button's icon: an SF Symbol, or a drawn "HD" badge, which SF Symbols doesn't have.
struct CardGlyph: View {
    static let hd = "hd"

    let name: String
    /// Draws the "HD" badge solid with the letters cut out, for an on state.
    var isFilled = false
    /// Puts a lock in the "HD" badge's corner, for when it stays on.
    var isLocked = false

    var body: some View {
        if name == Self.hd {
            let badge = Text("HD")
                .font(.system(.caption2, design: .rounded, weight: .heavy))
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
            Group {
                if isFilled {
                    badge
                        .blendMode(.destinationOut)
                        .background { RoundedRectangle(cornerRadius: 5) }
                        .compositingGroup()
                } else {
                    badge.overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(lineWidth: 1.75) }
                }
            }
            // The lock hangs out of the corner, with a clear edge cut around it whatever is behind the button.
            .overlay(alignment: .bottomTrailing) {
                Circle()
                    .frame(width: 14, height: 14)
                    .scaleEffect(isLocked ? 1 : 0)
                    .offset(x: 7, y: 7)
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 14, height: 14)
                    .scaleEffect(isLocked ? 1 : 0)
                    .offset(x: 7, y: 7)
            }
            .animation(.snappy, value: isLocked)
        } else {
            Image(systemName: name)
        }
    }
}

extension EnvironmentValues {
    /// The side of the card's round buttons, smaller when a corner's stack wouldn't otherwise fit.
    @Entry var cardButtonSize = CardButtonLayout.fullMetrics.size
    /// True for a button inside a connected pill: the pill draws the background, so the button doesn't.
    @Entry var cardButtonMerged = false
}

/// The look shared by every round button on the card.
private struct CardIconLabel: View {
    let title: LocalizedStringKey
    var systemImage = ""
    var isActive = false
    var isBusy = false
    var isLocked = false

    @Environment(\.cardButtonSize) private var size
    @Environment(\.cardButtonMerged) private var merged
    /// The `title3` the symbols are drawn in.
    @ScaledMetric(relativeTo: .title3) private var glyphSize: CGFloat = 20

    var body: some View {
        // The icon grows and shrinks with the circle. Symbols get a font of that size, which draws them sharp at
        // any size; the HD badge and the spinner, with their own sizes, are scaled instead.
        let scale = size / CardButtonLayout.fullMetrics.size
        let isScaled = isBusy || systemImage == CardGlyph.hd
        Group {
            if isBusy {
                ProgressView().tint(.white)
            } else {
                Label { Text(title) } icon: { CardGlyph(name: systemImage, isLocked: isLocked) }
                    .labelStyle(.iconOnly)
                    .font(.system(size: glyphSize * (isScaled ? 1 : scale), weight: .semibold))
                    // The arrowhead pokes above the arc, so centring the symbol leaves the arc low in the circle.
                    .offset(y: systemImage == "arrow.clockwise" ? -2 * scale : 0)
            }
        }
        .scaleEffect(isScaled ? scale : 1)
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        // A blurred material, not Liquid Glass: glass reacts to the card's movement and swelled up while the
        // card was dragged or flew off. A material stays the same size whatever the card does.
        .background(isActive ? Color.accentColor.opacity(0.6) : (merged ? .clear : .black.opacity(0.35)), in: .circle)
        .background(merged ? AnyShapeStyle(.clear) : AnyShapeStyle(.ultraThinMaterial), in: .circle)
        .overlay { if !merged { Circle().strokeBorder(.white.opacity(0.2), lineWidth: 0.5) } }
        .accessibilityLabel(Text(title))
    }
}

/// The top of a pretend photo with two of the card's buttons at `size`, for the size setting. A fixed height,
/// for the largest size, keeps the slider under it still.
struct CardButtonSample: View {
    let size: CGFloat

    var body: some View {
        HStack(alignment: .top) {
            CardIconLabel(title: "Rotate", systemImage: "arrow.clockwise")
            Spacer()
            CardIconLabel(title: "Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
        }
        .environment(\.cardButtonSize, size)
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 88, maxHeight: 88, alignment: .top)
        .background(LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
        .environment(\.colorScheme, .dark)
        .accessibilityHidden(true)
    }
}

private struct CardIconButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var isActive = false
    var isBusy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            CardIconLabel(title: title, systemImage: systemImage, isActive: isActive, isBusy: isBusy)
        }
        .buttonStyle(.plain)
    }
}

/// What releasing the drag would do right now: the action, and the edge the card is heading for.
nonisolated struct SwipeIntent: Equatable {
    let action: SwipeAction
    let edge: Edge

    /// Opposite the way the card is going, as on Android: a swipe right shows its badge top-left, a swipe left
    /// top-right, and a swipe up or down top centre.
    var stampAlignment: Alignment {
        switch edge {
        case .trailing: .topLeading
        case .leading: .topTrailing
        case .top, .bottom: .top
        }
    }
}

/// One haptic for an action taken with a button, a key, a tap or a flick too short to reach the stamp (Android's
/// `act`). A longer drag has its own, played by the stamp as it crosses the threshold, so letting go plays nothing more.
struct ActionFeedback: Equatable {
    private(set) var action: SwipeAction?
    private var serial = 0

    mutating func signal(_ action: SwipeAction) {
        self.action = action
        serial += 1
    }
}

extension SwipeAction {
    /// Tells the actions apart by feel, as on Android (`hapticType`): a heavy bump for delete, a click for undo and
    /// a light tick for the rest.
    var feedback: SensoryFeedback {
        switch self {
        case .delete: .impact(weight: .heavy)
        case .undo: .impact(flexibility: .rigid)
        case .keep, .archive, .lock, .favorite, .details, .album, .rating: .selection
        }
    }
}

/// The action's word shown while dragging, after Android's `IndicatorBadge`: the bare word in heavy rounded
/// type and the action's colour, with no container. It springs in from 60% and pops to 112%, with the action's
/// haptic, once the drag is far enough to commit.
struct IntentStamp: View {
    let action: SwipeAction
    /// True once letting go would carry out the action.
    var isCommitted = false

    @State private var hasAppeared = false

    var body: some View {
        Text(title)
            .font(.system(.largeTitle, design: .rounded, weight: .black))
            .foregroundStyle(color)
            // A soft light halo and drop shadow keep the word legible on any photo.
            .shadow(color: .white.opacity(0.5), radius: 2)
            .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            .scaleEffect(hasAppeared ? (isCommitted ? 1.12 : 1) : 0.6)
            .animation(.spring(duration: 0.35, bounce: 0.4), value: hasAppeared)
            .animation(.spring(duration: 0.35, bounce: 0.4), value: isCommitted)
            .sensoryFeedback(action.feedback, trigger: isCommitted) { _, committed in committed }
            .onAppear { hasAppeared = true }
            .accessibilityHidden(true)
    }

    /// Android's `indicatorLabelRes`. Details opens a panel, so it is never shown as a badge.
    private var title: LocalizedStringKey {
        switch action {
        case .keep: "KEEP"
        case .delete: "DELETE"
        case .archive: "ARCHIVE"
        case .lock: "LOCK"
        case .favorite: "FAVORITE"
        case .undo: "UNDO"
        case .details: "Details"
        case .album: "ALBUM"
        case .rating: "RATING"
        }
    }

    /// Android's `indicatorColor()`, with system colours for its theme colours: blue for primary, purple
    /// for the tertiary it gives Lock and Rating, teal for the secondary it gives Album.
    private var color: Color {
        switch action {
        case .keep: .green
        case .delete, .favorite: .red
        case .archive, .undo, .details: .blue
        case .lock, .rating: .purple
        case .album: .teal
        }
    }

    /// Where the badge sits on the card: Android's 60 pt from the top and the side, moved clear of the
    /// card buttons it would land on. A row of buttons along the top can reach across the card from either
    /// corner, so any top row pushes every badge down. A column stays at its own side, so it only pushes in
    /// the badge that shares its corner: a swipe right's top-left, a swipe left's top-right. A swipe down's
    /// and a swipe up's sit in the middle, which a column never reaches.
    nonisolated static func cardInsets(for intent: SwipeIntent, layout: CardButtonLayout?, isVideo: Bool) -> (top: CGFloat, side: CGFloat) {
        let android: CGFloat = 60
        guard let layout else { return (android, android) }
        // A corner's buttons are circles of the chosen size (48 pt normally), 16 pt from the edge; the badge keeps
        // 12 pt from them. A corner too crowded for that size shrinks its buttons, which only leaves more room.
        let clear: CGFloat = 16 + layout.chosenMetrics.size + 12
        func hasButtons(_ corner: IconPosition) -> Bool { !layout.buttons(in: corner, isVideo: isVideo).isEmpty }

        if layout.orientation == .horizontal {
            return hasButtons(.topLeft) || hasButtons(.topRight) ? (clear, android) : (android, android)
        }
        let ownCorner: IconPosition? = switch intent.edge {
        case .trailing: .topLeft
        case .leading: .topRight
        case .top, .bottom: nil
        }
        guard let ownCorner, hasButtons(ownCorner) else { return (android, android) }
        return (android, clear)
    }
}

/// The "Image details" panel that slides up from the bottom of the card, as on Android (`MetadataPanel.kt`).
/// A frosted sheet rather than Android's tinted blur, so it reads like an iOS info panel.
struct MetadataPanel: View {
    let asset: Asset
    /// Nil while loading.
    let albumNames: [String]?
    /// Off in Orphans, where no photo is in an album, so the row has nothing to list.
    var showsAlbums = true
    /// Sets the star rating. With it the rating row is always there and its stars can be tapped; without it
    /// the row only shows a rating the photo already has.
    var onRate: ((Int) -> Void)?
    /// Opens the people editor. Without it there's no People row.
    var onEditPeople: (() -> Void)?
    let onClose: () -> Void
    /// Sends the new description to the server; throws when it couldn't be saved.
    let saveDescription: (String) async throws -> Void
    /// Whether the rows are scrolled to their top and to their bottom; both when they all fit.
    var onScrollEdges: ((_ atTop: Bool, _ atBottom: Bool) -> Void)?

    @State private var isEditingDescription = false

    private struct ScrollEdges: Equatable {
        let atTop: Bool
        let atBottom: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(.tertiary)
                .frame(width: 36, height: 5)
                .padding(.top, 8)

            HStack {
                Text(asset.type == .video ? "Video details" : "Image details")
                    .font(.headline)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(.fill.tertiary, in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.top, 10)
            .padding(.bottom, 6)

            // Scrolls once the rows are taller than the card, with the header staying put, as on Android.
            // Which edges the rows are scrolled to goes to the deck, which hands a drag to the panel only from there.
            ViewThatFits(in: .vertical) {
                rows
                    .onAppear { onScrollEdges?(true, true) }
                ScrollView { rows }
                    .onAppear { onScrollEdges?(true, false) }
                    .onScrollGeometryChange(for: ScrollEdges.self) {
                        ScrollEdges(atTop: $0.contentOffset.y <= 0.5,
                                    atBottom: $0.contentOffset.y + $0.containerSize.height >= $0.contentSize.height - 0.5)
                    } action: { _, edges in
                        onScrollEdges?(edges.atTop, edges.atBottom)
                    }
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        // All corners match the card's 28 pt corners. The deck's rounded clip doesn't round the material,
        // so its bottom corners have to be rounded here too or they poke out past the card's.
        .background(.regularMaterial, in: .rect(cornerRadius: 28))
        .sheet(isPresented: $isEditingDescription) {
            DescriptionEditor(initial: asset.exifInfo?.description ?? "", save: saveDescription)
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            DescriptionRow(description: description) { isEditingDescription = true }
            Divider().padding(.leading, 36)
            MetadataRow(title: "Date", systemImage: "calendar", value: date)
            Divider().padding(.leading, 36)
            MetadataRow(title: "Format", systemImage: "info.circle", value: format)
            Divider().padding(.leading, 36)
            MetadataRow(title: "Size", systemImage: "internaldrive", value: size)
            Divider().padding(.leading, 36)
            MetadataRow(title: "Resolution", systemImage: "aspectratio", value: resolution)
            Divider().padding(.leading, 36)
            MetadataRow(title: "Camera", systemImage: "camera", value: camera)
            // Only once the details are in, like the rows above, which say "Loading…" until then.
            if asset.exifInfo != nil, asset.starRating > 0 || onRate != nil {
                Divider().padding(.leading, 36)
                StarRatingRow(stars: asset.starRating, onRate: onRate)
            }
            if showsAlbums {
                Divider().padding(.leading, 36)
                MetadataRow(title: "Albums", systemImage: "rectangle.stack", value: albums)
            }
            if let onEditPeople {
                Divider().padding(.leading, 36)
                PeopleDetailsRow(action: onEditPeople)
            }
        }
    }

    /// Nil when there's no description, or it's only whitespace, as on Android.
    private var description: String? {
        guard let text = asset.exifInfo?.description, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    private var date: String { Self.dateText(fileCreatedAt: asset.fileCreatedAt) }

    /// As on Android: the calendar date written in `fileCreatedAt`, read as it stands rather than moved into
    /// this device's time zone, which could show the day before or after near midnight. If it can't be read,
    /// the text before the time.
    nonisolated static func dateText(fileCreatedAt: String) -> String {
        let day = String(fileCreatedAt.prefix { $0 != "T" })
        guard let date = try? Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().parse(day) else { return day }
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = .gmt
        return date.formatted(style)
    }

    /// "Image (.PNG)", or just "Image" when the file name has no extension.
    private var format: String {
        let type = switch asset.type {
        case .image: String(localized: "Image")
        case .video: String(localized: "Video")
        case .audio: String(localized: "Audio")
        case .other: String(localized: "Other")
        }
        guard let name = asset.originalFileName, let dot = name.lastIndex(of: "."), name.index(after: dot) < name.endIndex else { return type }
        return "\(type) (.\(name[name.index(after: dot)...].uppercased()))"
    }

    private var size: String {
        guard let exif = asset.exifInfo else { return String(localized: "Loading…") }
        guard let bytes = exif.fileSizeInByte else { return String(localized: "N/A") }
        return bytes.formatted(.byteCount(style: .file))
    }

    private var resolution: String {
        guard let exif = asset.exifInfo else { return String(localized: "Loading…") }
        let width = exif.exifImageWidth.map(String.init) ?? "?"
        let height = exif.exifImageHeight.map(String.init) ?? "?"
        return "\(width) × \(height)"
    }

    private var camera: String {
        guard let exif = asset.exifInfo else { return String(localized: "Loading…") }
        return Self.cameraName(make: exif.make, model: exif.model) ?? String(localized: "N/A")
    }

    /// Words companies tack onto the EXIF make, dropped from its end: "OLYMPUS IMAGING CORP." reads "OLYMPUS".
    private nonisolated static let companySuffixes: Set<String> = [
        "corporation", "corp", "co", "company", "ltd", "limited", "inc", "incorporated", "llc", "plc",
        "gmbh", "ag", "ab", "sa", "imaging", "optical", "photo", "electronics", "camera",
    ]

    /// "Apple iPhone 15 Pro". The make loses company words, and is dropped when the model already starts
    /// with one of its words, so "NIKON CORPORATION" and "NIKON D7000" read "NIKON D7000".
    nonisolated static func cameraName(make: String?, model: String?) -> String? {
        var words = (make ?? "").split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        while words.count > 1, let last = words.last,
              companySuffixes.contains(last.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            words.removeLast()
        }
        let brand = words.joined(separator: " ")
        let model = model?.trimmingCharacters(in: .whitespaces) ?? ""
        if model.isEmpty { return brand.isEmpty ? nil : brand }
        // Samsung only exposes model codes; show the marketing name and keep the code, as Android does.
        // Some phones repeat the make in the model, as in "SAMSUNG-SM-G900A".
        if brand.localizedCaseInsensitiveContains("samsung") {
            var code = Substring(model)
            if code.lowercased().hasPrefix("samsung") { code = code.dropFirst("samsung".count).drop { " -_".contains($0) } }
            if let name = SamsungModels.name(for: String(code)) { return "\(name) (\(code))" }
        }
        let modelFirstWord = model.split(separator: " ").first.map { $0.lowercased() } ?? ""
        if brand.isEmpty || words.contains(where: { $0.lowercased() == modelFirstWord }) { return model }
        return "\(brand) \(model)"
    }

    private var albums: String {
        guard let albumNames else { return String(localized: "Loading…") }
        return albumNames.isEmpty ? String(localized: "None") : albumNames.formatted(.list(type: .and, width: .narrow))
    }
}

/// The description, or a prompt to add one. It can run to several lines, so the icon stays beside the first.
private struct DescriptionRow: View {
    let description: String?
    let action: () -> Void

    var body: some View {
        // A tap gesture rather than a Button: a Button holds on to the touch, so a drag starting here
        // wouldn't move the panel until the finger lifted.
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "text.alignleft")
                .foregroundStyle(.secondary)
                .frame(width: 24)
            Text(description ?? String(localized: "Add a description"))
                .foregroundStyle(description == nil ? .secondary : .primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
        .padding(.vertical, 10)
        .contentShape(.rect)
        .onTapGesture(perform: action)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
        .accessibilityLabel("Description")
        .accessibilityValue(description ?? "")
        .accessibilityHint("Add a description")
    }
}

/// Android's description dialog: 3 to 6 lines, Save only once the trimmed text changed, and locked while
/// the request runs so it can't be saved twice or closed mid-request. A sheet rather than an alert, since
/// iOS alerts only take a single line.
private struct DescriptionEditor: View {
    let initial: String
    let save: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var isSaving = false
    @State private var failed = false
    @FocusState private var isFocused: Bool

    init(initial: String, save: @escaping (String) async throws -> Void) {
        self.initial = initial
        self.save = save
        _text = State(initialValue: initial)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !isSaving && trimmed != initial.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Add a description", text: $text, axis: .vertical)
                        .lineLimit(3...6)
                        #if os(iOS)
                        .textInputAutocapitalization(.sentences)
                        #endif
                        .focused($isFocused)
                        .disabled(isSaving)
                } footer: {
                    if failed {
                        Text("Couldn't save the description").foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Description")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save", action: submit)
                            .disabled(!canSave)
                    }
                }
            }
        }
        .presentationDetents([.medium])
        .interactiveDismissDisabled(isSaving)
        .onAppear { isFocused = true }
    }

    private func submit() {
        isSaving = true
        failed = false
        Task {
            do {
                try await save(trimmed)
                dismiss()
            } catch {
                isSaving = false
                failed = true
            }
        }
    }
}

/// The star rating in the details panel: five stars, the first `stars` of them filled. With `onRate` each is a
/// button that sets that many stars; without it the row only shows a rating.
private struct StarRatingRow: View {
    let stars: Int
    let onRate: ((Int) -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "star")
                .foregroundStyle(.secondary)
                .frame(width: 24)
            Text("Rating")
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            // The stars are written out rather than made in a ForEach. The panel's ViewThatFits can have SwiftUI run
            // a ForEach's closure on its render thread, and the closure is main-actor isolated, so that crashes.
            if let onRate {
                HStack(spacing: 0) {
                    starButton(1, onRate: onRate)
                    starButton(2, onRate: onRate)
                    starButton(3, onRate: onRate)
                    starButton(4, onRate: onRate)
                    starButton(5, onRate: onRate)
                }
            } else {
                HStack(spacing: 0) {
                    starImage(1)
                    starImage(2)
                    starImage(3)
                    starImage(4)
                    starImage(5)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(stars) of 5 stars"))
            }
        }
        .font(.subheadline)
    }

    /// A tap gesture rather than a Button, which holds on to the touch, so a drag starting here still moves
    /// the panel.
    private func starButton(_ star: Int, onRate: @escaping (Int) -> Void) -> some View {
        starImage(star)
            .onTapGesture { onRate(star) }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text("\(star) of 5 stars"))
            .accessibilityAction { onRate(star) }
    }

    /// The icons are small, so each target is wider, and as tall as the row.
    private func starImage(_ star: Int) -> some View {
        Image(systemName: star <= stars ? "star.fill" : "star")
            .foregroundStyle(.primary.opacity(star <= stars ? 1 : 0.4))
            .frame(width: 28, height: 40)
            .contentShape(.rect)
    }
}

private struct MetadataRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            Text(title)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .fontWeight(.medium)
                .multilineTextAlignment(.trailing)
                .lineLimit(3)
        }
        .font(.subheadline)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
