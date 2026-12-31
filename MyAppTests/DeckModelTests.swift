import Foundation
import SwiftUI
import Testing
@testable import Immich_Swipe_iOS

/// Fake server that answers by path. Routes are kept per host, so test suites running at the same
/// time each get their own server by using their own host name.
final class RoutingServer: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (_ path: String, _ body: [String: Any]) -> (status: Int, json: String)
    typealias MethodHandler = @Sendable (_ method: String, _ path: String, _ body: [String: Any]) -> (status: Int, json: String)
    typealias Request = (method: String, path: String, body: [String: Any])

    static let defaultHost = "photos.example.com"

    private final class Route: @unchecked Sendable {
        var handler: MethodHandler
        var log: [Request] = []
        init(_ handler: @escaping MethodHandler) { self.handler = handler }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var routes: [String: Route] = [:]

    static func route(host: String = defaultHost, _ handler: @escaping Handler) {
        route(host: host) { _, path, body in handler(path, body) }
    }

    static func route(host: String = defaultHost, _ handler: @escaping MethodHandler) {
        lock.withLock { routes[host] = Route(handler) }
    }

    static func requests(host: String = defaultHost) -> [Request] {
        lock.withLock { routes[host]?.log ?? [] }
    }

    static var searchBodies: [[String: Any]] {
        requests().filter { $0.path == "/api/search/metadata" }.map(\.body)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(buffer, count: count)
            }
            stream.close()
        }
        var body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        // A request without a body, such as a GET, gets its query items instead, so handlers can read them.
        if body.isEmpty, let url = request.url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
            body = Dictionary(items.map { ($0.name, $0.value ?? "") as (String, Any) }, uniquingKeysWith: { first, _ in first })
        }
        let method = request.httpMethod ?? ""
        let path = request.url?.path() ?? ""
        let host = request.url?.host() ?? ""
        let reply: (status: Int, json: String) = Self.lock.withLock {
            guard let route = Self.routes[host] else { return (404, "{}") }
            route.log.append((method, path, body))
            return route.handler(method, path, body)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// The visibility a search asks for, in whichever shape it was sent: flat, or inside `filter` once there is a cursor.
private func requestedVisibility(_ body: [String: Any]) -> String? {
    if let flat = body["visibility"] as? String { return flat }
    return ((body["filter"] as? [String: Any])?["visibility"] as? [String: Any])?["eq"] as? String
}

/// Immich answers 400 when a cursor comes with the older flat filters.
private func sendsFlatFiltersWithACursor(_ body: [String: Any]) -> Bool {
    body["cursor"] != nil && ["order", "page", "visibility", "albumIds", "isNotInAlbum", "isFavorite", "type"].contains { body[$0] != nil }
}

private func assetJSON(_ id: String, date: String, size: Int = 100, type: String = "IMAGE", owner: String = "u") -> String {
    #"{"id":"\#(id)","ownerId":"\#(owner)","fileCreatedAt":"\#(date)","type":"\#(type)","isFavorite":false,"isArchived":false,"isTrashed":false,"exifInfo":{"fileSizeInByte":\#(size)}}"#
}

/// A switch the fake server's handler reads while the test flips it.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

@MainActor
@Suite(.serialized)
struct DeckModelTests {
    let client: ImmichClient
    let store: DecisionStore
    let defaults: UserDefaults
    /// Shared by every model in one test, so a test can reopen a deck and see what the last one saved.
    let listingCache = AssetListCache.temporary()

    init() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoutingServer.self]
        client = ImmichClient(serverURL: URL(string: "https://photos.example.com")!, apiKey: "KEY", session: URLSession(configuration: configuration), retry: .none)
        store = try DecisionStore.inMemory()
        defaults = UserDefaults(suiteName: "deck-tests-\(UUID().uuidString)")!
    }

    private func makeModel(_ source: DeckSource) -> DeckModel {
        DeckModel(title: "Test", source: source, client: client, userID: "u", decisions: store, shuffleSeed: 1, defaults: defaults, listingCache: listingCache)
    }

    /// Three pages served by cursor, newest first as the server sends them, but shuffled within a page
    /// so sorting is observable.
    private func serveThreePages() {
        RoutingServer.route { path, body in
            switch path {
            case "/api/search/statistics":
                return (200, #"{"total":5}"#)
            case "/api/search/metadata":
                if sendsFlatFiltersWithACursor(body) { return (400, #"{"message":"Deprecated field cannot be combined with cursor"}"#) }
                switch body["cursor"] as? String {
                case nil:
                    return (200, #"{"assets":{"items":[\#(assetJSON("d", date: "2024-04")),\#(assetJSON("e", date: "2024-05"))],"total":2,"nextPage":null,"nextCursor":"c2"}}"#)
                case "c2":
                    return (200, #"{"assets":{"items":[\#(assetJSON("c", date: "2024-03")),\#(assetJSON("d", date: "2024-04"))],"total":2,"nextPage":null,"nextCursor":"c3"}}"#)
                default:
                    return (200, #"{"assets":{"items":[\#(assetJSON("a", date: "2024-01")),\#(assetJSON("b", date: "2024-02"))],"total":2,"nextPage":null,"nextCursor":null}}"#)
                }
            default:
                return (404, "{}")
            }
        }
    }

    @Test func loadsEveryPageDedupesAndSorts() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()

        #expect(model.phase == .ready)
        #expect(!model.isLoadingMore)
        #expect(model.serverTotal == 5)
        // Default order is newest first, and "d" appeared on two pages but is listed once.
        #expect(model.deck.assets.map(\.id) == ["e", "d", "c", "b", "a"])
        #expect(model.deck.current?.id == "e")

        let bodies = RoutingServer.searchBodies
        #expect(bodies.count == 3)
        #expect(bodies.map { $0["cursor"] as? String } == [nil, "c2", "c3"])
        // "Include external archives" is on by default, so no visibility is sent: timeline and archive.
        #expect(bodies.allSatisfy { $0["visibility"] == nil && $0["withExif"] as? Bool == true })
    }

    @Test func albumDeckSearchesByAlbumWithoutVisibilityFilter() async {
        serveThreePages()
        await makeModel(.album(id: "alb1")).load()
        let first = RoutingServer.searchBodies.first
        #expect(first?["albumIds"] as? [String] == ["alb1"])
        #expect(first?["visibility"] == nil)
    }

    @Test func pagesAfterTheFirstAreSentInTheShapeASearchWithACursorNeeds() async {
        serveThreePages()
        await makeModel(.album(id: "alb1")).load()
        let bodies = RoutingServer.searchBodies
        #expect(bodies.count == 3)
        #expect(bodies[0]["albumIds"] as? [String] == ["alb1"])
        for body in bodies.dropFirst() {
            let filter = body["filter"] as? [String: Any]
            #expect((filter?["albumIds"] as? [String: Any])?["any"] as? [String] == ["alb1"])
            #expect((body["orderBy"] as? [String: Any])?["direction"] as? String == "desc")
        }
    }

    @Test func excludingArchivesSearchesTheTimelineOnlyWithItsOwnListing() async {
        defaults.set(false, forKey: Setting.Key.includeArchived)
        serveThreePages()
        await makeModel(.all).load()
        #expect(RoutingServer.searchBodies.allSatisfy { requestedVisibility($0) == "timeline" })
        #expect(await listingCache.assets(userID: "u", albumID: Album.virtualAllID).isEmpty)
        #expect(await listingCache.assets(userID: "u", albumID: "\(Album.virtualAllID)-timeline").count == 5)

        await makeModel(.album(id: "alb1")).load()
        #expect(RoutingServer.searchBodies.last.flatMap(requestedVisibility) == "timeline")
    }

    @Test func photosOwnedByOtherUsersAreSkippedAndTheirPendingDecisionsDropped() async throws {
        try store.save(.delete, assetID: "theirs", albumID: "shared", userID: "u", fileSize: 100)
        try store.save(.delete, assetID: "mine", albumID: "shared", userID: "u", fileSize: 100)
        RoutingServer.route { path, _ in
            switch path {
            case "/api/search/statistics":
                return (200, #"{"total":3}"#)
            case "/api/search/metadata":
                return (200, #"{"assets":{"items":[\#(assetJSON("mine", date: "2024-02")),\#(assetJSON("theirs", date: "2024-01", owner: "other")),\#(assetJSON("mine2", date: "2024-03"))],"total":3,"nextPage":null,"nextCursor":null}}"#)
            default:
                return (404, "{}")
            }
        }
        let model = makeModel(.album(id: "shared"))
        await model.load()

        #expect(model.deck.assets.map(\.id) == ["mine2", "mine"])
        #expect(model.serverTotal == 2)
        // The decision on the other user's photo could never be applied, so it is gone. The rest stay.
        let remaining = try store.allDecisions(userID: "u")
        #expect(remaining["theirs"] == nil)
        #expect(remaining["mine"] != nil)
    }

    @Test func aLivePhotosHiddenMotionClipIsSkipped() async {
        RoutingServer.route { path, _ in
            switch path {
            case "/api/search/statistics": return (200, #"{"total":2}"#)
            case "/api/search/metadata":
                let photo = #"{"id":"photo","ownerId":"u","fileCreatedAt":"2024-02","type":"IMAGE","isFavorite":false,"isArchived":false,"isTrashed":false,"livePhotoVideoId":"clip"}"#
                let clip = #"{"id":"clip","ownerId":"u","fileCreatedAt":"2024-02","type":"VIDEO","isFavorite":false,"isArchived":false,"isTrashed":false,"visibility":"hidden"}"#
                return (200, #"{"assets":{"items":[\#(photo),\#(clip)],"total":2,"nextPage":null,"nextCursor":null}}"#)
            default: return (404, "{}")
            }
        }
        let model = makeModel(.album(id: "alb1"))
        await model.load()

        #expect(model.deck.assets.map(\.id) == ["photo"])
        #expect(model.deck.assets.first?.livePhotoVideoId == "clip")
        #expect(model.serverTotal == 1)
    }

    @Test func anAlbumOfOnlyOtherUsersPhotosIsRecordedAsNothingToSort() async {
        RoutingServer.route { path, _ in
            switch path {
            case "/api/search/statistics": return (200, #"{"total":1}"#)
            case "/api/search/metadata":
                return (200, #"{"assets":{"items":[\#(assetJSON("theirs", date: "2024-01", owner: "other"))],"total":1,"nextPage":null,"nextCursor":null}}"#)
            default: return (404, "{}")
            }
        }
        await makeModel(.album(id: "shared")).load()
        #expect(NothingToSort.ids(userID: "u", defaults: defaults) == ["shared"])

        // Once it has photos of the user's own again, it is back in the normal groups.
        serveThreePages()
        await makeModel(.album(id: "shared")).load()
        #expect(NothingToSort.ids(userID: "u", defaults: defaults).isEmpty)
    }

    @Test func albumPickerHidesAlbumsSharedAsViewer() async throws {
        RoutingServer.route { path, _ in
            guard path == "/api/albums" else { return (404, "{}") }
            return (200, #"""
            [{"id":"own","albumName":"Own","assetCount":1,"ownerId":"u","albumUsers":[]},
             {"id":"edit","albumName":"Edit","assetCount":1,"ownerId":"o","albumUsers":[{"role":"editor","user":{"id":"u"}}]},
             {"id":"view","albumName":"View","assetCount":1,"ownerId":"o","albumUsers":[{"role":"viewer","user":{"id":"u"}}]},
             {"id":"old","albumName":"Old","assetCount":1}]
            """#)
        }
        let albums = try await makeModel(.all).loadAlbums()
        #expect(Set(albums.map(\.id)) == ["own", "edit", "old"])
    }

    @Test func picksUpStoredDecisionsMadeElsewhereAndRestoresUndo() async throws {
        try store.save(.delete, assetID: "e", albumID: Album.virtualAllID, userID: "u", fileSize: 100)
        try store.save(.keep, assetID: "d", albumID: "someAlbum", userID: "u", fileSize: 100)
        try store.markSynced(assetIDs: ["d"], userID: "u")
        serveThreePages()

        let model = makeModel(.album(id: "alb1"))
        await model.load()

        #expect(model.deck.decision(for: "e") == .delete)
        #expect(model.deck.decision(for: "d") == .keep)
        #expect(model.deck.current?.id == "c")
        #expect(model.decidedCount == 2)
        // Only the unsynced decision can be undone.
        #expect(model.deck.history == ["e"])
    }

    @Test func decisionsAndUndoArePersisted() async throws {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()

        model.decide(.delete)
        model.decide(.archive)
        var saved = try store.allDecisions(userID: "u")
        #expect(saved["e"]?.decision == .delete && saved["e"]?.albumID == Album.virtualAllID && saved["e"]?.fileSize == 100)
        #expect(saved["d"]?.decision == .archive)

        model.undo()
        saved = try store.allDecisions(userID: "u")
        #expect(saved["d"] == nil)
        #expect(model.deck.current?.id == "d")
        #expect(model.saveError == nil)
    }

    @Test func undoTappedWhileACardFliesOffTakesBackThatSwipe() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        model.decide(.keep)
        #expect(model.deck.current?.id == "d")

        // Without a view the flight ends within `fly`, so Undo is tapped as the card starts to move.
        let motion = CardMotion()
        motion.cardSize = CGSize(width: 388, height: 640)
        var tappedInFlight = false
        withObservationTracking { _ = motion.offset } onChange: {
            MainActor.assumeIsolated {
                tappedInFlight = motion.isFlying
                motion.undoFromButton(in: model)
            }
        }
        motion.fly(.delete, toward: .leading, in: model)

        // The photo sorted before stays sorted, and the one just swiped is back.
        #expect(tappedInFlight)
        #expect(model.deck.decisions == ["e": .keep])
        #expect(model.deck.current?.id == "d")

        // Only once: the next swipe stays.
        motion.fly(.keep, toward: .trailing, in: model)
        #expect(model.deck.history == ["e", "d"])
    }

    @Test func aTimelineTapWhileACardFliesOffIsKeptUntilItLands() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()

        // Without a view the flight ends within `fly`, so the thumbnail is tapped as the card starts to move.
        let motion = CardMotion()
        motion.cardSize = CGSize(width: 388, height: 640)
        withObservationTracking { _ = motion.offset } onChange: {
            MainActor.assumeIsolated {
                #expect(motion.isFlying)
                motion.jump(to: "b", in: model)
                #expect(model.deck.current?.id == "e", "not before the swipe has landed")
            }
        }
        motion.fly(.delete, toward: .leading, in: model)
        #expect(model.deck.decisions == ["e": .delete])
        #expect(model.deck.current?.id == "b")

        // Only once: the next swipe moves on as usual, and a tap with nothing flying goes straight there.
        motion.fly(.keep, toward: .trailing, in: model)
        #expect(model.deck.current?.id == "a")
        motion.jump(to: "d", in: model)
        #expect(model.deck.current?.id == "d")
    }

    @Test func theUndoButtonBringsBackTheLastPhoto() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        model.decide(.keep)

        CardMotion().undoFromButton(in: model)
        #expect(model.deck.current?.id == "e")
        #expect(model.deck.history.isEmpty)
    }

    @Test func onlyTheSwipeThatSortsTheLastPhotoCelebrates() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        for _ in 0..<4 { model.swipe(.keep) }
        #expect(!model.hasJustFinished)

        model.swipe(.delete)
        #expect(model.deck.isFinished)
        #expect(model.hasJustFinished)

        model.finishedCelebrationShown()
        #expect(!model.hasJustFinished)

        // Going back to a sorted photo and deciding it again finishes nothing new.
        model.move(toAssetID: "a")
        model.decide(.keep)
        #expect(model.deck.isFinished)
        #expect(!model.hasJustFinished)
    }

    @Test func undoingTheLastSwipeTakesTheCelebrationBack() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        for _ in 0..<5 { model.swipe(.keep) }
        model.undo()
        #expect(!model.hasJustFinished)
    }

    @Test func sortingThePhotosLoadedSoFarDoesNotCelebrateWhileMoreAreComing() async throws {
        let saved = ["a", "b"].map { Asset(id: $0, ownerId: "u", fileCreatedAt: "2024", type: .image) }
        await listingCache.save(saved, userID: "u", albumID: Album.virtualAllID)
        // The server never answers, so the saved listing shows while the load waits for its first page.
        let model = DeckModel(title: "Test", source: .all, client: HangingServer.client(), userID: "u", decisions: store, shuffleSeed: 1, defaults: defaults, listingCache: listingCache)
        let load = Task { await model.load() }
        defer { load.cancel() }
        for _ in 0..<100 where model.deck.assets.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.isLoadingMore)

        model.swipe(.keep)
        model.swipe(.keep)
        #expect(model.deck.isFinished)
        #expect(!model.hasJustFinished)
    }

    @Test func openingASortedDeckDoesNotCelebrate() async throws {
        for id in ["a", "b", "c", "d", "e"] {
            try store.save(.keep, assetID: id, albumID: Album.virtualAllID, userID: "u", fileSize: 100)
        }
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        #expect(model.deck.isFinished)
        #expect(!model.hasJustFinished)
    }

    @Test func changingSortOrderResortsAndIsRemembered() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        model.decide(.keep) // e

        await model.setSortOrder(.chronologicalAscending)
        #expect(model.deck.assets.map(\.id) == ["a", "b", "c", "d", "e"])
        #expect(model.deck.current?.id == "a")
        #expect(makeModel(.all).sortOrder == .chronologicalAscending)
    }

    @Test func onlyANewOrderFadesTheOldTopCardOut() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        #expect(model.outgoingCard == nil, "pages landing don't fade")
        model.decide(.keep) // e
        model.undo()
        model.move(toAssetID: "c")
        #expect(model.outgoingCard == nil, "nor do swipes, undo or jumps")

        await model.setSortOrder(.chronologicalAscending)
        #expect(model.deck.current?.id == "a")
        #expect(model.outgoingCard?.id == "c")
        model.outgoingCardFaded()
        #expect(model.outgoingCard == nil)
    }

    @Test func aNewOrderWithTheSameTopCardFadesNothing() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        for _ in 0..<4 { model.decide(.keep) }
        #expect(model.deck.current?.id == "a")
        await model.setSortOrder(.chronologicalAscending)
        #expect(model.deck.current?.id == "a")
        #expect(model.outgoingCard == nil)
    }

    /// As on Android, picking the order already in use goes back to the first undecided photo.
    @Test func repickingTheSortOrderGoesBackToTheFirstUndecidedPhoto() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        model.decide(.keep) // e
        model.move(toAssetID: "b")

        await model.setSortOrder(model.sortOrder)
        #expect(model.deck.current?.id == "d")
        #expect(model.deck.assets.map(\.id) == ["e", "d", "c", "b", "a"])
    }

    @Test func resetForgetsDecisionsForThisDeck() async throws {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        model.decide(.delete)
        model.decide(.delete)

        model.resetDecisions()
        #expect(model.decidedCount == 0)
        #expect(try store.allDecisions(userID: "u").isEmpty)
    }

    @Test func duplicatesKeepClusterOrderAndIgnoreSorting() async {
        RoutingServer.route { path, _ in
            guard path == "/api/duplicates" else { return (404, "{}") }
            return (200, """
            [{"duplicateId":"small","assets":[\(assetJSON("s1", date: "2024", size: 10)),\(assetJSON("s2", date: "2024", size: 20))]},
             {"duplicateId":"big","assets":[\(assetJSON("b1", date: "2024", size: 5)),\(assetJSON("b2", date: "2024", size: 50)),\(assetJSON("b3", date: "2024", size: 1))]}]
            """)
        }
        let model = makeModel(.duplicates)
        await model.load()
        // Largest cluster first; within a cluster, largest file first.
        #expect(model.deck.assets.map(\.id) == ["b2", "b1", "b3", "s2", "s1"])
        #expect(model.serverTotal == 5)

        await model.setSortOrder(.chronologicalAscending)
        #expect(model.deck.assets.map(\.id) == ["b2", "b1", "b3", "s2", "s1"])
    }

    @Test func favouriteAndRotationStayLocalAndCancelOut() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        let current = try! #require(model.deck.current)

        model.toggleFavoriteForCurrent()
        #expect(model.isFavorite(current))
        #expect(model.favoriteOverrides == [current.id: true])
        model.toggleFavoriteForCurrent()
        // Back to the server value, so there's nothing left to send.
        #expect(model.favoriteOverrides.isEmpty)

        model.rotateCurrent()
        model.rotateCurrent()
        #expect(model.rotation(of: current) == 180)
        model.rotateCurrent()
        model.rotateCurrent()
        #expect(model.rotation(of: current) == 0)
        #expect(model.rotations.isEmpty)
    }

    @Test func favouriteAndRotationSurviveReopeningTheDeck() async throws {
        serveThreePages()
        let first = makeModel(.all)
        await first.load()
        first.toggleFavoriteForCurrent() // e
        first.rotateCurrent()

        // A new deck, as after leaving the album or restarting the app.
        let reopened = makeModel(.all)
        await reopened.load()
        #expect(reopened.favoriteOverrides == ["e": true])
        #expect(reopened.rotations == ["e": 90])
        #expect(!reopened.plan.favoritesOn.isEmpty && !reopened.plan.rotations.isEmpty)
    }

    @Test func undoingAFavoriteSwipeIsSavedToo() async throws {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        model.swipe(.favorite) // e
        #expect(try store.pendingEdits(userID: "u").favorites == ["e": true])
        model.undo()
        #expect(try store.pendingEdits(userID: "u") == PendingEdits())
    }

    @Test func aSavedFavoriteTheServerAlreadyHasIsDropped() async throws {
        serveThreePages()
        // e isn't a favourite on the server, so a saved "not a favourite" has nothing left to send.
        try store.setPendingFavorite(false, assetID: "e", albumID: Album.virtualAllID, userID: "u")
        let model = makeModel(.all)
        await model.load()
        #expect(model.favoriteOverrides.isEmpty)
        #expect(try store.pendingEdits(userID: "u") == PendingEdits())
    }

    @Test func favoriteSwipeFavoritesAndKeepsAndUndoTakesItBack() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()

        model.swipe(.favorite) // e
        #expect(model.deck.decision(for: "e") == .keep)
        #expect(model.favoriteOverrides == ["e": true])
        #expect(model.deck.current?.id == "d")

        model.undo()
        #expect(model.deck.current?.id == "e")
        #expect(model.deck.decision(for: "e") == nil)
        #expect(model.favoriteOverrides.isEmpty, "the heart the swipe added goes with it")
    }

    @Test func favoriteSwipeOnAFavoriteLeavesItAlone() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        model.toggleFavoriteForCurrent() // e was already a favourite before the swipe

        model.swipe(.favorite)
        #expect(model.favoriteOverrides == ["e": true], "sets rather than toggles")
        model.undo()
        #expect(model.favoriteOverrides == ["e": true], "undo doesn't take away a heart the swipe didn't add")
    }

    @Test func favoriteSwipeRemovedFromReviewTakesTheHeartBack() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        model.swipe(.favorite) // e
        model.removeDecision(for: "e")
        #expect(model.favoriteOverrides.isEmpty)
    }

    @Test func undoAndDetailsSwipesRecordNothing() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        model.swipe(.archive) // e
        #expect(model.deck.decision(for: "e") == .archive)

        model.swipe(.details)
        #expect(model.deck.current?.id == "d" && model.decidedCount == 1)
        model.swipe(.undo)
        #expect(model.deck.current?.id == "e" && model.decidedCount == 0)
    }

    @Test func anAlbumSwipeRecordsNothingAndLeavesTheCardWhereItIs() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        let current = model.deck.current?.id

        model.swipe(.album)
        #expect(model.deck.current?.id == current && model.decidedCount == 0)
    }

    @Test func aSwipeLandsOnThePhotoItStartedOnEvenIfAnotherBecameCurrent() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        // The card "e" is thrown; while it flies, a page lands and makes "c" current.
        model.move(toAssetID: "c")
        model.swipe(.delete, on: "e")

        #expect(model.deck.decision(for: "e") == .delete)
        #expect(model.deck.decision(for: "c") == nil)
        // The deck carries on after the photo that was swiped, as the card behind it showed.
        #expect(model.deck.current?.id == "d")
    }

    @Test func aSwipeOnAPhotoThatLeftTheDeckDoesNothing() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        model.swipe(.delete, on: "gone")
        #expect(model.decidedCount == 0)
        #expect(model.deck.current?.id == "e")
    }

    @Test func aDecisionFromASheetLandsOnThePhotoItWasOpenedFor() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        // The sheet was opened on "e"; a page landing meanwhile made "c" current.
        model.move(toAssetID: "c")
        #expect(model.deck.current?.id == "c")
        #expect(model.decide(.archive, on: "e"))

        #expect(model.deck.decision(for: "e") == .archive)
        #expect(model.deck.decision(for: "c") == nil)
    }

    @Test func aDecisionFromASheetOnAPhotoThatLeftTheDeckDoesNothing() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        #expect(!model.decide(.archive, on: "gone"))
        #expect(model.decidedCount == 0)
        #expect(model.deck.current?.id == "e")
    }

    @Test func leavingTheDeckMidLoadIsNotAFailure() async {
        let model = DeckModel(title: "Test", source: .all, client: HangingServer.client(), userID: "u", decisions: store, shuffleSeed: 1, defaults: defaults, listingCache: listingCache)
        let load = Task { await model.load() }
        try? await Task.sleep(for: .milliseconds(100))
        load.cancel()
        await load.value
        #expect(model.phase == .loading)
    }

    @Test func countsAndStripNavigation() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        model.decide(.keep)    // e
        model.decide(.archive) // d
        model.decide(.delete)  // c

        #expect(model.keptCount == 2)
        #expect(model.deletedCount == 1)
        #expect(model.remainingCount == 2)

        // Tapping a decided photo in the strip shows it; deciding again replaces the decision.
        model.move(toAssetID: "e")
        #expect(model.deck.current?.id == "e")
        model.decide(.delete)
        #expect(model.deck.decision(for: "e") == .delete)
        #expect(model.deletedCount == 2)
        #expect(model.decidedAssets()[.delete]?.map(\.id).sorted() == ["c", "e"])
    }

    @Test func removingADecisionFromReviewIsPersisted() async throws {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        model.decide(.delete) // e
        model.removeDecision(for: "e")
        #expect(model.deck.decision(for: "e") == nil)
        #expect(try store.allDecisions(userID: "u").isEmpty)
    }

    @Test func immichLinkPointsAtTheWebPhotoPage() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        #expect(model.immichURL(for: model.deck.current!).absoluteString == "https://photos.example.com/photos/e")
    }

    @Test func immichAppLinkUsesTheAssetDeepLink() async {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        #expect(model.immichAppURL(for: model.deck.current!).absoluteString == "immich://asset?id=e")
    }

    @Test func addToAlbumTreatsDuplicateAsSuccess() async throws {
        RoutingServer.route { path, body in
            guard path == "/api/albums/alb1/assets" else { return (404, "{}") }
            let ids = body["ids"] as? [String] ?? []
            return (200, ids == ["dup"] ? #"[{"id":"dup","success":false,"error":"duplicate"}]"# : #"[{"id":"x","success":false,"error":"no_permission"}]"#)
        }
        let model = makeModel(.all)
        let album = Album(id: "alb1", albumName: "Trip", assetCount: 0)
        try await model.add(Asset(id: "dup", ownerId: "u", fileCreatedAt: "", type: .image), to: album)
        await #expect(throws: ImmichError.self) {
            try await model.add(Asset(id: "x", ownerId: "u", fileCreatedAt: "", type: .image), to: album)
        }
    }

    @Test func ratingAPhotoSendsItAndShowsItOnTheCardWithoutDecidingAnything() async throws {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        let photo = try #require(model.deck.current)
        #expect(photo.starRating == 0)

        RoutingServer.route { path, _ in path == "/api/assets" ? (200, "{}") : (404, "{}") }
        try await model.rate(photo, stars: 4)

        let put = try #require(RoutingServer.requests().first)
        #expect(put.method == "PATCH" && put.path == "/api/assets")
        #expect(put.body["rating"] as? Int == 4 && put.body["ids"] as? [String] == [photo.id])
        #expect(model.deck.current?.starRating == 4)
        #expect(model.decidedCount == 0)
    }

    @Test func aRatingTheServerRefusesLeavesThePhotoAsItWasAndNamesThePermission() async throws {
        serveThreePages()
        let model = makeModel(.all)
        await model.load()
        let photo = try #require(model.deck.current)

        RoutingServer.route { _, _ in (403, #"{"message":"Missing required permission: asset.update"}"#) }
        let error = await #expect(throws: ImmichError.self) { try await model.rate(photo, stars: 2) }

        #expect(model.deck.current?.starRating == 0)
        #expect(RatingSheet.failureMessage(for: try #require(error)).contains("asset.update"))
    }

    @Test func albumsLastAddedToComeFirst() async throws {
        RoutingServer.route { path, body in
            switch path {
            case "/api/albums" where body["albumName"] != nil:
                return (201, #"{"id":"new","albumName":"New","assetCount":1}"#)
            case "/api/albums":
                return (200, #"[{"id":"c","albumName":"Cats","assetCount":0},{"id":"a","albumName":"Art","assetCount":0},{"id":"new","albumName":"New","assetCount":1},{"id":"b","albumName":"Beach","assetCount":0}]"#)
            case "/api/albums/c/assets":
                return (200, #"[{"id":"p","success":true}]"#)
            default:
                return (404, "{}")
            }
        }
        let model = makeModel(.all)
        let asset = Asset(id: "p", ownerId: "u", fileCreatedAt: "", type: .image)
        #expect(try await model.loadAlbums().map(\.id) == ["a", "b", "c", "new"])

        try await model.add(asset, to: Album(id: "c", albumName: "Cats", assetCount: 0))
        _ = try await model.createAlbum(named: "New", with: asset)
        #expect(try await model.loadAlbums().map(\.id) == ["new", "c", "a", "b"])

        // Using an album again moves it back to the front instead of listing it twice.
        try await model.add(asset, to: Album(id: "c", albumName: "Cats", assetCount: 0))
        #expect(defaults.string(forKey: DeckModel.recentAlbumIDsKey) == "c,new")
    }

    // MARK: Album membership in the picker (Android 5b9d35f, badbb98)

    private static let pickerPhoto = Asset(id: "p", ownerId: "u", fileCreatedAt: "", type: .image)
    private static let pets = Album(id: "r1", albumName: "Pets", assetCount: 3)
    private static let food = Album(id: "r2", albumName: "Food", assetCount: 5)

    /// Pets (3 photos) and Food (5), with the photo already in `holding`, plus a "SKIP" album that is never shown.
    /// Adds and removals get `change`'s answer, by method and path.
    private func servePicker(
        holding: [String],
        change: @escaping @Sendable (_ method: String, _ path: String) -> (status: Int, json: String) = { _, _ in (200, #"[{"id":"p","success":true}]"#) }
    ) {
        RoutingServer.route { method, path, body in
            switch (method, path) {
            case ("GET", "/api/albums"):
                let all = [("r1", "Pets", 3), ("r2", "Food", 5), ("s", "SKIP", 1)]
                let listed = body["assetId"] == nil ? all : all.filter { holding.contains($0.0) || $0.1 == "SKIP" }
                return (200, "[" + listed.map { #"{"id":"\#($0.0)","albumName":"\#($0.1)","assetCount":\#($0.2),"ownerId":"u"}"# }.joined(separator: ",") + "]")
            case ("POST", "/api/albums"):
                return (201, #"{"id":"n1","albumName":"Fresh","assetCount":1,"ownerId":"u"}"#)
            case (_, let path) where path.hasSuffix("/assets"):
                return change(method, path)
            default:
                return (404, "{}")
            }
        }
    }

    private func openPicker() async -> (AlbumPicker, DeckModel) {
        let model = makeModel(.all)
        let picker = AlbumPicker(model: model, asset: Self.pickerPhoto)
        await picker.load()
        return (picker, model)
    }

    private func count(of id: String, in picker: AlbumPicker) -> Int? {
        picker.albums?.first { $0.id == id }?.assetCount
    }

    @Test func thePickerTicksTheAlbumsThatAlreadyHoldThePhotoButNeverAVirtualOne() async {
        servePicker(holding: ["r2"])
        let (picker, _) = await openPicker()

        #expect(picker.memberIDs == ["r2"])
        #expect(!picker.isLoadingMembership)
        #expect(Set(picker.albums?.map(\.id) ?? []) == ["r1", "r2"])
        let ask = RoutingServer.requests().first { $0.body["assetId"] != nil }
        #expect(ask?.body["assetId"] as? String == "p")
    }

    @Test func thePickerSurvivesAFailingMembershipRequest() async {
        RoutingServer.route { _, path, body in
            guard path == "/api/albums" else { return (404, "{}") }
            return body["assetId"] == nil ? (200, #"[{"id":"r1","albumName":"Pets","assetCount":3}]"#) : (500, #"{"message":"boom"}"#)
        }
        let (picker, _) = await openPicker()

        #expect(picker.memberIDs.isEmpty)
        #expect(!picker.isLoadingMembership)
        #expect(picker.albums?.map(\.id) == ["r1"])
        #expect(picker.errorMessage == nil)
    }

    @Test func tappingAnAlbumWithoutThePhotoAddsItAndTicksIt() async {
        servePicker(holding: [])
        let (picker, model) = await openPicker()
        var changes = 0
        model.onServerChange = { changes += 1 }

        await picker.toggle(Self.pets)

        let put = RoutingServer.requests().last
        #expect(put?.method == "PUT" && put?.path == "/api/albums/r1/assets" && put?.body["ids"] as? [String] == ["p"])
        #expect(picker.memberIDs == ["r1"])
        #expect(count(of: "r1", in: picker) == 4)
        #expect(picker.busyIDs.isEmpty)
        #expect(changes == 1)
        #expect(defaults.string(forKey: DeckModel.recentAlbumIDsKey) == "r1")
    }

    @Test func tappingATickedAlbumRemovesThePhotoFromIt() async {
        servePicker(holding: ["r1"])
        let (picker, model) = await openPicker()
        var changes = 0
        model.onServerChange = { changes += 1 }

        await picker.toggle(Self.pets)

        let delete = RoutingServer.requests().last
        #expect(delete?.method == "DELETE" && delete?.path == "/api/albums/r1/assets" && delete?.body["ids"] as? [String] == ["p"])
        #expect(!RoutingServer.requests().contains { $0.method == "PUT" })
        #expect(picker.memberIDs.isEmpty)
        #expect(count(of: "r1", in: picker) == 2)
        #expect(changes == 1)
        // Only adding makes an album recent.
        #expect(defaults.string(forKey: DeckModel.recentAlbumIDsKey) == nil)
    }

    @Test func severalAlbumsCanBeChangedInARow() async {
        servePicker(holding: ["r2"])
        let (picker, _) = await openPicker()

        async let add: Void = picker.toggle(Self.pets)
        async let remove: Void = picker.toggle(Self.food)
        _ = await (add, remove)

        #expect(picker.memberIDs == ["r1"])
        #expect(picker.busyIDs.isEmpty)
        #expect(picker.errorMessage == nil)
    }

    @Test func aRefusedRemovalKeepsTheTickAndNamesThePermission() async {
        servePicker(holding: ["r1"]) { _, _ in (403, #"{"message":"Forbidden"}"#) }
        let (picker, model) = await openPicker()
        var changes = 0
        model.onServerChange = { changes += 1 }

        await picker.toggle(Self.pets)

        #expect(picker.memberIDs == ["r1"])
        #expect(count(of: "r1", in: picker) == 3)
        #expect(picker.busyIDs.isEmpty)
        #expect(changes == 0)
        // A bare 403 still reads as the permission removing needs.
        #expect(picker.errorMessage?.contains("albumAsset.delete") == true)
        #expect(picker.errorMessage?.contains("Pets") == true)
    }

    @Test func aRemovalRefusalNamesThePermissionTheServerGives() {
        let error = ImmichError.http(status: 403, message: "Missing required permission: album.update")
        #expect(AlbumPicker.removalFailureMessage(for: error, albumName: "Pets").contains("album.update"))
        let other = AlbumPicker.removalFailureMessage(for: ImmichError.http(status: 500, message: "boom"), albumName: "Pets")
        #expect(other.contains("Pets") && !other.contains("permission"))
    }

    @Test func aRemovalOfAPhotoAlreadyGoneFromTheAlbumCountsAsDone() async throws {
        servePicker(holding: []) { _, _ in (200, #"[{"id":"p","success":false,"error":"not_found"}]"#) }
        try await makeModel(.all).remove(Self.pickerPhoto, from: Self.pets)

        servePicker(holding: []) { _, _ in (200, #"[{"id":"p","success":false,"error":"no_permission"}]"#) }
        await #expect(throws: ImmichError.self) { try await makeModel(.all).remove(Self.pickerPhoto, from: Self.pets) }
    }

    @Test func anAlbumThatAlreadyHeldThePhotoIsTickedWithoutMovingItsCount() async {
        // The membership request failed, so nothing is ticked, but the server already has the photo in Pets.
        servePicker(holding: []) { _, _ in (200, #"[{"id":"p","success":false,"error":"duplicate"}]"#) }
        let (picker, model) = await openPicker()
        var changes = 0
        model.onServerChange = { changes += 1 }

        await picker.toggle(Self.pets)

        #expect(picker.memberIDs == ["r1"])
        #expect(count(of: "r1", in: picker) == 3)
        #expect(changes == 0)
    }

    @Test func aRemovalThePhotoHadAlreadyLeftUnticksWithoutMovingTheCount() async {
        servePicker(holding: ["r1"]) { _, _ in (200, #"[{"id":"p","success":false,"error":"not_found"}]"#) }
        let (picker, _) = await openPicker()

        await picker.toggle(Self.pets)

        #expect(picker.memberIDs.isEmpty)
        #expect(count(of: "r1", in: picker) == 3)
    }

    @Test func aRemovalDropsThePhotoFromThatAlbumsSavedListingsOnly() async throws {
        let other = Asset(id: "q", ownerId: "u", fileCreatedAt: "", type: .image)
        for album in ["r1", "r1-timeline", "r2"] {
            await listingCache.save([Self.pickerPhoto, other], userID: "u", albumID: album)
        }
        servePicker(holding: ["r1"])

        try await makeModel(.all).remove(Self.pickerPhoto, from: Self.pets)

        #expect(await listingCache.assets(userID: "u", albumID: "r1").map(\.id) == ["q"])
        #expect(await listingCache.assets(userID: "u", albumID: "r1-timeline").map(\.id) == ["q"])
        #expect(await listingCache.assets(userID: "u", albumID: "r2").map(\.id) == ["p", "q"])
    }

    @Test func anAlbumCantBeCreatedBeforeTheMembershipHasLoaded() async {
        servePicker(holding: [])
        let picker = AlbumPicker(model: makeModel(.all), asset: Self.pickerPhoto)

        // Its reply would otherwise replace the new album's tick.
        #expect(await !picker.createAlbum(named: "Fresh"))
        #expect(!RoutingServer.requests().contains { $0.method == "POST" })
    }

    @Test func aFailedAddLeavesTheAlbumsAsTheyWere() async {
        servePicker(holding: []) { _, _ in (500, #"{"message":"boom"}"#) }
        let (picker, _) = await openPicker()

        await picker.toggle(Self.pets)

        #expect(picker.memberIDs.isEmpty)
        #expect(count(of: "r1", in: picker) == 3)
        #expect(picker.busyIDs.isEmpty)
        #expect(picker.errorMessage != nil)
    }

    @Test func aCreatedAlbumJoinsTheTopOfThePickerTicked() async {
        servePicker(holding: ["r2"])
        let (picker, _) = await openPicker()

        #expect(await picker.createAlbum(named: "Fresh"))

        #expect(picker.albums?.first?.id == "n1")
        #expect(picker.memberIDs == ["r2", "n1"])
        #expect(!picker.isCreating)
    }

    @Test func aFailedAlbumCreationLeavesThePickerAsItWas() async {
        servePicker(holding: ["r2"])
        let (picker, _) = await openPicker()
        let before = picker.albums
        RoutingServer.route { _, _, _ in (403, #"{"message":"Missing required permission: album.create"}"#) }

        #expect(await !picker.createAlbum(named: "Fresh"))

        #expect(picker.albums == before)
        #expect(picker.memberIDs == ["r2"])
        #expect(picker.errorMessage?.contains("album.create") == true)
    }

    @Test func failureBeforeAnyPageIsReported() async {
        RoutingServer.route { _, _ in (500, #"{"message":"boom"}"#) }
        let model = makeModel(.all)
        await model.load()
        guard case .failed = model.phase else {
            Issue.record("expected failure, got \(model.phase)")
            return
        }
    }

    @Test func laterPageFailureKeepsWhatLoaded() async {
        RoutingServer.route { path, body in
            if path == "/api/search/statistics" { return (200, #"{"total":4}"#) }
            if body["cursor"] == nil {
                return (200, #"{"assets":{"items":[\#(assetJSON("a", date: "2024-01"))],"total":1,"nextPage":null,"nextCursor":"next"}}"#)
            }
            return (500, "{}")
        }
        let model = makeModel(.all)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.deck.assets.map(\.id) == ["a"])
        #expect(model.total == 4)
    }

    /// As on Android, a non-date order holds the pages back and adds them all at the end.
    @Test func shuffledSyncAddsEveryPageAtTheEnd() async {
        defaults.set(DeckSortOrder.shuffled.rawValue, forKey: DeckModel.sortOrderKey)
        serveThreePages()
        let model = makeModel(.all)
        await model.load()

        #expect(model.phase == .ready)
        #expect(Set(model.deck.assets.map(\.id)) == ["a", "b", "c", "d", "e"])
        #expect(model.deck.assets.count == 5)
        #expect(model.syncedCount == 5)
        #expect(model.deck.current?.id == model.deck.assets.first?.id)
    }

    @Test func shuffledSyncKeepsHeldPagesWhenALaterPageFails() async {
        defaults.set(DeckSortOrder.shuffled.rawValue, forKey: DeckModel.sortOrderKey)
        RoutingServer.route { path, body in
            if path == "/api/search/statistics" { return (200, #"{"total":4}"#) }
            if body["cursor"] == nil {
                return (200, #"{"assets":{"items":[\#(assetJSON("a", date: "2024-01"))],"total":1,"nextPage":null,"nextCursor":"next"}}"#)
            }
            return (500, "{}")
        }
        let model = makeModel(.all)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.deck.assets.map(\.id) == ["a"])
    }

    // MARK: Saved listing (spec §3.5)

    /// Serves `ids` newest first, two per page, as (id, date) pairs. The detail endpoint marks every photo a favourite.
    private func serveNewestFirst(_ assets: [(String, String)], ownedBySomeoneElse: Set<String> = [], statisticsFail: Bool = false) {
        RoutingServer.route { path, body in
            switch path {
            case "/api/search/statistics":
                if statisticsFail { return (403, #"{"message":"Missing required permission: asset.statistics"}"#) }
                return (200, #"{"total":\#(assets.count)}"#)
            case "/api/search/metadata":
                if sendsFlatFiltersWithACursor(body) { return (400, #"{"message":"Deprecated field cannot be combined with cursor"}"#) }
                let page = Int(body["cursor"] as? String ?? "0") ?? 0
                let items = assets.dropFirst(page * 2).prefix(2).map { assetJSON($0.0, date: $0.1, owner: ownedBySomeoneElse.contains($0.0) ? "other" : "u") }.joined(separator: ",")
                let next = (page + 1) * 2 < assets.count ? #""\#(page + 1)""# : "null"
                return (200, #"{"assets":{"items":[\#(items)],"total":2,"nextPage":null,"nextCursor":\#(next)}}"#)
            default:
                if let id = path.split(separator: "/").last, path.hasPrefix("/api/assets/") {
                    return (200, assetJSON(String(id), date: assets.first { $0.0 == id }?.1 ?? "").replacingOccurrences(of: #""isFavorite":false"#, with: #""isFavorite":true"#))
                }
                return (404, "{}")
            }
        }
    }

    private let library = [("e", "2024-05"), ("d", "2024-04"), ("c", "2024-03"), ("b", "2024-02"), ("a", "2024-01")]

    @Test func reopeningUsesTheSavedListingWhenItMatchesTheServer() async {
        serveNewestFirst(library)
        await makeModel(.all).load()
        #expect(RoutingServer.searchBodies.count == 3)

        let model = makeModel(.all)
        await model.load()
        // Only the first page was needed to confirm the saved listing is current.
        #expect(RoutingServer.searchBodies.count == 4)
        #expect(model.deck.assets.map(\.id) == ["e", "d", "c", "b", "a"])
        #expect(model.deck.current?.id == "e")
        #expect(!model.isLoadingMore)
    }

    @Test func aSharedAlbumWithOthersPhotosPastPageOneOpensFromTheSavedListing() async {
        // "b" is someone else's, on page 2, so page 1 can't tell the album holds only 4 photos to sort.
        serveNewestFirst(library, ownedBySomeoneElse: ["b"])
        let first = makeModel(.all)
        await first.load()
        #expect(first.serverTotal == 4, "exact once every page has been seen")
        #expect(RoutingServer.searchBodies.count == 3)

        let model = makeModel(.all)
        await model.load()
        #expect(RoutingServer.searchBodies.count == 4, "only page 1, to confirm the saved listing is current")
        #expect(model.deck.assets.map(\.id) == ["e", "d", "c", "a"])
        #expect(model.serverTotal == 4)
    }

    @Test func withoutTheStatisticsASharedAlbumIsAlwaysPagedAgain() async {
        // The page's own total says nothing about the album, so two visits can't be told apart by it.
        serveNewestFirst(library, ownedBySomeoneElse: ["b"], statisticsFail: true)
        await makeModel(.all).load()
        #expect(await listingCache.syncState(userID: "u", albumID: Album.virtualAllID) == nil)

        serveNewestFirst(library + [("z", "2023-01")], ownedBySomeoneElse: ["b"], statisticsFail: true)
        let model = makeModel(.all)
        await model.load()
        #expect(model.deck.assets.map(\.id).contains("z"), "a photo added past page 1 isn't hidden")
    }

    @Test func aChangedServerCountPagesAgainDespiteAMatchingFirstPage() async {
        serveNewestFirst(library, ownedBySomeoneElse: ["b"])
        await makeModel(.all).load()

        // Someone else added a photo past page 1: the first page is the same, but the count isn't.
        serveNewestFirst(library + [("z", "2023-01")], ownedBySomeoneElse: ["b", "z"])
        let model = makeModel(.all)
        await model.load()
        #expect(RoutingServer.searchBodies.count == 3, "every page, on the new server") // a new route starts a new log
        #expect(model.serverTotal == 4)
    }

    @Test func changedLibraryIsPagedAgainAndDropsRemovedPhotos() async {
        serveNewestFirst(library)
        await makeModel(.all).load()

        // "c" is gone and "f" is new: same total, but the first page has something new.
        serveNewestFirst([("f", "2024-06"), ("e", "2024-05"), ("d", "2024-04"), ("b", "2024-02"), ("a", "2024-01")])
        let model = makeModel(.all)
        await model.load()
        #expect(model.deck.assets.map(\.id) == ["f", "e", "d", "b", "a"])
        #expect(await listingCache.assets(userID: "u", albumID: Album.virtualAllID).map(\.id).sorted() == ["a", "b", "d", "e", "f"])
    }

    /// Opens the deck once with "c" in the library and a pending decision on it (or, if not `decided`, only a
    /// pending favourite), then again after the server stopped listing it. `detail` is what the server answers
    /// when asked about "c" itself.
    private func reopenWithoutC(detail: (status: Int, json: String), decided: Bool = true) async throws -> DeckModel {
        if decided {
            try store.save(.delete, assetID: "c", albumID: Album.virtualAllID, userID: "u", fileSize: 100)
        } else {
            try store.setPendingFavorite(true, assetID: "c", albumID: Album.virtualAllID, userID: "u")
        }
        serveNewestFirst(library)
        await makeModel(.all).load()

        RoutingServer.route { path, _ in
            switch path {
            case "/api/search/statistics":
                return (200, #"{"total":4}"#)
            case "/api/search/metadata":
                return (200, #"{"assets":{"items":[\#(assetJSON("e", date: "2024-05")),\#(assetJSON("d", date: "2024-04")),\#(assetJSON("b", date: "2024-02")),\#(assetJSON("a", date: "2024-01"))],"total":4,"nextPage":null,"nextCursor":null}}"#)
            case "/api/assets/c":
                return detail
            default:
                return (404, "{}")
            }
        }
        let model = makeModel(.all)
        await model.load()
        #expect(model.deck.assets.map(\.id) == ["e", "d", "b", "a"])
        return model
    }

    @Test(arguments: [
        (400, #"{"message":"Not found or no asset.read access"}"#),
        (404, "{}"),
        (200, #"{"id":"c","ownerId":"u","fileCreatedAt":"2024-03","type":"IMAGE","isFavorite":false,"isArchived":false,"isTrashed":true}"#),
    ] as [(Int, String)])
    func aPendingDecisionOnAPhotoGoneFromTheServerIsDropped(status: Int, json: String) async throws {
        let model = try await reopenWithoutC(detail: (status, json))
        #expect(try store.allDecisions(userID: "u")["c"] == nil)
        #expect(model.deck.decision(for: "c") == nil)
        #expect(!model.deck.canUndo)
    }

    @Test func aPendingFavoriteOnAPhotoGoneFromTheServerIsDropped() async throws {
        let model = try await reopenWithoutC(detail: (404, "{}"), decided: false)
        #expect(try store.pendingEdits(userID: "u") == PendingEdits())
        #expect(model.favoriteOverrides.isEmpty)
    }

    @Test(arguments: [
        (200, #"{"id":"c","ownerId":"u","fileCreatedAt":"2024-03","type":"IMAGE","isFavorite":false,"isArchived":false,"isTrashed":false}"#),
        (500, #"{"message":"boom"}"#),
        (401, #"{"message":"Invalid API key"}"#),
    ] as [(Int, String)])
    func aPendingDecisionIsKeptWhenThePhotoMayStillExist(status: Int, json: String) async throws {
        let model = try await reopenWithoutC(detail: (status, json))
        // Another deck can still apply it, so it stays in the database, but this deck has no card for it.
        #expect(try store.allDecisions(userID: "u")["c"]?.decision == .delete)
        #expect(model.deck.decision(for: "c") == nil)
        #expect(!model.deck.canUndo)
    }

    /// A server holding "e" and "d", where "e"'s thumbhash is "old" until `madeNewImages` is on, as Immich's is
    /// until its background job has made the images for an edit.
    private func serveRotatableLibrary(madeNewImages: Flag) {
        RoutingServer.route { method, path, _ in
            switch (method, path) {
            case ("POST", "/api/search/statistics"):
                return (200, #"{"total":2}"#)
            case ("POST", "/api/search/metadata"):
                return (200, #"{"assets":{"items":[\#(assetJSON("e", date: "2024-05")),\#(assetJSON("d", date: "2024-04"))],"total":2,"nextPage":null,"nextCursor":null}}"#)
            case ("GET", "/api/assets/e"):
                let hash = madeNewImages.isOn ? "new" : "old"
                return (200, assetJSON("e", date: "2024-05").replacingOccurrences(of: #""isTrashed":false"#, with: #""isTrashed":false,"thumbhash":"\#(hash)""#))
            case ("PUT", "/api/assets/e/edits"):
                return (200, "{}")
            default:
                return (404, "{}")
            }
        }
    }

    /// Waits for the model's views to be told to reload, which only the end of the wait for new images does.
    private func waitForReload(of model: DeckModel) async {
        for _ in 0..<300 where model.imageRevision == 0 { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aRotatedPhotoStaysTurnedUntilTheServerHasMadeItsNewImages() async throws {
        let madeNewImages = Flag()
        serveRotatableLibrary(madeNewImages: madeNewImages)
        let model = makeModel(.all)
        model.regenerationPolling = .init(interval: .milliseconds(10), timeout: .seconds(30))
        await model.load()
        let photo = try #require(model.deck.current)
        model.rotateCurrent()
        await model.apply()

        // The edit is saved, but the server's images are still the old ones. Showing them straight away would
        // look like the rotation was undone, and fetching them would put the old ones in the caches. A few
        // polls go by with nothing new.
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.rotation(of: photo) == 90)
        #expect(model.imageRevision == 0)
        #expect(model.plan.rotations.isEmpty, "the photo counts as edited, so the turn isn't sent again")

        madeNewImages.isOn = true
        await waitForReload(of: model)
        #expect(model.imageRevision == 1)
        #expect(model.rotation(of: photo) == 0)
    }

    @Test func aRotatedPhotoIsShownAsTheServerHasItOnceTheWaitRunsOut() async throws {
        serveRotatableLibrary(madeNewImages: Flag()) // never makes them
        let model = makeModel(.all)
        model.regenerationPolling = .init(interval: .milliseconds(5), timeout: .milliseconds(50))
        await model.load()
        let photo = try #require(model.deck.current)
        model.rotateCurrent()
        await model.apply()
        #expect(model.rotation(of: photo) == 90)

        await waitForReload(of: model)
        #expect(model.imageRevision == 1)
        #expect(model.rotation(of: photo) == 0)
    }

    @Test func aSavedPhotoWhoseDateChangedMovesToItsNewPlace() async {
        serveNewestFirst(library)
        await makeModel(.all).load()

        // "a" now has a later date, so the server sends it first; the saved copy still has the old one.
        serveNewestFirst([("a", "2024-09"), ("e", "2024-05"), ("d", "2024-04"), ("c", "2024-03"), ("b", "2024-02")])
        let model = makeModel(.all)
        await model.load()
        #expect(model.deck.assets.map(\.id) == ["a", "e", "d", "c", "b"])
    }

    @Test func savedListingIsShownWhenTheServerIsUnreachable() async {
        serveNewestFirst(library)
        await makeModel(.all).load()

        RoutingServer.route { _, _ in (500, #"{"message":"boom"}"#) }
        let model = makeModel(.all)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.deck.assets.map(\.id) == ["e", "d", "c", "b", "a"])
    }

    @Test func savedListingIsKeptPerAlbum() async {
        serveNewestFirst(library)
        await makeModel(.album(id: "alb1")).load()
        #expect(await listingCache.assets(userID: "u", albumID: "alb1").count == 5)
        #expect(await listingCache.assets(userID: "u", albumID: Album.virtualAllID).isEmpty)
    }

    @Test func currentCardPicksUpTheServersLatestDetails() async {
        serveNewestFirst(library)
        let model = makeModel(.all)
        await model.load()
        #expect(model.deck.current?.isFavorite == false)
        await model.loadCurrentDetails()
        #expect(model.deck.current?.id == "e")
        #expect(model.deck.current?.isFavorite == true)
    }
}

extension AssetListCache {
    /// A cache in its own temporary folder, so tests never see each other's listings.
    static func temporary() -> AssetListCache {
        AssetListCache(directory: FileManager.default.temporaryDirectory.appending(path: "listing-\(UUID().uuidString)", directoryHint: .isDirectory))
    }
}
