import Foundation
import Observation

/// Loads everything the home screen shows: albums, collection counts, local progress and the server version.
@Observable
final class HomeModel {
    private(set) var albums: [Album] = []
    private(set) var counts = HomeSections.CollectionCounts()
    private(set) var progress: [String: AlbumProgress] = [:]
    private(set) var totalProgress = AlbumProgress()
    /// Albums that hold only other users' photos.
    private(set) var nothingToSort: Set<String> = []
    private(set) var serverVersion: ServerVersion?
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    /// Set when the album list itself failed. Count failures only blank out that count.
    private(set) var errorMessage: String?
    /// Set when a deck or Duplicates changed what the server counts, so the counts on screen are out of date.
    private var serverChanged = false

    let client: ImmichClient
    let userID: String
    let decisions: DecisionStore
    /// "Sync all" under the album list.
    let syncAll: SyncAllModel
    private let defaults: UserDefaults

    init(client: ImmichClient, userID: String, decisions: DecisionStore, defaults: UserDefaults = .standard, listingCache: AssetListCache = .shared) {
        self.client = client
        self.userID = userID
        self.decisions = decisions
        self.defaults = defaults
        syncAll = SyncAllModel(client: client, userID: userID, decisions: decisions, defaults: defaults, listingCache: listingCache)
    }

    /// Fetches albums, counts and version from the server in parallel, then refreshes local progress.
    /// Returns false if it was cancelled before it finished.
    @discardableResult
    func load() async -> Bool {
        isLoading = true
        // Leaving the screen cancels the load. That says nothing about the server, so it records no error and
        // doesn't count as loaded: the screen loads again when it comes back.
        var wasCancelled = false
        defer { isLoading = false; if !wasCancelled { hasLoaded = true } }

        AppLog.d("Home", "Loading user data and albums")
        let client = client
        // Counts match what the decks show (spec §3.7 quirk 2): with "Include external archives", "All"
        // and "Orphans" add the archived total, as on Android. Without it they count the timeline only.
        let includeArchived = defaults.object(forKey: Setting.Key.includeArchived) as? Bool ?? Setting.Default.includeArchived
        async let albumsResult = Result { try await client.getAllAlbums() }
        async let allResult = Result { try await Self.ownCount(includeArchived: includeArchived, client: client) }
        async let orphansResult = Result { try await Self.count(StatisticsSearch(isNotInAlbum: true), includeArchived: includeArchived, client: client) }
        async let duplicatesResult = Result { try await client.getAssetDuplicates().reduce(0) { $0 + $1.assets.count } }
        async let versionResult = Result { try await client.getServerVersion() }

        // A refresh keeps the counts on screen until the new ones are in; a first load shows the server's right away.
        var loadedAlbums: [Album]?
        switch await albumsResult {
        case .success(let loaded):
            AppLog.i("Home", "Raw album list retrieved: \(loaded.count)")
            loadedAlbums = loaded
            if albums.isEmpty { albums = loaded }
            errorMessage = nil
        case .failure(let error) where error is CancellationError:
            wasCancelled = true
            return false
        case .failure(let error):
            AppLog.e("Home", "Error during initial loading", error)
            errorMessage = await Self.message(for: error, client: client)
        }
        let (all, orphans, duplicates) = await (allResult, orphansResult, duplicatesResult)
        if Task.isCancelled {
            wasCancelled = true
            return false
        }
        counts = HomeSections.CollectionCounts(
            all: Self.value(of: all, failure: "Could not load the total asset count"),
            orphans: Self.value(of: orphans, failure: "Could not load the orphans count"),
            duplicates: Self.value(of: duplicates, failure: "Could not load the duplicates count")
        )
        serverVersion = try? await versionResult.get()
        await refreshProgress()

        // An album's count includes other users' photos and, without the setting, archived ones, neither of
        // which its deck shows.
        if let loadedAlbums {
            let refined = await Self.refineCounts(loadedAlbums, userID: userID, includeArchived: includeArchived, client: client)
            if Task.isCancelled {
                wasCancelled = true
                return false
            }
            albums = refined.albums
            for (albumID, isEmpty) in refined.nothingToSort {
                NothingToSort.set(isEmpty, albumID: albumID, userID: userID, defaults: defaults)
            }
            nothingToSort = NothingToSort.ids(userID: userID, defaults: defaults)
        }
        return true
    }

