import SwiftUI
import Testing
@testable import Immich_Swipe_iOS

struct CardFlightTests {
    @Test func theHarderTheFlickTheShorterTheFlight() {
        let durations = [0, 400, 1200, 3200].map { CardFlight(from: 0, to: 480, velocity: $0).duration }
        #expect(durations == durations.sorted(by: >) && Set(durations).count == 4)
        #expect((0.28...0.34).contains(durations[0]))
        #expect((0.10...0.15).contains(durations[3]))
    }

    @Test(arguments: [0.0, 400, 1200, 3200])
    func theCardLeavesAtTheSpeedItWasLetGoOf(speed: Double) {
        let flight = CardFlight(from: 0, to: 480, velocity: speed)
        let step = 0.001
        let startSpeed = flight.curve.value(at: step) * 480 / (step * flight.duration)
        #expect(abs(startSpeed - speed) < 25)
    }

    @Test func theCardNeverSlowsDownAndEndsWhereItShould() {
        let curve = CardFlight(from: 0, to: 480, velocity: 800).curve
        let places = (0...10).map { curve.value(at: Double($0) / 10) }
        let steps = zip(places.dropFirst(), places).map { $0 - $1 }
        #expect(zip(steps.dropFirst(), steps).allSatisfy { $0 > $1 })
        #expect(abs(places[10] - 1) < 0.0001)
    }

    @Test func bothSidesAreAlikeAndMovingBackCountsAsStandingStill() {
        let right = CardFlight(from: 120, to: 600, velocity: 1200)
        #expect(CardFlight(from: -120, to: -600, velocity: -1200) == right)
        #expect(CardFlight(from: 120, to: 600, velocity: -1200) == CardFlight(from: 120, to: 600, velocity: 0))
    }

    @Test func aSwipeWithoutAFingerLeavesAtFullSpeed() {
        #expect(CardFlight(from: 0, to: -700, velocity: nil) == CardFlight(from: 0, to: -700, velocity: -9000))
    }

    @Test func theDriftIsNeverFasterThanTheLaunch() {
        let flight = CardFlight(from: 0, to: 700, velocity: 1000)
        #expect(abs(flight.drift(velocity: 500) - 500 * flight.duration) < 0.001)
        #expect(abs(flight.drift(velocity: -5000) + 1000 * flight.duration) < 0.001)
        #expect(CardFlight(from: 0, to: 700, velocity: 0).drift(velocity: 800) == 0)
    }

    @Test func aCardAlreadyThereDoesNotFly() {
        #expect(CardFlight(from: 700, to: 700, velocity: 3000).duration == 0)
    }
}
