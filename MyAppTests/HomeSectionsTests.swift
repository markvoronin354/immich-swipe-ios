import Foundation
import Testing
@testable import Immich_Swipe_iOS

struct HomeSectionsTests {
    private let albums = [
        Album(id: "a", albumName: "Holidays", description: "Summer trip", assetCount: 10),
        Album(id: "b", albumName: "Pets", assetCount: 4),
        Album(id: "c", albumName: "Receipts", assetCount: 0),
        Album(id: "skip", albumName: "SKIP", assetCount: 3),
    ]

    private func make(
        counts: HomeSections.CollectionCounts = .init(all: 100, orphans: 5, duplicates: 0),
        progress: [String: AlbumProgress] = [:],
        query: String = ""
    ) -> HomeSections {
        HomeSections.make(albums: albums, counts: counts, progress: progress, totalProgress: AlbumProgress(decided: 7, unsynced: 2), names: HomeModel.name(for:), query: query)
    }

    @Test func albumsWithNothingToSortGoUnderCompleted() {
        let sections = HomeSections.make(albums: albums, counts: .init(all: 1, orphans: 0, duplicates: 0), progress: [:], totalProgress: AlbumProgress(), nothingToSort: ["a"], names: HomeModel.name(for:))
        #expect(sections.completed.map(\.id) == ["a"])
        #expect(sections.completed.first?.nothingToSort == true)
        #expect(!sections.notStarted.contains { $0.id == "a" })
    }

    @Test func nothingToSortIsRememberedPerAccount() {
        let defaults = UserDefaults(suiteName: "nothing-to-sort-\(UUID().uuidString)")!
        NothingToSort.set(true, albumID: "a", userID: "me", defaults: defaults)
        NothingToSort.set(true, albumID: "b", userID: "other", defaults: defaults)
        #expect(NothingToSort.ids(userID: "me", defaults: defaults) == ["a"])
        NothingToSort.set(false, albumID: "a", userID: "me", defaults: defaults)
        #expect(NothingToSort.ids(userID: "me", defaults: defaults).isEmpty)
        #expect(NothingToSort.ids(userID: "other", defaults: defaults) == ["b"])
    }

    @Test func sizesShowAtMostThreeDigitsAndStepUpAUnit() {
        let kb: Int64 = 1024, mb = kb * 1024, gb = mb * 1024, tb = gb * 1024
        #expect(StatisticsSheet.size(512 * kb) == "512 KB")
        #expect(StatisticsSheet.size(5 * kb) == "5 KB")
        #expect(StatisticsSheet.size(mb * 3 / 2) == "1.50 MB")
        #expect(StatisticsSheet.size(15 * mb + mb / 2) == "15.5 MB")
        #expect(StatisticsSheet.size(150 * mb) == "150 MB")
        // 999.5 KB would round to four digits, so it becomes MB.
        #expect(StatisticsSheet.size(Int64(999.6 * 1024)) == "0.98 MB")
        #expect(StatisticsSheet.size(gb * 2) == "2.00 GB")
        #expect(StatisticsSheet.size(tb * 3 / 2) == "1.50 TB")
        #expect(StatisticsSheet.size(5000 * tb) == "5,000 TB", "nothing bigger than TB")
    }

    @Test func groupsAlbumsByProgressKeepingServerOrder() {
        let sections = make(progress: ["a": AlbumProgress(decided: 3, unsynced: 1), "b": AlbumProgress(decided: 4, unsynced: 0)])
        #expect(sections.inProgress.map(\.id) == ["a"])
        #expect(sections.completed.map(\.id) == ["b"])
        #expect(sections.notStarted.map(\.id) == ["c"])
    }

    @Test func hidesSkipAlbumAndEmptyCollectionsButKeepsFailedCounts() {
        let sections = make(counts: .init(all: 100, orphans: nil, duplicates: 0))
        #expect(sections.collections.map(\.kind) == [.all, .orphans])
        #expect(sections.collections[1].assetCount == nil)
        #expect(!sections.notStarted.contains { $0.id == "skip" })
    }

    @Test func allPhotosUsesGlobalProgress() {
        let all = make().collections.first { $0.kind == .all }
        #expect(all?.progress == AlbumProgress(decided: 7, unsynced: 2))
    }

