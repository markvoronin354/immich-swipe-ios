import CoreGraphics
import Testing
@testable import Immich_Swipe_iOS

/// After Android's `CardControlsStateTest`.
struct CardControlsStateTests {
    @Test func buttonsThatHideByThemselvesStartHiddenWithoutThePills() {
        let controls = CardControlsState()
        #expect(controls.buttonsHidden(autoHide: true))
        #expect(!controls.buttonsHidden(autoHide: false))
        #expect(!controls.allHidden)
        #expect(controls.visibility(autoHide: true) == CardControlsVisibility(buttonsHidden: true, pillsHidden: false, pillsTakeButtonsRoom: true))
        #expect(controls.visibility(autoHide: false) == CardControlsVisibility())
    }

    @Test func aTapBringsUpTheButtonsAndTheNextOneHidesThem() {
        var controls = CardControlsState()
        controls.togglePeek()
        #expect(!controls.buttonsHidden(autoHide: true))
        controls.togglePeek()
        #expect(controls.buttonsHidden(autoHide: true))
    }

    @Test func aLongPressHidesEverythingInBothModes() {
        var controls = CardControlsState()
        controls.togglePeek()
        controls.hideAll()
        #expect(controls.allHidden)
        #expect(controls.buttonsHidden(autoHide: true))
        #expect(controls.buttonsHidden(autoHide: false))
        // Buttons hidden with the pills leave the pills where they are.
        #expect(controls.visibility(autoHide: false) == CardControlsVisibility(buttonsHidden: true, pillsHidden: true, pillsTakeButtonsRoom: false))
    }

    @Test func everythingComesBackAfterALongPressThenOnlyTheButtonsGo() {
        var controls = CardControlsState()
        controls.hideAll()
        controls.showAll()
        #expect(!controls.allHidden)
        #expect(!controls.buttonsHidden(autoHide: true))
        controls.endPeek()
        #expect(!controls.allHidden)
        #expect(controls.buttonsHidden(autoHide: true))
        #expect(!controls.buttonsHidden(autoHide: false))
    }

    @Test func aFingerOnTheCardOrOpenDetailsHoldTheButtons() {
        var controls = CardControlsState()
        controls.onTouch(isDown: true)
        #expect(controls.isHeld)
        controls.isPanelOpen = true
        controls.onTouch(isDown: false)
        #expect(controls.isHeld)
        controls.isPanelOpen = false
        #expect(!controls.isHeld)
    }

    @Test func theCountdownRunsOnlyWhilePeekingAndLetGo() {
        var controls = CardControlsState()
        #expect(controls.peekCountdown(autoHide: true) == nil)
        controls.togglePeek()
        #expect(controls.peekCountdown(autoHide: false) == nil)
        let first = controls.peekCountdown(autoHide: true)
        #expect(first != nil)
        controls.onTouch(isDown: true)
        #expect(controls.peekCountdown(autoHide: true) == nil)
        // Even a touch too short to be seen held starts the count again.
        controls.onTouch(isDown: false)
        #expect(controls.peekCountdown(autoHide: true) != first)
    }

    @Test func buttonsStayWithVoiceOverOrSwitchControl() {
        #expect(CornerButtonVisibility.hidden.hidesButtons(assistiveTechnologyOn: false))
        #expect(!CornerButtonVisibility.hidden.hidesButtons(assistiveTechnologyOn: true))
        #expect(!CornerButtonVisibility.shown.hidesButtons(assistiveTechnologyOn: false))
    }

    @Test func theSettingMatchesAndroid() {
        #expect(Setting.Key.buttonVisibility == "button_visibility")
        #expect(Setting.Default.buttonVisibility == .shown)
        #expect(CornerButtonVisibility(rawValue: "HIDDEN") == .hidden)
        #expect(CornerButtonVisibility(rawValue: "SHOWN") == .shown)
    }
}

/// After Android's `ControlsMotionTest`, with the corner buttons' 8 pt inset from the card's edge added.
struct ControlsMotionTests {
    @Test func aButtonOrAColumnLeavesByTheSideItIsOn() {
        #expect(ControlsMotion.pastCorner(size: CGSize(width: 100, height: 100), corner: .topLeft, inset: 8) == CGSize(width: -108, height: 0))
        #expect(ControlsMotion.pastCorner(size: CGSize(width: 100, height: 300), corner: .bottomRight, inset: 8) == CGSize(width: 108, height: 0))
    }

    @Test func aRowTakesTheShorterWayOverTheTopOrBottom() {
        #expect(ControlsMotion.pastCorner(size: CGSize(width: 300, height: 100), corner: .topRight, inset: 8) == CGSize(width: 0, height: -108))
        #expect(ControlsMotion.pastCorner(size: CGSize(width: 300, height: 100), corner: .bottomLeft, inset: 8) == CGSize(width: 0, height: 108))
    }

    @Test func aPillLeavesByTheEdgeItIsNear() {
        #expect(ControlsMotion.pastEdge(height: 30, atTop: true) == CGSize(width: 0, height: -60))
        #expect(ControlsMotion.pastEdge(height: 30, atTop: false) == CGSize(width: 0, height: 60))
    }
}
