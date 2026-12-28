import Foundation
import Synchronization
import Testing
@testable import Immich_Swipe_iOS

/// Who can delete an album, and whether anyone else would lose it (Android's `AlbumTest`).
struct AlbumDeletionRulesTests {
    private func album(owner: String?, members: [(String, String)]?, id: String = "a") -> Album {
        Album(id: id, albumName: "A", assetCount: 1, ownerId: owner, albumUsers: members?.map { AlbumUser(user: .init(id: $0.0), role: $0.1) })
    }

    @Test func onlyTheOwnerCanDelete() {
        let shared = album(owner: "owner", members: [("me", "editor")])
        #expect(shared.canDelete(userID: "owner"))
        #expect(!shared.canDelete(userID: "me"))
    }

    @Test func withoutAnOwnerTheMembersRoleDecides() {
        let shared = album(owner: nil, members: [("me", "owner"), ("you", "editor")])
        #expect(shared.canDelete(userID: "me"))
        #expect(!shared.canDelete(userID: "you"))
        #expect(album(owner: nil, members: nil).canDelete(userID: "me"), "no answer from the server counts as yes")
    }

    @Test func smartCollectionsCantBeDeleted() {
        #expect(!album(owner: "me", members: nil, id: Album.virtualAllID).canDelete(userID: "me"))
        #expect(!album(owner: "me", members: nil, id: Album.virtualOrphansID).canDelete(userID: "me"))
    }

    @Test func anAlbumIsSharedOnceSomeoneElseIsInIt() {
        #expect(!album(owner: "me", members: nil).isShared(besides: "me"))
        #expect(!album(owner: "me", members: [("me", "owner")]).isShared(besides: "me"))
        #expect(album(owner: "me", members: [("you", "viewer")]).isShared(besides: "me"))
    }

    @Test func aBareRefusalMeansTheKeyLacksAlbumDelete() {
        let bare = AlbumDeletionFailure(errors: [ImmichError.http(status: 403, message: "Forbidden")])
        #expect(bare == AlbumDeletionFailure(missingPermission: "album.delete"))
        #expect(bare.message == "Your API key is missing the album.delete permission.")
        let named = AlbumDeletionFailure(errors: [ImmichError.http(status: 403, message: "Missing required permission: album.read")])
        #expect(named.missingPermission == "album.read")
    }

    @Test func eachCauseIsKeptSoARefusalDoesntHideTryAgain() {
        let mixed = AlbumDeletionFailure(errors: [ImmichError.http(status: 403, message: nil), URLError(.timedOut)])
        #expect(mixed == AlbumDeletionFailure(missingPermission: "album.delete", canRetry: true))
        #expect(mixed.message == "Your API key may be missing the album.delete permission.\nCheck your connection and try again.")

        let notOwned = AlbumDeletionFailure(errors: [ImmichError.http(status: 400, message: "Not found or no album.delete access")])
        #expect(notOwned == AlbumDeletionFailure(notAllowed: true))
        #expect(notOwned.message == "Immich only lets an album's owner delete it.")

        #expect(AlbumDeletionFailure(errors: [ImmichError.http(status: 500, message: nil)]) == AlbumDeletionFailure(canRetry: true))
    }
}

/// Selecting albums on Home and deleting them (Android's `HomeViewModelTest`).
@MainActor
struct AlbumDeletionTests {
    /// Each test gets its own host, so suites running in parallel never share a fake server.
    let host = "delete-albums-\(UUID().uuidString.prefix(8).lowercased()).example.com"
    let defaults = UserDefaults(suiteName: "delete-albums-\(UUID().uuidString)")!
    let listingCache = AssetListCache.temporary()
    let store: DecisionStore

    init() throws {
        store = try DecisionStore.inMemory()
    }

    /// The albums on the server: "a1" is the user's own, "a2" too and shared with "v", "a3" belongs to "o".
    nonisolated final class Server: Sendable {
        let albums = Mutex<[String]>(["a1", "a2", "a3"])
        /// How many deletions still fail with a 500.
        let failingDeletes = Mutex(0)
        /// The album list fails, after the first load.
        let listDown = Mutex(false)
        /// The album list still has deleted albums, as a load that began before the deletion would.
        let listLags = Mutex(false)
        let listed = Mutex<[String]>(["a1", "a2", "a3"])
    }