    @Test func decidedCountIsCappedAtAlbumSize() {
        // An album can shrink after decisions were made in it.
        let sections = make(progress: ["b": AlbumProgress(decided: 9, unsynced: 0)])
        let pets = sections.completed.first { $0.id == "b" }
        #expect(pets?.decidedCount == 4)
    }

    @Test func emptyAlbumIsNeverCompleted() {
        #expect(make(progress: ["c": AlbumProgress(decided: 0, unsynced: 0)]).notStarted.contains { $0.id == "c" })
    }

    @Test func searchMatchesNameOrDescriptionIgnoringCase() {
        #expect(make(query: "pets").notStarted.map(\.id) == ["b"])
        #expect(make(query: "summer").notStarted.map(\.id) == ["a"])
        #expect(make(query: "zzz").isEmpty)
        #expect(make(query: "  ").notStarted.count == 3)
    }
}

@MainActor
struct DecisionProgressTests {
    @Test func countsDecidedAndUnsyncedPerAlbum() throws {
        let store = try DecisionStore.inMemory()
        try store.save(.keep, assetID: "1", albumID: "a", userID: "u", fileSize: nil)
        try store.save(.delete, assetID: "2", albumID: "a", userID: "u", fileSize: nil)
        try store.save(.keep, assetID: "3", albumID: "b", userID: "u", fileSize: nil)
        try store.save(.keep, assetID: "4", albumID: "a", userID: "other", fileSize: nil)
        try store.markSynced(assetIDs: ["1"], userID: "u")

        let progress = try store.progressByAlbum(userID: "u")
        #expect(progress["a"] == AlbumProgress(decided: 2, unsynced: 1))
        #expect(progress["b"] == AlbumProgress(decided: 1, unsynced: 1))
        #expect(progress.count == 2)
    }
}

/// "Include external archives" on the home screen: what the collection and album counts include.
@MainActor
@Suite(.serialized)
struct HomeModelArchiveCountTests {
    private static let host = "home.example.com"
    let defaults = UserDefaults(suiteName: "home-tests-\(UUID().uuidString)")!

