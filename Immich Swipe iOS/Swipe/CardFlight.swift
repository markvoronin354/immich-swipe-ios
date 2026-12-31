import SwiftUI

/// How a card that was let go of leaves the screen (Android's `CardFlight.kt`): it starts at the speed of the finger
/// and speeds up steadily from there, so a slowly released card glides off and a flicked one keeps its pace.
/// Android's pixels are divided by 2.5, as the card's other distances are.
nonisolated struct CardFlight: Equatable {
    /// In points per second squared. Lower is softer.
    static let acceleration = 10_000.0
    /// About a phone's flight. Longer ones, on an iPad, speed up more to match, so they don't take longer.
    static let phoneDistance = 600.0
    /// In points per second. Keeps the hardest flicks visible, and is the speed of a swipe made with a button,
    /// a key or a tap, which has none of its own.
    static let maxLaunchSpeed = 3_200.0

    let duration: TimeInterval
    /// The speed the card leaves at, towards its target.
    let launchSpeed: Double
    /// The share of the way it would cover without speeding up.
    let coasted: Double

    /// The flight from `start` to `target` along one axis. Without a `velocity` it leaves at full speed; one away
    /// from the target counts as standing still.
    init(from start: CGFloat, to target: CGFloat, velocity: CGFloat?) {
        let way = Double(target - start)
        let distance = abs(way)
        let towardsTarget = velocity.map { Double(way < 0 ? -$0 : $0) } ?? Self.maxLaunchSpeed
        launchSpeed = min(max(towardsTarget, 0), Self.maxLaunchSpeed)
        guard distance > 0 else {
            duration = 0
            coasted = 1
            return
        }
        let acceleration = Self.acceleration * max(distance / Self.phoneDistance, 1)
        let endSpeed = (launchSpeed * launchSpeed + 2 * acceleration * distance).squareRoot()
        duration = (endSpeed - launchSpeed) / acceleration
        coasted = min(launchSpeed * duration / distance, 1)
    }

    /// `coasted * t + (1 - coasted) * t²`, which a cubic curve with these control points draws exactly.
    var curve: UnitCurve {
        .bezier(
            startControlPoint: UnitPoint(x: 1.0 / 3, y: coasted / 3),
            endControlPoint: UnitPoint(x: 2.0 / 3, y: (1 + coasted) / 3)
        )
    }

    /// How far sideways a card has to go before none of it shows. It leans further the further it goes, which
    /// swings a corner back into view, the more so on an iPad.
    ///
    /// - Parameters:
    ///   - size: The card's, in the middle of a screen `margin` wider on each side.
    ///   - rise: How far it is below the middle, before leaning.
    ///   - lean: Degrees for each point sideways; negative for a card held by its lower half.
    ///   - turnsInPlace: Whether it turns about its own middle, as the viewer's pages do, rather than the screen's.
    static func distanceToClear(_ size: CGSize, margin: CGFloat, rise: CGFloat = 0, lean: Double, turnsInPlace: Bool = false) -> CGFloat {
        let edge = size.width / 2 + margin
        var distance = size.width
        while distance < size.width * 4 {
            let angle = distance * lean * .pi / 180
            let middle = turnsInPlace ? distance : distance * cos(angle) - rise * sin(angle)
            if middle - (size.width * abs(cos(angle)) + size.height * abs(sin(angle))) / 2 >= edge { break }
            distance += 10
        }
        return distance
    }

    var animation: Animation { .timingCurve(curve, duration: duration) }

    /// How far the card drifts along the other axis meanwhile, never faster than it was launched, so it can't change
    /// direction.
    func drift(velocity: CGFloat) -> CGFloat {
        CGFloat(min(max(Double(velocity), -launchSpeed), launchSpeed) * duration)
    }
}
