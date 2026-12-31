import AVFoundation
import SwiftUI

/// Draws a player's video with no playback controls, so the card's own gestures keep working.
#if canImport(UIKit)
struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    /// Rounds the corners of the video itself, not of the bars around it.
    var cornerRadius: CGFloat = 0

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        view.isUserInteractionEnabled = false
        view.videoCornerRadius = cornerRadius
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        view.playerLayer.player = player
        view.videoCornerRadius = cornerRadius
    }
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { unsafeDowncast(layer, to: AVPlayerLayer.self) }

    /// Rounds the video where it is fitted in the view. The view's own corners are out in the bars.
    var videoCornerRadius: CGFloat = 0 {
        didSet {
            guard videoCornerRadius != oldValue else { return }
            // Where the video goes is only known once its first frame is ready.
            readiness = videoCornerRadius > 0 ? playerLayer.observe(\.isReadyForDisplay) { [weak self] _, _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.roundVideo() }
                } else {
                    Task { @MainActor in self?.roundVideo() }
                }
            } : nil
            roundVideo()
        }
    }

    private var readiness: NSKeyValueObservation?

    override func layoutSubviews() {
        super.layoutSubviews()
        roundVideo()
    }

    private func roundVideo() {
        let videoRect = playerLayer.videoRect
        guard videoCornerRadius > 0, !videoRect.isEmpty else {
            playerLayer.mask = nil
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let mask = playerLayer.mask ?? CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        mask.cornerCurve = .continuous
        mask.cornerRadius = min(videoCornerRadius, videoRect.width / 2, videoRect.height / 2)
        mask.frame = videoRect
        playerLayer.mask = mask
        CATransaction.commit()
    }
}
#else
struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        view.playerLayer.player = player
    }
}

final class PlayerLayerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
    var playerLayer: AVPlayerLayer { unsafeDowncast(layer ?? makeBackingLayer(), to: AVPlayerLayer.self) }
}
#endif
