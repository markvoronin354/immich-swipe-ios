import Foundation
import Testing
@testable import Immich_Swipe_iOS

private func assetJSON(_ id: String, owner: String = "u", edited: Bool = false, trashed: Bool = false) -> String {
    #"{"id":"\#(id)","ownerId":"\#(owner)","fileCreatedAt":"2024","type":"IMAGE","isFavorite":false,"isArchived":false,"isTrashed":\#(trashed),"isEdited":\#(edited),"originalFileName":"\#(id).jpg","exifInfo":{"fileSizeInByte":100}}"#
}

/// "Sync all" from Home (Android's `SyncAllViewModelTest`): no deck is open, so everything comes from the store.
@MainActor
struct SyncAllModelTests {
    /// Each test gets its own host, so suites running in parallel never share a fake server.
    let host = "sync-all-\(UUID().uuidString.prefix(8).lowercased()).example.com"
    let store: DecisionStore
    let defaults: UserDefaults
    let listingCache = AssetListCache.temporary()

    init() throws {
        store = try DecisionStore.inMemory()
        defaults = UserDefaults(suiteName: "sync-all-tests-\(UUID().uuidString)")!
    }

    private var client: ImmichClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoutingServer.self]
        return ImmichClient(serverURL: URL(string: "https://\(host)")!, apiKey: "KEY", session: URLSession(configuration: configuration), retry: .none)
    }

    private func makeModel() -> SyncAllModel {
        let model = SyncAllModel(client: client, userID: "u", decisions: store, defaults: defaults, listingCache: listingCache)
        // This fake server never makes new images, so the wait for them would otherwise outlive the test.
        model.regenerationPolling = .init(interval: .milliseconds(5), timeout: .milliseconds(20))
        return model
    }

    /// Accepts every write unless `refuse` gives a status for it, and describes photos as `info` says (nil: 400,
    /// as Immich answers for a photo that doesn't exist).
    private func serve(
        info: @escaping @Sendable (String) -> String? = { assetJSON($0) },
        refuse: @escaping @Sendable (String, String, [String: Any]) -> Int? = { _, _, _ in nil }
    ) {
        RoutingServer.route(host: host) { method, path, body in
            if let status = refuse(method, path, body) { return (status, #"{"message":"Not found or no asset.update access"}"#) }
            switch (method, path) {
            case ("PATCH", "/api/assets"), ("DELETE", "/api/assets"): return (204, "")
            case ("PUT", _) where path.hasSuffix("/edits"): return (200, "{}")
            case ("GET", _) where path.hasPrefix("/api/assets/"):
                let id = String(path.dropFirst("/api/assets/".count))
                return info(id).map { (200, $0) } ?? (400, #"{"message":"Not found or no asset.read access"}"#)
            default: return (404, "{}")
            }
        }
    }

    private var writes: [RoutingServer.Request] {
        RoutingServer.requests(host: host).filter { $0.method != "GET" }
    }

    /// Decisions made in two albums, a favourite and a rotation made in a third.
    private func decideAcrossAlbums() throws {
        try store.save(["a": 10], decision: .delete, albumID: "album1", userID: "u")
        try store.save(["b": 20], decision: .archive, albumID: "album2", userID: "u")
        try store.save(["c": nil], decision: .keep, albumID: "album1", userID: "u")
        try store.save(["d": nil], decision: .lock, albumID: "album2", userID: "u")
        try store.save(["old": 5], decision: .delete, albumID: "album1", userID: "u")
        try store.markSynced(assetIDs: ["old"], userID: "u")
        try store.setPendingFavorite(true, assetID: "e", albumID: "album3", userID: "u")
        try store.setPendingRotation(90, assetID: "f", albumID: "album3", userID: "u")
    }

    @Test func listsEveryUnsyncedChangeOfTheAccountWhicheverAlbumItWasMadeIn() async throws {
        serve()
        try decideAcrossAlbums()
        try store.save(["x": 1], decision: .delete, albumID: "album1", userID: "someone-else")
        let model = makeModel()

        await model.prepare()

        let plan = try #require(model.plan)
        #expect(plan.delete.map(\.id) == ["a"], "not the synced one, nor another account's")
        #expect(plan.bytesToFree == 10, "from the size saved with the decision")
        #expect(plan.archive.map(\.id) == ["b"])
        #expect(plan.keep.map(\.id) == ["c"])
        #expect(plan.lock.map(\.id) == ["d"])
        #expect(plan.favoritesOn == ["e"])
        #expect(plan.rotations == [ApplyPlan.Rotation(assetID: "f", angle: 90)])
        #expect(writes.isEmpty, "nothing is sent before the user confirms")
    }

    @Test func leavesRotationsAloneOnPhotosTheServerSaysAreAlreadyEdited() async throws {
        serve(info: { assetJSON($0, edited: $0 == "f") })
        try store.setPendingRotation(90, assetID: "f", albumID: "album1", userID: "u")
        try store.setPendingRotation(180, assetID: "g", albumID: "album1", userID: "u")
        let model = makeModel()

        await model.prepare()

        let plan = try #require(model.plan)
        #expect(plan.skippedRotationIDs == ["f"])
        #expect(plan.rotations == [ApplyPlan.Rotation(assetID: "g", angle: 180)])
    }

    @Test func sendsEverythingAndTidiesUpLikeADeck() async throws {
        serve()
        try decideAcrossAlbums()
        await listingCache.save([Asset(id: "a", ownerId: "u", fileCreatedAt: "", type: .image), Asset(id: "b", ownerId: "u", fileCreatedAt: "", type: .image)], userID: "u", albumID: "album1")
        let model = makeModel()
        await model.prepare()

        let result = await model.sync()

        #expect(result == SyncAllModel.Result(succeeded: true, changedServer: true))
        #expect(model.plan == nil && model.failedOutcome == nil, "the sheet can close")
        #expect(model.sentPlan?.delete.map(\.id) == ["a"] && !model.canSync, "still listed while it closes, but not to send again")
        #expect(writes.map { "\($0.method) \($0.path)" } == [
            "PATCH /api/assets", "DELETE /api/assets", "PATCH /api/assets", "PATCH /api/assets", "PUT /api/assets/f/edits",
        ])
        #expect(writes[1].body["ids"] as? [String] == ["a"])

        let saved = try store.allDecisions(userID: "u")
        #expect(saved.keys.sorted() == ["b", "c", "old"], "deleted and locked decisions are forgotten")
        #expect(saved.values.allSatisfy { $0.isSynced })
        #expect(try store.pendingEdits(userID: "u") == PendingEdits(), "the favourite and rotation are on the server now")
        let history = try #require(try store.syncHistory(userID: "u").first)
        #expect((history.deletedCount, history.archivedCount, history.keptCount, history.lockedCount, history.bytesSaved) == (1, 1, 1, 1, 10))
        #expect(await listingCache.assets(userID: "u", albumID: "album1").map(\.id) == ["b"], "the deleted photo leaves the saved listings")
        #expect(try store.progressByAlbum(userID: "u").values.allSatisfy { $0.unsynced == 0 })
    }

    @Test func dropsDecisionsOnPhotosGoneFromTheServerAndSendsTheRestAgain() async throws {
        // Immich refuses the whole batch when one photo in it no longer exists.
        serve(info: { $0 == "gone" ? nil : $0 == "theirs" ? assetJSON($0, owner: "v") : assetJSON($0) }) { method, path, body in
            let ids = body["ids"] as? [String] ?? []
            return method == "DELETE" && path == "/api/assets" && (ids.contains("gone") || ids.contains("theirs")) ? 400 : nil
        }
        try store.save(["a": 10, "gone": 20, "theirs": 30], decision: .delete, albumID: "album1", userID: "u")
        try store.save(["b": nil], decision: .keep, albumID: "album1", userID: "u")
        try store.setPendingFavorite(true, assetID: "gone", albumID: "album1", userID: "u")
        let model = makeModel()
        await model.prepare()

        let result = await model.sync()

        #expect(result.succeeded)
        let deletes = writes.filter { $0.method == "DELETE" }
        #expect(deletes.count == 2)
        #expect(deletes.last?.body["ids"] as? [String] == ["a"])
        #expect(try store.allDecisions(userID: "u").keys.sorted() == ["b"])
        #expect(try store.pendingEdits(userID: "u") == PendingEdits())
        let history = try store.syncHistory(userID: "u")
        #expect(history.map(\.deletedCount) == [1] && history.map(\.keptCount) == [1], "only the retry did anything")
    }

    @Test func staysOpenWithTheErrorWhenNothingIsGone() async throws {
        serve(refuse: { method, _, _ in method == "DELETE" ? 500 : nil })
        try store.save(["a": 10], decision: .delete, albumID: "album1", userID: "u")
        try store.save(["b": nil], decision: .archive, albumID: "album1", userID: "u")
        let model = makeModel()
        await model.prepare()

        let result = await model.sync()

        #expect(!result.succeeded)
        #expect(result.changedServer, "the archive went through")
        let outcome = try #require(model.failedOutcome)
        #expect(outcome.failures[.delete] != nil)
        #expect(model.plan?.delete.map(\.id) == ["a"], "what's left is listed again")
        #expect(model.plan?.archive.isEmpty == true)
        #expect(try store.allDecisions(userID: "u")["a"]?.isSynced == false)
    }

    @Test func aRefusedPermissionIsNotTakenForAMissingPhoto() async throws {
        serve(refuse: { method, _, _ in method == "DELETE" ? 403 : nil })
        try store.save(["a": 10], decision: .delete, albumID: "album1", userID: "u")
        let model = makeModel()
        await model.prepare()

        let result = await model.sync()

        #expect(!result.succeeded)
        #expect(model.failedOutcome?.permissionDenied == true)
        #expect(!RoutingServer.requests(host: host).contains { $0.method == "GET" }, "no photo is checked")
        #expect(try store.allDecisions(userID: "u")["a"] != nil)
    }

    @Test func waitsForAnApplyStillRunningInADeckAndNeverSendsItsDecisionsAgain() async throws {
        serve()
        try store.save(["a": 10], decision: .delete, albumID: "album1", userID: "u")
        try store.save(["b": nil], decision: .keep, albumID: "album2", userID: "u")
        let model = makeModel()

        // Listed while a deck is still sending "a".
        model.noteDeckApplying(true)
        await model.prepare()
        #expect(model.plan?.delete.map(\.id) == ["a"])
        #expect(!model.canSync)
        #expect(await model.sync() == SyncAllModel.Result())
        #expect(writes.isEmpty)

        // The deck's apply goes through, then ends.
        var deckPlan = ApplyPlan()
        deckPlan.delete = [Asset(id: "a", ownerId: "u", fileCreatedAt: "", type: .image, exifInfo: ExifInfo(fileSizeInByte: 10))]
        _ = await ApplyChanges(client: client, decisions: store, userID: "u").run(deckPlan)
        model.noteDeckApplying(false)

        // A tap on the old list sends nothing and shows the new one.
        #expect(await model.sync() == SyncAllModel.Result())
        #expect(model.planChanged)
        #expect(model.plan?.delete.isEmpty == true && model.plan?.keep.map(\.id) == ["b"])
        for _ in 0..<200 where model.isPreparing { try await Task.sleep(for: .milliseconds(5)) }

        #expect(await model.sync().succeeded)
        #expect(writes.filter { $0.method == "DELETE" }.count == 1, "only the deck's")
        let history = try store.syncHistory(userID: "u")
        #expect(history.reduce(0) { $0 + $1.deletedCount } == 1)
        #expect(history.reduce(0) { $0 + $1.keptCount } == 1)
    }

    @Test func aListMadeDuringADeckApplyIsMadeAgainWhenItEnds() async throws {
        serve()
        try store.save(["a": 10], decision: .archive, albumID: "album1", userID: "u")
        let model = makeModel()
        model.noteDeckApplying(true)
        await model.prepare()
        try store.markSynced(assetIDs: ["a"], userID: "u")

        model.noteDeckApplying(false)
        for _ in 0..<200 where model.plan?.isEmpty != true { try await Task.sleep(for: .milliseconds(5)) }

        #expect(model.plan?.isEmpty == true)
        #expect(!model.canSync)
    }

    @Test func rotationsSkippedOnEditedPhotosAreClearedSoHomeStopsOfferingThem() async throws {
        serve(info: { assetJSON($0, edited: true) })
        try store.setPendingRotation(90, assetID: "f", albumID: "album1", userID: "u")
        let model = makeModel()
        await model.prepare()
        #expect(model.plan?.isEmpty == true && model.plan?.skippedRotationIDs == ["f"])
        #expect(model.canSync)

        let result = await model.sync()

        #expect(result == SyncAllModel.Result(succeeded: true, changedServer: false))
        #expect(writes.isEmpty)
        #expect(try store.pendingEdits(userID: "u") == PendingEdits())
        #expect(try store.progressByAlbum(userID: "u").values.allSatisfy { $0.unsynced == 0 })
    }

    @Test func aRotationTheServerCantCheckWaitsInsteadOfRiskingACrop() async throws {
        // "g" is gone (400) and is sent, to be refused and dropped; "h" can't be checked (500) and waits.
        serve(info: { $0 == "g" ? nil : $0 == "h" ? "not json" : assetJSON($0) }, refuse: { method, path, _ in
            method == "PUT" && path == "/api/assets/g/edits" ? 400 : nil
        })
        try store.setPendingRotation(90, assetID: "g", albumID: "album1", userID: "u")
        try store.setPendingRotation(90, assetID: "h", albumID: "album1", userID: "u")
        let model = makeModel()
        await model.prepare()

        #expect(model.plan?.rotations.map(\.assetID) == ["g"])
        #expect(model.uncheckedRotations == 1)

        #expect(await model.sync().succeeded)
        #expect(!writes.contains { $0.path == "/api/assets/h/edits" })
        #expect(try store.pendingEdits(userID: "u") == PendingEdits(rotations: ["h": 90]), "g is gone, h still to send")
    }

    @Test func homeIsToldWhenADeckApplyEnds() async throws {
        let decisions = store
        let home = HomeModel(client: client, userID: "u", decisions: decisions, defaults: defaults, listingCache: listingCache)
        let deck = DeckModel(title: "Test", source: .all, client: client, userID: "u", decisions: decisions, shuffleSeed: 1, defaults: defaults, listingCache: listingCache)
        var seen: [Int] = []
        deck.onApplyingChange = {
            home.noteDeckApplying($0)
            seen.append(home.syncAll.deckApplies)
        }
        serve()

        await deck.apply()

        #expect(seen == [1, 0], "held back while the deck applied, and free again after")
    }
}

@MainActor
struct ClearSentEditsTests {
    @Test func takesOffOnlyWhatWasSent() throws {
        let store = try DecisionStore.inMemory()
        try store.setPendingFavorite(true, assetID: "a", albumID: "x", userID: "u")
        try store.setPendingFavorite(false, assetID: "b", albumID: "x", userID: "u")
        try store.setPendingRotation(180, assetID: "c", albumID: "x", userID: "u")
        try store.setPendingRotation(90, assetID: "d", albumID: "x", userID: "u")

        // "b" was turned off again after "on" was sent, and "c" turned further after 90 was sent.
        try store.clearSentEdits(favorites: ["a": true, "b": true], rotations: ["c": 90], droppedRotations: ["d"], userID: "u")

        #expect(try store.pendingEdits(userID: "u") == PendingEdits(favorites: ["b": false], rotations: ["c": 90]))
    }
}