    private nonisolated static func json(_ id: String) -> String {
        switch id {
        case "a2": #"{"id":"a2","albumName":"Shared","assetCount":0,"ownerId":"u","albumUsers":[{"user":{"id":"v"},"role":"viewer"}]}"#
        case "a3": #"{"id":"a3","albumName":"Theirs","assetCount":0,"ownerId":"o"}"#
        // One photo, none of them the user's, so it's marked as having nothing to sort.
        default: #"{"id":"\#(id)","albumName":"Mine","assetCount":1,"ownerId":"u"}"#
        }
    }

    /// Deletes albums unless `refuse` answers for the request, in which case nothing changes on the server;
    /// `lose` deletes the album but loses the answer.
    @discardableResult
    private func serve(refuse: @escaping @Sendable (String) -> (Int, String)? = { _ in nil }, lose: Set<String> = []) -> Server {
        let server = Server()
        RoutingServer.route(host: host) { method, path, _ in
            switch (method, path) {
            case ("GET", "/api/albums"):
                if server.listDown.withLock({ $0 }) { return (500, "{}") }
                let ids = server.listLags.withLock { $0 } ? server.listed.withLock { $0 } : server.albums.withLock { $0 }
                return (200, "[" + ids.map(Self.json).joined(separator: ",") + "]")
            case ("DELETE", _) where path.hasPrefix("/api/albums/"):
                let id = String(path.dropFirst("/api/albums/".count))
                if let refusal = refuse(id) { return refusal }
                let fails = server.failingDeletes.withLock { count in
                    defer { count = max(count - 1, 0) }
                    return count > 0
                }
                if fails { return (500, "{}") }
                server.albums.withLock { $0.removeAll { $0 == id } }
                return lose.contains(id) ? (504, "") : (204, "")
            case ("GET", "/api/timeline/buckets"):
                return (200, "[]")
            case (_, "/api/search/statistics"):
                return (200, #"{"total":0}"#)
            case ("GET", "/api/duplicates"):
                return (200, "[]")
            default:
                return (404, "{}")
            }
        }
        return server
    }

    private func makeModel() async -> HomeModel {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoutingServer.self]
        let client = ImmichClient(serverURL: URL(string: "https://\(host)")!, apiKey: "KEY", session: URLSession(configuration: configuration), retry: .none)
        let model = HomeModel(client: client, userID: "u", decisions: store, defaults: defaults, listingCache: listingCache)
        await model.load()
        return model
    }

    private func album(_ id: String, in model: HomeModel) throws -> Album {
        try #require(model.albums.first { $0.id == id })
    }

    private var deletes: [String] {
        RoutingServer.requests(host: host).filter { $0.method == "DELETE" }.map(\.path)
    }

    @Test func otherPeoplesAlbumsAndSmartCollectionsCantBeSelected() async throws {
        serve()
        let model = await makeModel()

        model.toggleSelection(try album("a3", in: model))
        model.toggleSelection(Album(id: Album.virtualAllID, albumName: "All Photos", assetCount: 5))
        #expect(!model.isSelecting)

        model.toggleSelection(try album("a1", in: model))
        #expect(model.selectedAlbums.map(\.id) == ["a1"])
        model.toggleSelection(try album("a1", in: model))
        #expect(!model.isSelecting, "deselecting the last album ends the selection")
    }

    @Test func onlyTheSelectedAlbumsAreDeletedAndHomeLoadsAgain() async throws {
        serve()
        let model = await makeModel()
        try store.save(.delete, assetID: "p", albumID: "a1", userID: "u", fileSize: 10)
        await listingCache.save([Asset(id: "p", ownerId: "u", fileCreatedAt: "2024", type: .image)], userID: "u", albumID: "a1-timeline")
        await listingCache.saveSyncState(.init(rawServerTotal: 1, ownedCount: 1), userID: "u", albumID: "a1-timeline")
        await listingCache.save([Asset(id: "p", ownerId: "u", fileCreatedAt: "2024", type: .image)], userID: "u", albumID: "a1")
        await listingCache.save([Asset(id: "q", ownerId: "u", fileCreatedAt: "2024", type: .image)], userID: "u", albumID: "a2")
        #expect(NothingToSort.ids(userID: "u", defaults: defaults).contains("a1"))

        model.toggleSelection(try album("a1", in: model))
        await model.deleteSelectedAlbums()

        #expect(deletes == ["/api/albums/a1"])
        #expect(model.albums.map(\.id) == ["a2", "a3"])
        #expect(!model.isSelecting)
        #expect(model.albumDeletionFailure == nil)
        #expect(RoutingServer.requests(host: host).filter { $0.path == "/api/albums" }.count == 2, "loaded again")
        // Its saved listing goes, but not the decisions made in it, nor another album's listing.
        #expect(await listingCache.assets(userID: "u", albumID: "a1-timeline").isEmpty)
        #expect(await listingCache.assets(userID: "u", albumID: "a1").isEmpty)
        #expect(!NothingToSort.ids(userID: "u", defaults: defaults).contains("a1"))
        #expect(await listingCache.syncState(userID: "u", albumID: "a1-timeline") == nil)
        #expect(await listingCache.assets(userID: "u", albumID: "a2").map(\.id) == ["q"])
        #expect(try store.totals(userID: "u") == (decided: 1, unsynced: 1))
    }

