import CoreGraphics
import Foundation
import Testing
@testable import Immich_Swipe_iOS

struct AlbumFinishedTests {
    private func asset(_ index: Int, size: Int64? = 100, locked: Bool = false) -> Asset {
        Asset(id: "\(index)", ownerId: "u", fileCreatedAt: "2024", type: .image,
              visibility: locked ? .locked : nil, exifInfo: size.map { ExifInfo(fileSizeInByte: $0) })
    }

    private func decide(_ assets: [Asset], _ decision: (Int) -> SwipeDecision) -> [String: SwipeDecision] {
        Dictionary(uniqueKeysWithValues: assets.map { ($0.id, decision(Int($0.id)!)) })
    }

    private func fan(_ assets: [Asset], _ decisions: [String: SwipeDecision]) -> [Int] {
        AlbumFinishedSummary.fanPhotos(from: assets, decisions: decisions).map { Int($0.id)! }
    }

    @Test func thePhotosAreSpreadOverTheWholeAlbum() {
        let assets = (0...100).map { asset($0) }
        #expect(fan(assets, decide(assets) { _ in .keep }) == [0, 25, 50, 75, 100])
    }

    @Test func aSmallAlbumShowsEveryKeptPhotoOnce() {
        let assets = (0..<3).map { asset($0) }
        #expect(fan(assets, decide(assets) { _ in .archive }) == [0, 1, 2])
    }

    @Test func deletedPhotosOnlyShowWhenNothingWasKept() {
        let assets = (0..<4).map { asset($0) }
        #expect(fan(assets, decide(assets) { $0 == 2 ? .keep : .delete }) == [2])
        #expect(fan(assets, decide(assets) { _ in .delete }) == [0, 1, 2, 3])
    }

    @Test func lockedPhotosNeverShow() {
        let assets = [asset(0), asset(1, locked: true), asset(2)]
        #expect(fan(assets, decide(assets) { $0 == 0 ? .lock : .keep }) == [2])
        #expect(fan(assets, decide(assets) { _ in .lock }).isEmpty)
    }

    @Test func countsDeletedAndKeptInTheBroadSense() {
        let assets = (0..<5).map { asset($0) }
        let decisions = decide(assets) { [.delete, .delete, .keep, .archive, .lock][$0] }
        let summary = AlbumFinishedSummary(deck: Deck(assets: assets, decisions: decisions))
        #expect(summary.deletedCount == 2)
        #expect(summary.keptCount == 3)
        #expect(summary.bytesToFree == 200)
        #expect(!summary.isSizeEstimated)
    }

    @Test func theFreedSizeIsEstimatedOnlyWhileADeletedPhotoHasNoKnownSize() {
        let assets = [asset(0, size: 100), asset(1, size: nil)]
        let allDeleted = AlbumFinishedSummary(deck: Deck(assets: assets, decisions: decide(assets) { _ in .delete }))
        #expect(allDeleted.isSizeEstimated)
        #expect(allDeleted.bytesToFree == 100)

        let unknownKept = AlbumFinishedSummary(deck: Deck(assets: assets, decisions: decide(assets) { $0 == 0 ? .delete : .keep }))
        #expect(!unknownKept.isSizeEstimated)
    }

    @Test func onlySortingTheLastUndecidedPhotoFinishesTheDeck() {
        #expect(AlbumFinishedSummary.finishesDeck(undecidedBefore: 1, undecidedAfter: 0, isListingComplete: true))
        #expect(!AlbumFinishedSummary.finishesDeck(undecidedBefore: 2, undecidedAfter: 1, isListingComplete: true))
        // Deciding a photo of a sorted deck again.
        #expect(!AlbumFinishedSummary.finishesDeck(undecidedBefore: 0, undecidedAfter: 0, isListingComplete: true))
        // Every photo loaded so far is sorted, but more pages are coming.
        #expect(!AlbumFinishedSummary.finishesDeck(undecidedBefore: 1, undecidedAfter: 0, isListingComplete: false))
    }

    @Test func confettiStartsAtItsOriginAndFadesOutByTheEnd() {
        var random = SystemRandomNumberGenerator()
        let piece = ConfettiPiece(using: &random)
        #expect(piece.offset(at: 0) == .zero)
        // It's thrown upwards.
        #expect(piece.offset(at: 0.1).height < 0)
        #expect(ConfettiPiece.opacity(at: 0) == 1)
        #expect(ConfettiPiece.opacity(at: ConfettiPiece.duration * ConfettiPiece.fadeStart * 0.9) == 1)
        #expect(ConfettiPiece.opacity(at: ConfettiPiece.duration) == 0)
    }
}