    /// A 403 means the API key lacks a permission: name the missing ones instead of showing "HTTP 403".
    private static func message(for error: Error, client: ImmichClient) async -> String {
        guard case ImmichError.http(status: 403, _) = error else { return error.localizedDescription }
        let missing = await client.missingPermissions()
        guard !missing.isEmpty else { return error.localizedDescription }
        return String(localized: "Your API key is missing these permissions: \(missing.formatted()). Add them to the key in Immich, then tap Try Again.")
    }

    /// The count, or nil with a warning logged, as Android's `AssetRepository` does.
    private static func value(of result: Result<Int, Error>, failure: String) -> Int? {
        switch result {
        case .success(let count): return count
        case .failure(let error):
            AppLog.w("AssetRepo", "\(failure): \(error.localizedDescription)")
            return nil
        }
    }

    /// Timeline photos matching `search`, plus archived ones when they're included (Android:
    /// `getTotalAssetCount`, `getOrphansCount`).
    private nonisolated static func count(_ search: StatisticsSearch, includeArchived: Bool, client: ImmichClient) async throws -> Int {
        let timeline: StatisticsSearch = {
            var timeline = search
            timeline.visibility = .timeline
            return timeline
        }()
        guard includeArchived else { return try await client.searchAssetStatistics(timeline) }
        let archive: StatisticsSearch = {
            var archive = search
            archive.visibility = .archive
            return archive
        }()
        async let timelineCount = client.searchAssetStatistics(timeline)
        async let archiveCount = client.searchAssetStatistics(archive)
        return try await timelineCount + archiveCount
    }

    /// The user's own photos in their library (Android's `getTotalAssetCount`). Falls back to every searchable
    /// photo, which includes partners' shared ones, if the server can't say (a key without `timeline.read`).
    private nonisolated static func ownCount(includeArchived: Bool, client: ImmichClient) async throws -> Int {
        do {
            return try await client.ownedAssetCount(visibility: includeArchived ? nil : .timeline)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            AppLog.w("AssetRepo", "Could not count the user's own assets: \(error.localizedDescription)")
            return try await count(StatisticsSearch(), includeArchived: includeArchived, client: client)
        }
    }

    /// Albums with their counts, and per album whether all its photos are someone else's (left out if unknown).
    nonisolated struct RefinedAlbums: Sendable {
        var albums: [Album]
        var nothingToSort: [String: Bool] = [:]
    }

    /// Android's `refineAlbumCounts`: each album counts only the photos the user owns, and archived ones only with
    /// the setting, 15 requests at a time. Shared albums would otherwise never be finished.
    nonisolated static func refineCounts(_ albums: [Album], userID: String, includeArchived: Bool, client: ImmichClient) async -> RefinedAlbums {
        await withTaskGroup(of: (Int, Int, Bool?).self) { group in
            var refined = RefinedAlbums(albums: albums)
            var next = 0
            func addNext() {
                guard next < albums.count else { return }
                let index = next
                let album = albums[index]
                next += 1
                group.addTask {
                    let (count, nothingToSort) = await refinedCount(of: album, userID: userID, includeArchived: includeArchived, client: client)
                    return (index, count, nothingToSort)
                }
            }
            for _ in 0..<15 { addNext() }
            for await (index, count, nothingToSort) in group {
                refined.albums[index].assetCount = count
                if let nothingToSort { refined.nothingToSort[albums[index].id] = nothingToSort }
                addNext()
            }
            return refined
        }
    }

