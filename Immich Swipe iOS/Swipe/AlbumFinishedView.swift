import SwiftUI

/// What the finished screen shows, worked out from the deck (Android's `finishedAlbumPhotos` and the
/// `SwipeUiState` counts it reads).
nonisolated struct AlbumFinishedSummary: Equatable, Sendable {
    static let maxFanPhotos = 5

    var fanPhotos: [Asset]
    var deletedCount: Int
    /// Kept in the broad sense, as on Android: kept, archived or locked.
    var keptCount: Int
    var bytesToFree: Int64
    var isSizeEstimated: Bool

    init(deck: Deck) {
        fanPhotos = Self.fanPhotos(from: deck.assets, decisions: deck.decisions)
        deletedCount = deck.pileCount(of: [.delete])
        keptCount = deck.pileCount(of: [.keep, .archive, .lock])
        bytesToFree = deck.bytes(of: .delete)
        isSizeEstimated = deck.isDeletedSizeEstimated
    }

    var decidedCount: Int { deletedCount + keptCount }

    /// Up to `max` photos to fan out, spread evenly over the album. Kept photos come first; the ones marked
    /// for deletion are only used when nothing was kept. Locked photos never show.
    static func fanPhotos(from assets: [Asset], decisions: [String: SwipeDecision], max: Int = maxFanPhotos) -> [Asset] {
        let visible = assets.filter { !$0.isLocked && decisions[$0.id] != .lock }
        let kept = visible.filter { decisions[$0.id] != .delete }
        let pool = kept.isEmpty ? visible : kept
        guard pool.count > max else { return pool }
        guard max > 1 else { return Array(pool.prefix(max)) }
        return (0..<max).map { pool[$0 * (pool.count - 1) / (max - 1)] }
    }

    /// Whether a decision sorted the deck's last photo (`finishesAlbum`). Deciding an already sorted photo again
    /// finishes nothing new, and neither does sorting the photos loaded so far while more pages are coming.
    static func finishesDeck(undecidedBefore: Int, undecidedAfter: Int, isListingComplete: Bool) -> Bool {
        isListingComplete && undecidedBefore > 0 && undecidedAfter == 0
    }
}

/// Shown in place of the cards once the deck is sorted (`AlbumFinishedView`). Its fan, confetti and counting
/// play only right after the swipe that sorted the last photo; opening a sorted album shows the end state.
struct AlbumFinishedView: View {
    let model: DeckModel
    /// True while a sheet or the full-screen viewer covers the deck. The celebration waits until it's gone.
    var isCovered = false
    let onReview: () -> Void

    var body: some View {
        AlbumFinishedContent(
            summary: AlbumFinishedSummary(deck: model.deck),
            celebrates: model.hasJustFinished,
            isCovered: isCovered,
            pendingCount: model.plan.pendingCount,
            imageRevision: model.imageRevision,
            thumbnail: { model.thumbnailRequest(for: $0) },
            videoFallback: { $0.type == .video ? model.client.authorizedRequest(for: .videoPlayback(assetID: $0.id)) : nil },
            rotation: { model.rotation(of: $0) },
            onShown: { model.finishedCelebrationShown() },
            onReview: onReview
        )
    }
}

/// The finished screen without the model, so previews can show it.
struct AlbumFinishedContent: View {
    let summary: AlbumFinishedSummary
    let isCovered: Bool
    let pendingCount: Int
    let imageRevision: Int
    let thumbnail: (Asset) -> URLRequest?
    /// For a video: where to take a frame from when the server has no thumbnail.
    let videoFallback: (Asset) -> URLRequest?
    let rotation: (Asset) -> Int
    let onShown: () -> Void
    let onReview: () -> Void

    /// Read once, so the end state stays when the model's flag is cleared (`remember { hasJustFinishedAlbum }`).
    /// Turned off once the celebration starts, so leaving and coming back doesn't play it again.
    @State private var celebrates: Bool
    /// Set once something covered the screen while the celebration waited, so it lets the cover slide away first.
    @State private var waitedForCover = false
    /// 0 is a closed stack and no counts yet, 1 the open fan and the final counts.
    @State private var isOpen: Bool
    @State private var showsConfetti = false
    @State private var fanCenter: CGPoint?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private nonisolated static let space = "albumFinished"
    private static let fanStagger = 0.05

