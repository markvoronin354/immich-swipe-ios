import CoreGraphics

/// Which of the controls on the swipe cards are hidden: the pills, and the buttons in the corners (Android's
/// `CardControlsState`). Kept by the card stack for every card, so they stay as they are on the cards that follow.
nonisolated struct CardControlsState: Equatable {
    /// How long the corner buttons stay after a tap or the last touch. iOS has no setting asking for longer, as
    /// Android's accessibility timeout does; with VoiceOver on they don't hide at all.
    static let peekDuration: Duration = .seconds(3)

    /// Set by a long press and kept after release; the next tap brings the controls back.
    private(set) var allHidden = false

    /// Whether a tap has brought up the corner buttons, where they hide by themselves.
    private(set) var isPeeking = false

    /// Open details keep the buttons from hiding.
    var isPanelOpen = false

    private(set) var isTouched = false

    /// Counted because a touch can be too short for `isHeld` to be seen changing.
    private(set) var touches = 0

    /// Whether the buttons stay for now, however long ago the tap was.
    var isHeld: Bool { isTouched || isPanelOpen }

    /// Whether the corner buttons are hidden, on cards where they hide by themselves (`autoHide`) or don't.
    func buttonsHidden(autoHide: Bool) -> Bool { allHidden || (autoHide && !isPeeking) }

    /// What one card shows.
    func visibility(autoHide: Bool) -> CardControlsVisibility {
        let buttonsHidden = buttonsHidden(autoHide: autoHide)
        return CardControlsVisibility(buttonsHidden: buttonsHidden, pillsHidden: allHidden, pillsTakeButtonsRoom: autoHide && buttonsHidden)
    }

    /// While the peeking buttons are counting down to hiding, a value that changes whenever the count should
    /// start again; nil while they aren't.
    func peekCountdown(autoHide: Bool) -> Int? {
        autoHide && isPeeking && !isHeld ? touches : nil
    }

    mutating func hideAll() {
        allHidden = true
        isPeeking = false
    }

    mutating func showAll() {
        allHidden = false
        isPeeking = true
    }

    mutating func togglePeek() {
        isPeeking.toggle()
    }

    mutating func endPeek() {
        isPeeking = false
    }

    mutating func onTouch(isDown: Bool) {
        isTouched = isDown
        if isDown { touches += 1 }
    }
}

/// What of one card's controls is away.
nonisolated struct CardControlsVisibility: Equatable {
    var buttonsHidden = false
    /// The size, video and LIVE pills, which only a long press hides.
    var pillsHidden = false
    /// Buttons that hide by themselves leave their room to the pills, which move back out of their way when
    /// they come up. Buttons hidden by a long press go with the pills, so those stay where they are.
    var pillsTakeButtonsRoom = false
}

/// Where a card's controls go when they hide (Android's `ControlsMotion`): past the card's nearest edge.
nonisolated enum ControlsMotion {
    /// For the buttons in a `corner`, of `size` together and `inset` from the card's edges: off to the side, or
    /// up or down if that is the shorter way for a row. Leading and trailing, like the corners themselves.
    static func pastCorner(size: CGSize, corner: IconPosition, inset: CGFloat) -> CGSize {
        if size.width > size.height {
            let away = size.height + inset
            return CGSize(width: 0, height: corner.isTop ? -away : away)
        }
        let away = size.width + inset
        return CGSize(width: corner.isLeading ? -away : away, height: 0)
    }

    /// For a pill of `height` near the card's top or bottom edge. Twice its height takes it past the edge with
    /// the space between them.
    static func pastEdge(height: CGFloat, atTop: Bool) -> CGSize {
        CGSize(width: 0, height: atTop ? -2 * height : 2 * height)
    }
}