    @Test func albumsThatCantBeDeletedStaySelectedAndNameTheMissingPermission() async throws {
        serve(refuse: { $0 == "a2" ? (403, #"{"message":"Missing required permission: album.delete"}"#) : nil })
        let model = await makeModel()
        model.toggleSelection(try album("a1", in: model))
        model.toggleSelection(try album("a2", in: model))

        await model.deleteSelectedAlbums()

        #expect(model.albumDeletionFailure == AlbumDeletionFailure(missingPermission: "album.delete"))
        #expect(model.albumDeletionFailure?.canRetry == false, "trying again can't help")
        #expect(model.selectedAlbums.map(\.id) == ["a2"])
        #expect(model.albums.map(\.id) == ["a2", "a3"])
    }

    @Test func aFailureThatIsntARefusalCanBeTriedAgain() async throws {
        let server = serve()
        server.failingDeletes.withLock { $0 = 1 }
        let model = await makeModel()
        model.toggleSelection(try album("a1", in: model))

        await model.deleteSelectedAlbums()
        #expect(model.albumDeletionFailure == AlbumDeletionFailure(canRetry: true))
        #expect(model.selectedAlbums.map(\.id) == ["a1"])

        await model.deleteSelectedAlbums()
        #expect(model.albumDeletionFailure == nil)
        #expect(model.albums.map(\.id) == ["a2", "a3"])
        #expect(!model.isSelecting)
    }

    @Test func withoutTheAlbumListAFailedDeleteStaysFailed() async throws {
        let server = serve()
        let model = await makeModel()
        server.failingDeletes.withLock { $0 = 1 }
        server.listDown.withLock { $0 = true }
        model.toggleSelection(try album("a1", in: model))

        await model.deleteSelectedAlbums()

        #expect(model.albumDeletionFailure == AlbumDeletionFailure(canRetry: true))
        #expect(model.albums.map(\.id) == ["a1", "a2", "a3"])
        #expect(model.selectedAlbums.map(\.id) == ["a1"])
    }

    @Test func aLoadThatStillListsADeletedAlbumDoesntBringItBack() async throws {
        let server = serve()
        let model = await makeModel()
        server.listLags.withLock { $0 = true }
        model.toggleSelection(try album("a1", in: model))

        await model.deleteSelectedAlbums()
        await model.load()

        #expect(model.albums.map(\.id) == ["a2", "a3"])
        #expect(!NothingToSort.ids(userID: "u", defaults: defaults).contains("a1"))
    }

    @Test func aSelectedAlbumGoneFromTheServerLeavesTheSelection() async throws {
        let server = serve()
        let model = await makeModel()
        model.toggleSelection(try album("a1", in: model))
        model.toggleSelection(try album("a2", in: model))
        server.albums.withLock { $0.removeAll { $0 == "a2" } }

        await model.load()

        #expect(model.selectedAlbumIDs == ["a1"])
    }

    @Test func anAlbumThatIsGoneAlthoughItsRequestFailedCountsAsDeleted() async throws {
        serve(lose: ["a1"])
        let model = await makeModel()
        model.toggleSelection(try album("a1", in: model))

        await model.deleteSelectedAlbums()

        #expect(model.albumDeletionFailure == nil)
        #expect(model.albums.map(\.id) == ["a2", "a3"])
        #expect(!model.isSelecting)
    }

    @Test func theConfirmationNamesTheAlbumsAndWarnsAboutSharedOnes() async throws {
        serve()
        let model = await makeModel()
        model.toggleSelection(try album("a1", in: model))
        #expect(model.deletionMessage() == "Mine\n\nThe photos stay in your library. Deleting an album can't be undone.")

        model.toggleSelection(try album("a2", in: model))
        #expect(model.deletionMessage().hasPrefix("Mine\nShared\n\n"))
        #expect(model.deletionMessage().hasSuffix("Shared albums are deleted for everyone in them."))
    }
}
