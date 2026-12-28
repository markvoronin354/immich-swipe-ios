import SwiftUI

/// One piece of confetti and how it flies, as Android's `ConfettiPiece`. Distances are in points.
nonisolated struct ConfettiPiece: Sendable {
    static let count = 70
    static let duration: TimeInterval = 1.6
    /// The share of `duration` after which the pieces fade out.
    static let fadeStart = 0.6
    // In points per second (squared): the drag stops the burst quickly, then gravity takes over.
    static let drag = 3.2
    static let gravity = 420.0

    /// Mostly upwards, up to 80° to either side. In radians.
    let angle: Double
    let speed: Double
    let width: Double
    let height: Double
    var isRound: Bool { width == height }
    let colorIndex: Int
    /// In degrees, and degrees per second.
    let startRotation: Double
    let spin: Double
    /// How fast it turns edge-on and flat again.
    let tumble: Double

    init(using random: inout some RandomNumberGenerator) {
        angle = (-90 + Double.random(in: -80...80, using: &random)) * .pi / 180
        speed = Double.random(in: 250...1000, using: &random)
        width = Double.random(in: 6...11, using: &random)
        height = Double.random(in: 0..<1, using: &random) < 0.35 ? width : width * 0.55
        colorIndex = Int.random(in: 0..<Int.max, using: &random)
        startRotation = Double.random(in: 0..<360, using: &random)
        spin = Double.random(in: -540...540, using: &random)
        tumble = Double.random(in: 6...14, using: &random)
    }

    /// Where it is `t` seconds after the burst, from where it started.
    func offset(at t: Double) -> CGSize {
        let travelled = speed * (1 - exp(-Self.drag * t)) / Self.drag
        return CGSize(width: cos(angle) * travelled, height: sin(angle) * travelled + Self.gravity * t * t / 2)
    }

    /// How opaque the pieces are `t` seconds after the burst: fully until `fadeStart`, then fading to nothing.
    static func opacity(at t: Double) -> Double {
        let progress = t / duration
        return min(max((1 - progress) / (1 - fadeStart), 0), 1)
    }
}

/// One burst of confetti from `origin`, which falls and fades out over `ConfettiPiece.duration`
/// (`ConfettiBurst`). It takes no touches and is hidden from VoiceOver. The owner removes it once it's over,
/// which stops its timeline.
struct ConfettiBurst: View {
    let origin: CGPoint

    @State private var pieces: [ConfettiPiece] = {
        var random = SystemRandomNumberGenerator()
        return (0..<ConfettiPiece.count).map { _ in ConfettiPiece(using: &random) }
    }()
    @State private var start = Date.now

    private static let colors: [Color] = [.accentColor, .pink, .orange, .yellow, .mint, .purple]

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSince(start)
            Canvas { context, _ in
                guard t >= 0, t < ConfettiPiece.duration else { return }
                context.opacity = ConfettiPiece.opacity(at: t)
                for piece in pieces {
                    var drawing = context
                    let offset = piece.offset(at: t)
                    drawing.translateBy(x: origin.x + offset.width, y: origin.y + offset.height)
                    drawing.rotate(by: .degrees(piece.startRotation + piece.spin * t))
                    // Seen edge-on and flat in turn, as if it tumbles.
                    drawing.scaleBy(x: 1, y: max(abs(cos(piece.tumble * t)), 0.15))
                    let rect = CGRect(x: -piece.width / 2, y: -piece.height / 2, width: piece.width, height: piece.height)
                    drawing.fill(
                        Path(roundedRect: rect, cornerRadius: piece.isRound ? piece.width / 2 : 1),
                        with: .color(Self.colors[piece.colorIndex % Self.colors.count])
                    )
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