    /// One album's count of the user's own photos, and whether it has none at all (nil: unknown). If the server
    /// can't say, the album's count less its archived photos, as before.
    private nonisolated static func refinedCount(of album: Album, userID: String, includeArchived: Bool, client: ImmichClient) async -> (Int, Bool?) {
        guard album.assetCount > 0 else { return (album.assetCount, nil) }
        do {
            let count = try await client.ownedAssetCount(albumID: album.id, userID: userID, visibility: includeArchived ? nil : .timeline)
            // With archived photos left out, 0 can also mean all of the user's photos are archived.
            guard count == 0 else { return (count, false) }
            guard !includeArchived else { return (0, true) }
            return (0, try await client.ownedAssetCount(albumID: album.id, userID: userID) == 0)
        } catch {
            AppLog.w("AlbumRepository", "Could not count the user's own photos in album \(album.id): \(error.localizedDescription)")
            guard !includeArchived else { return (album.assetCount, nil) }
            let archived = (try? await client.searchAssetStatistics(StatisticsSearch(albumIds: [album.id], visibility: .archive))) ?? 0
            return (max(album.assetCount - archived, 0), nil)
        }
    }

    /// Something opened from Home changed what the server counts.
    func noteServerChange() { serverChanged = true }

    /// A deck's apply started or ended. It can end while Home is showing, so the counts to apply are read again.
    func noteDeckApplying(_ isApplying: Bool) {
        syncAll.noteDeckApplying(isApplying)
        if !isApplying { Task { await refreshProgress() } }
    }

    /// After "Sync all": everything is loaded again if the server's counts changed (Android's `refreshAlbums`),
    /// otherwise only the local progress.
    func refresh(after syncAll: SyncAllModel.Result) async {
        if syncAll.changedServer {
            await load()
        } else {
            await refreshProgress()
        }
    }

    /// Called when Home reappears: loads everything again if the server changed meanwhile (Android 013ee76),
    /// so an album finished with deletions doesn't stay "In progress" until a manual refresh. Otherwise only
    /// the local progress is read again.
    func refreshAfterReturning() async {
        if serverChanged, hasLoaded {
            serverChanged = false
            // Left again before it finished: still out of date.
            if await !load() { serverChanged = true }
        } else {
            await refreshProgress()
        }
    }

    /// Re-reads local decision counts whenever the home screen reappears. The read runs off the main actor:
    /// with tens of thousands of decisions it takes about half a second.
    func refreshProgress() async {
        nothingToSort = NothingToSort.ids(userID: userID, defaults: defaults)
        guard let byAlbum = try? await decisions.progressByAlbumInBackground(userID: userID) else { return }
        progress = byAlbum
        // Every decision belongs to exactly one album, so the albums add up to the totals.
        totalProgress = byAlbum.values.reduce(into: AlbumProgress()) { total, album in
            total.decided += album.decided
            total.unsynced += album.unsynced
        }
    }

    nonisolated static func message(for result: AndroidBackup.Result, userID: String) -> String {
        let mine = result.decisionsByUser[userID] ?? 0
        let others = result.totalDecisions - mine
        var lines = [String(localized: "Imported \(mine) decisions for this account.")]
        if others > 0 {
            lines.append(String(localized: "\(others) more belong to other accounts and will appear when you sign in to them."))
        }
        if mine == 0, others > 0 {
            lines.append(String(localized: "None were for this account. Check you're signed in to the same server and user as on Android."))
        }
        if result.historyImported > 0 {
            lines.append(String(localized: "Added \(result.historyImported) past apply sessions to your history."))
        }
        if result.unreadableDecisions > 0 {
            lines.append(String(localized: "Skipped \(result.unreadableDecisions) rows that couldn't be read."))
        }
        return lines.joined(separator: "\n")
    }

    func sections(query: String) -> HomeSections {
        HomeSections.make(albums: albums, counts: counts, progress: progress, totalProgress: totalProgress, nothingToSort: nothingToSort, names: Self.name(for:), query: query)
    }

    nonisolated static func name(for kind: HomeEntry.Kind) -> String {
        switch kind {
        case .all: String(localized: "All Photos")
        case .orphans: String(localized: "Not in Any Album")
        case .duplicates: String(localized: "Duplicates")
        case .album: ""
        }
    }
}

private extension Result where Failure == Error {
    /// `Result(catching:)` for async work, so parallel `async let` calls can fail independently.
    init(_ body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