    private func makeModel() throws -> HomeModel {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoutingServer.self]
        let client = ImmichClient(serverURL: URL(string: "https://\(Self.host)")!, apiKey: "KEY", session: URLSession(configuration: configuration), retry: .none)
        return HomeModel(client: client, userID: "u", decisions: try DecisionStore.inMemory(), defaults: defaults)
    }

    /// 100 timeline and 7 archived photos, 20 and 3 of them in no album; album "a" has 10, 4 archived.
    private func serve() {
        RoutingServer.route(host: Self.host) { path, body in
            switch path {
            case "/api/albums":
                return (200, #"[{"id":"a","albumName":"A","assetCount":10}]"#)
            case "/api/search/statistics":
                let archived = body["visibility"] as? String == "archive"
                if body["albumIds"] != nil { return (200, #"{"total":\#(archived ? 4 : 6)}"#) }
                if body["isNotInAlbum"] as? Bool == true { return (200, #"{"total":\#(archived ? 3 : 20)}"#) }
                return (200, #"{"total":\#(archived ? 7 : 100)}"#)
            case "/api/duplicates":
                return (200, "[]")
            default:
                return (404, "{}")
            }
        }
    }

    @Test func leavingTheScreenMidLoadRecordsNoErrorAndLoadsAgainOnReturn() async throws {
        let model = HomeModel(client: HangingServer.client(), userID: "u", decisions: try DecisionStore.inMemory(), defaults: defaults)
        let load = Task { await model.load() }
        try await Task.sleep(for: .milliseconds(100))
        load.cancel()
        await load.value
        #expect(model.errorMessage == nil)
        #expect(!model.hasLoaded && !model.isLoading)
    }

    @Test func includingArchivesAddsThemToTheCounts() async throws {
        serve()
        let model = try makeModel()
        await model.load()
        #expect(model.counts.all == 107)
        #expect(model.counts.orphans == 23)
        #expect(model.albums.first?.assetCount == 10)
    }

    @Test func excludingArchivesCountsTheTimelineAndRefinesAlbums() async throws {
        defaults.set(false, forKey: Setting.Key.includeArchived)
        serve()
        let model = try makeModel()
        await model.load()
        #expect(model.counts.all == 100)
        #expect(model.counts.orphans == 20)
        #expect(model.albums.first?.assetCount == 6)
    }

    /// A shared album "s" of 10 photos, 4 of them the user's (1 archived), and "o" of 5 photos, none the user's.
    /// The user owns 80 timeline and 5 archived photos in all.
    private func serveOwnCounts() {
        RoutingServer.route(host: Self.host) { method, path, query in
            switch (method, path) {
            case ("GET", "/api/albums"):
                return (200, #"[{"id":"s","albumName":"S","assetCount":10},{"id":"o","albumName":"O","assetCount":5}]"#)
            case ("GET", "/api/timeline/buckets"):
                let timelineOnly = query["visibility"] as? String == "timeline"
                let owned: Int = switch query["albumId"] as? String {
                case "s": timelineOnly ? 3 : 4
                case "o": 0
                default: timelineOnly ? 80 : 85
                }
                // Split over two months, as the server sends them.
                return (200, #"[{"timeBucket":"2024-02-01","count":\#(owned / 2)},{"timeBucket":"2024-01-01","count":\#(owned - owned / 2)}]"#)
            case (_, "/api/search/statistics"):
                return (200, #"{"total":999}"#)
            case ("GET", "/api/duplicates"):
                return (200, "[]")
            default:
                return (404, "{}")
            }
        }
    }

    @Test func countsOnlyTheUsersOwnPhotos() async throws {
        serveOwnCounts()
        let model = try makeModel()
        await model.load()
        #expect(model.counts.all == 85)
        #expect(model.albums.map(\.assetCount) == [4, 0])
        #expect(model.nothingToSort == ["o"], "an album of other people's photos is done without opening it")
        let asked = RoutingServer.requests(host: Self.host).filter { $0.path == "/api/timeline/buckets" && $0.body["albumId"] != nil }
        #expect(asked.allSatisfy { $0.body["userId"] as? String == "u" })
    }

    @Test func countsOnlyTheUsersOwnTimelinePhotosWithoutArchives() async throws {
        defaults.set(false, forKey: Setting.Key.includeArchived)
        serveOwnCounts()
        let model = try makeModel()
        await model.load()
        #expect(model.counts.all == 80)
        #expect(model.albums.map(\.assetCount) == [3, 0])
        #expect(model.nothingToSort == ["o"])
    }

    @Test func comingBackAfterAServerChangeLoadsTheCountsAgain() async throws {
        serveOwnCounts()
        let model = try makeModel()
        await model.load()
        #expect(model.albums.first?.assetCount == 4)

        // Three of the user's photos in "s" were trashed from a deck.
        RoutingServer.route(host: Self.host) { method, path, query in
            switch (method, path) {
            case ("GET", "/api/albums"): return (200, #"[{"id":"s","albumName":"S","assetCount":7}]"#)
            case ("GET", "/api/timeline/buckets"): return (200, #"[{"timeBucket":"2024-01-01","count":1}]"#)
            case ("GET", "/api/duplicates"): return (200, "[]")
            default: return (200, #"{"total":1}"#)
            }
        }
        await model.refreshAfterReturning()
        #expect(model.albums.first?.assetCount == 4, "nothing changed on the server, as far as Home knows")

        model.noteServerChange()
        await model.refreshAfterReturning()
        #expect(model.albums.first?.assetCount == 1)
    }

    @Test func aRefreshKeepsTheCountsUntilTheNewOnesAreIn() async throws {
        serveOwnCounts()
        let model = try makeModel()
        await model.load()
        // The album list now answers at once, but its counts take a while.
        RoutingServer.route(host: Self.host) { method, path, query in
            switch (method, path) {
            case ("GET", "/api/albums"):
                return (200, #"[{"id":"s","albumName":"S","assetCount":10},{"id":"o","albumName":"O","assetCount":5}]"#)
            case ("GET", "/api/timeline/buckets"):
                if query["albumId"] != nil { Thread.sleep(forTimeInterval: 0.3) }
                return (200, #"[{"timeBucket":"2024-01-01","count":4}]"#)
            default:
                return (200, "[]")
            }
        }
        let refresh = Task { await model.load() }
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.albums.map(\.assetCount) == [4, 0], "not the server's raw 10 and 5")
        await refresh.value
    }
}