    init(
        summary: AlbumFinishedSummary,
        celebrates: Bool,
        isCovered: Bool = false,
        pendingCount: Int,
        imageRevision: Int = 0,
        thumbnail: @escaping (Asset) -> URLRequest?,
        videoFallback: @escaping (Asset) -> URLRequest? = { _ in nil },
        rotation: @escaping (Asset) -> Int = { _ in 0 },
        onShown: @escaping () -> Void = {},
        onReview: @escaping () -> Void
    ) {
        self.summary = summary
        self.isCovered = isCovered
        self.pendingCount = pendingCount
        self.imageRevision = imageRevision
        self.thumbnail = thumbnail
        self.videoFallback = videoFallback
        self.rotation = rotation
        self.onShown = onShown
        self.onReview = onReview
        _celebrates = State(initialValue: celebrates)
        _isOpen = State(initialValue: !celebrates)
    }

    var body: some View {
        GeometryReader { proxy in
            // The open fan is about three photos wide; the height share leaves room for the text and the button.
            let photoSize = min(max(min(proxy.size.width / 3.1, proxy.size.height * 0.32), 56), 152)
            ScrollView {
                VStack(spacing: 0) {
                    header(photoSize: photoSize)
                    if summary.decidedCount > 0 {
                        stats
                            .padding(.top, summary.fanPhotos.isEmpty ? 24 : 24 + photoSize * 0.1)
                    }
                    status
                        .padding(.top, 20)
                    Button("Review Decisions", action: onReview)
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                        .padding(.top, 24)
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .coordinateSpace(.named(Self.space))
            // Behind the photos and the text.
            .background {
                if showsConfetti, !reduceMotion, let fanCenter {
                    ConfettiBurst(origin: fanCenter)
                }
            }
        }
        // Waits while a sheet or the viewer covers the deck, as after Keep in the album sheet or a swipe in the
        // viewer, so the celebration isn't played out of sight. The model's flag stays set until then.
        .task(id: isCovered) {
            guard celebrates else { return }
            if isCovered {
                waitedForCover = true
                return
            }
            if waitedForCover {
                // The binding clears as the cover starts to slide away.
                try? await Task.sleep(for: .seconds(0.45))
                guard !Task.isCancelled else { return }
            }
            celebrates = false
            onShown()
            guard !reduceMotion else {
                isOpen = true
                return
            }
            showsConfetti = true
            isOpen = true
            try? await Task.sleep(for: .seconds(ConfettiPiece.duration))
            showsConfetti = false
        }
    }

    // MARK: Header

    @ViewBuilder
    private func header(photoSize: CGFloat) -> some View {
        if summary.fanPhotos.isEmpty {
            VStack(spacing: 16) {
                Image(systemName: "party.popper.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                    .onGeometryChange(for: CGPoint.self, of: Self.center) { fanCenter = $0 }
                title
            }
        } else {
            // Negative spacing: the title covers just the foot of the fan, however many lines it takes.
            VStack(spacing: -24) {
                fan(photoSize: photoSize)
                    .onGeometryChange(for: CGPoint.self, of: Self.center) { fanCenter = $0 }
                title
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    // Its own pane, so it stays readable over any photo.
                    .glassEffect(.regular, in: .rect(cornerRadius: 28))
            }
        }
    }

    private nonisolated static func center(_ proxy: GeometryProxy) -> CGPoint {
        let frame = proxy.frame(in: .named(Self.space))
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private var title: some View {
        Text("Congratulations! Album sorted.")
            .font(.title2.bold())
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
    }

    private func fan(photoSize: CGFloat) -> some View {
        let photos = summary.fanPhotos
        let open = isOpen || reduceMotion ? 1.0 : 0.0
        return ZStack {
            ForEach(Array(photos.enumerated()), id: \.element.id) { index, asset in
                let fromCenter = Double(index) - Double(photos.count - 1) / 2
                FanPhoto(request: thumbnail(asset), videoFallback: videoFallback(asset), size: photoSize, revision: imageRevision, rotation: rotation(asset))
                    .scaleEffect(0.7 + 0.3 * open, anchor: .bottom)
                    .rotationEffect(.degrees(fromCenter * 10 * open), anchor: .bottom)
                    .offset(x: fromCenter * photoSize * 0.3 * open, y: fromCenter * fromCenter * photoSize * 0.04 * open)
                    .opacity(open)
                    .animation(
                        reduceMotion ? nil : .spring(duration: 0.8, bounce: 0.25).delay(Double(index) * Self.fanStagger),
                        value: isOpen
                    )
            }
        }
        .frame(width: photoSize, height: photoSize)
        .accessibilityHidden(true)
    }

    // MARK: Counts

    private var stats: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 16))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        let progress = isOpen || reduceMotion ? 1.0 : 0.0
        return layout {
            CountUpStat(progress: progress, value: .count(summary.deletedCount), label: Text("to delete"))
            CountUpStat(progress: progress, value: .count(summary.keptCount), label: Text(keptLabel))
            // Hidden when no deleted photo has a known size: "Zero KB to free up" would be wrong.
            if summary.bytesToFree > 0 {
                CountUpStat(
                    progress: progress,
                    value: .bytes(summary.bytesToFree, estimated: summary.isSizeEstimated),
                    label: Text("to free up")
                )
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 1.2), value: isOpen)
        .frame(maxWidth: 420)
        // One summary for VoiceOver, with the final numbers.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(statsSummary)
    }

    /// The label under the number kept, which agrees with it in French and Spanish (`swipe_finished_kept`). A
    /// String Catalog plural must hold its number, and the number is shown above, so there are two strings.
    private var keptLabel: String {
        summary.keptCount == 1
            ? String(localized: "kept", comment: "Under the number of photos kept on the finished screen, when it's 1.")
            : String(localized: "kept_many", defaultValue: "kept", comment: "Under the number of photos kept on the finished screen, when it isn't 1.")
    }

    private var statsSummary: String {
        var parts = [
            "\(summary.deletedCount.formatted()) \(String(localized: "to delete"))",
            String(localized: "\(summary.keptCount) kept"),
        ]
        if summary.bytesToFree > 0 {
            let size = summary.bytesToFree.formatted(.byteCount(style: .file))
            let amount = summary.isSizeEstimated ? String(localized: "About \(size)") : size
            parts.append("\(amount) \(String(localized: "to free up"))")
        }
        return parts.formatted(.list(type: .and, width: .narrow))
    }

    @ViewBuilder
    private var status: some View {
        Group {
            if pendingCount > 0 {
                Text("^[\(pendingCount) change](inflect: true) waiting to be applied.")
            } else {
                Text("Everything is applied to your server.")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
}

/// One photo of the fan, with an edge in the background colour like the white edge of a print, which keeps
/// overlapping photos apart.
private struct FanPhoto: View {
    let request: URLRequest?
    let videoFallback: URLRequest?
    let size: CGFloat
    let revision: Int
    let rotation: Int

    private static let edge: CGFloat = 3

    var body: some View {
        RemoteThumbnail(request: request, size: size - Self.edge * 2, cornerRadius: 16, revision: revision, videoFallback: videoFallback, rotation: rotation)
            .padding(Self.edge)
            .background(Color(uiColor: .systemBackground), in: .rect(cornerRadius: 16 + Self.edge))
            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
    }
}

/// A number over its label. The number counts up as `progress` goes from 0 to 1.
private struct CountUpStat: View, Animatable {
    enum Value {
        case count(Int)
        case bytes(Int64, estimated: Bool)
    }

    var progress: Double
    let value: Value
    let label: Text

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        VStack(spacing: 2) {
            Text(number)
                .font(.title2.bold())
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            label
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private var number: String {
        let share = min(max(progress, 0), 1)
        switch value {
        case .count(let count):
            return Int((Double(count) * share).rounded(.down)).formatted()
        case .bytes(let bytes, let estimated):
            // "0 KB" rather than "Zero KB" as it starts counting.
            let size = Int64(Double(bytes) * share).formatted(.byteCount(style: .file, spellsOutZero: false))
            return estimated ? "~ \(size)" : size
        }
    }
}

// MARK: - Previews

private extension AlbumFinishedSummary {
    static var preview: AlbumFinishedSummary {
        let assets = (0..<8).map { index in
            Asset(id: "\(index)", ownerId: "u", fileCreatedAt: "2024", type: .image,
                  exifInfo: ExifInfo(fileSizeInByte: index == 0 ? 48_000_000 : index == 1 ? 5_200_000 : nil))
        }
        let decisions = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, Int($0.id)! < 3 ? SwipeDecision.delete : .keep) })
        return AlbumFinishedSummary(deck: Deck(assets: assets, decisions: decisions))
    }
}

#Preview("End state") {
    AlbumFinishedContent(summary: .preview, celebrates: false, pendingCount: 3, thumbnail: { _ in nil }, onReview: {})
}

#Preview("Celebrating, dark") {
    AlbumFinishedContent(summary: .preview, celebrates: true, pendingCount: 3, thumbnail: { _ in nil }, onReview: {})
        .preferredColorScheme(.dark)
}
