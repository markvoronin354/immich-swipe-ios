import Foundation
import Observation

/// Drives one swipe deck: loads the photos page by page, keeps them sorted, and saves each decision.
///
/// Decisions are stored locally only. Nothing reaches the server until "Apply changes".
@Observable
final class DeckModel {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    private(set) var deck = Deck()
    private(set) var phase = Phase.loading
    /// True while later pages are still arriving. The deck is usable before this finishes.
    private(set) var isLoadingMore = false
    /// Total from the server's statistics, which is accurate even before every page has loaded. Photos
    /// owned by other users are left out of it, as they are left out of the deck.
    private(set) var serverTotal: Int?
    /// Assets fetched so far in this sync, held back or not, for the loader's "x / y".
    private(set) var syncedCount = 0
    /// Set when saving to the local database fails, so the user knows a decision may not stick.
    private(set) var saveError: String?
    /// Set by the screen while its tutorial is due or showing. Paging then waits after the first photos land, so
    /// the deck isn't reshuffled behind the tutorial, as on Android (spec §4.4).
    var isPagingHeld = false

    private(set) var sortOrder: DeckSortOrder

    let title: String
    let source: DeckSource
    let client: ImmichClient
    private let userID: String
    private let decisions: DecisionStore
    private let shuffleSeed: Int64
    private let photoSaver: PhotoSaving
    private let listingCache: AssetListCache
    private let defaults: UserDefaults

    /// Everything stored for this user, read once when the deck opens.
    private var stored: [String: StoredDecision] = [:]
    /// Every asset loaded so far, in arrival order. The deck holds the sorted copy.
    private var loaded: [Asset] = [] { didSet { pileVersion += 1 } }
    /// Position of each asset in `loaded`.
    private var loadedIndex: [String: Int] = [:]
    /// Bumped whenever the pile changes, so a sort that started before the change is redone.
    private var pileVersion = 0
    /// Photos in this album that belong to other users (shared albums, partner libraries). Immich won't let
    /// this user change them, so they are left out of the deck instead of failing when changes are applied.
    private var foreignIDs: Set<String> = []
    /// Hidden assets are the motion clips of live photos, which the photo already plays. They're left out
    /// of the deck, and off its total like the foreign ones.
    private var hiddenIDs: Set<String> = []
    /// The server's own total, which counts those photos too.
    private var reportedTotal = 0
    /// Whether `serverTotal` comes from the last complete load, which later pages can't improve on.
    private var usesSyncedTotal = false
    /// Deleted or locked by "Apply changes". Pages already in flight predate that, so they're filtered out.
    private var removedIDs: Set<String> = []
    /// Saved photos with a decision still to apply that the server no longer listed after a complete pass.
    /// Whether they are gone for good is checked once the deck is ready.
    private var stalePendingIDs: Set<String> = []
    /// As on Android: while only the saved listing is showing, or after the sort order changes, the deck
    /// lands on the first undecided card. The first page from the server, or a swipe, ends that. After
    /// that the current card stays put, so a page loading in the background never swaps the photo out.
    private var pendingJump = true

    static let sortOrderKey = "sort_order"
    /// Albums last added to, most recent first, comma-separated as on Android.
    static let recentAlbumIDsKey = "recent_album_ids"
    private static let maxRecentAlbums = 50
    /// Android stops paging past this many assets.
    private static let maxListingSize = 500_000

    init(title: String, source: DeckSource, client: ImmichClient, userID: String, decisions: DecisionStore, shuffleSeed: Int64, defaults: UserDefaults = .standard, photoSaver: PhotoSaving? = nil, listingCache: AssetListCache = .shared) {
        self.title = title
        self.source = source
        self.client = client
        self.userID = userID
        self.decisions = decisions
        self.shuffleSeed = shuffleSeed
        self.photoSaver = photoSaver ?? PhotoLibrarySaver()
        self.listingCache = listingCache
        self.defaults = defaults
        sortOrder = defaults.string(forKey: Self.sortOrderKey).flatMap(DeckSortOrder.init(rawValue:)) ?? .default
        includeArchived = defaults.object(forKey: Setting.Key.includeArchived) as? Bool ?? Setting.Default.includeArchived
    }

    /// "Include external archives", read when the deck opens.
    private let includeArchived: Bool

    /// Called after the deck changed what the server counts (photos trashed, archived, locked or added to an
    /// album), so Home can load its counts again instead of keeping the old ones until a refresh.
    @ObservationIgnored var onServerChange: (() -> Void)?
    /// Called when an apply starts and ends. It carries on after the deck closes, so Home holds back "Sync all",
    /// which would send the same decisions again, until it's done.
    @ObservationIgnored var onApplyingChange: ((Bool) -> Void)?

    /// The saved listing for this deck. Timeline-only listings are kept apart, so turning the setting
    /// on or off never starts from a listing with the wrong photos in it.
    private var listingID: String { includeArchived ? source.albumID : "\(source.albumID)-timeline" }

    // MARK: Counts

    /// The best known size of the deck: the server's total, or what has loaded if that's larger.
    var total: Int { max(serverTotal ?? 0, deck.assets.count) }
    var decidedCount: Int { deck.decidedCount }
    var progress: Double { total > 0 ? Double(min(decidedCount, total)) / Double(total) : 0 }

    // MARK: Loading

    /// Loads the deck. Call from `.task`, so leaving the screen cancels paging.
    func load() async {
        phase = .loading
        pendingJump = true
        syncedCount = 0
        foreignIDs = []
        hiddenIDs = []
        stalePendingIDs = []
        // The saved listing and the stored decisions both take a while with a large library, so they're
        // read side by side, off the main actor. Duplicates have no saved listing; that read finds no file.
        let (cache, user, listing) = (listingCache, userID, listingID)
        async let savedListing = cache.assets(userID: user, albumID: listing)
        async let savedSyncState = cache.syncState(userID: user, albumID: listing)
        stored = (try? await decisions.allDecisionsInBackground(userID: userID)) ?? [:]
        syncedIDs = Set(stored.filter { $0.value.isSynced }.keys)
        // Favourites and rotations still to send, from this deck or another one, so they aren't lost on leaving.
        let edits = (try? await decisions.pendingEditsInBackground(userID: userID)) ?? PendingEdits()
        favoriteOverrides = edits.favorites
        rotations = edits.rotations

        do {
            if let first = source.firstSearch(order: sortOrder, includeArchived: includeArchived) {
                try await loadListing(startingWith: first, cached: await savedListing, syncState: await savedSyncState)
                dropPendingDecisionsOnForeignPhotos()
                recordNothingToSort()
            } else {
                let groups = try await client.getAssetDuplicates()
                let assets = DeckSource.flatten(groups)
                serverTotal = assets.count
                await receive(assets, fromServer: true)
            }
            phase = .ready
            await dropPendingDecisionsOnVanishedPhotos()
        } catch is CancellationError {
            // Left the screen; nothing to report.
        } catch {
            AppLog.e("Swipe", "Error loading album", error)
            if deck.assets.isEmpty {
                phase = .failed(error.localizedDescription)
            } else {
                // A later page failed. Keep what loaded so the user can carry on.
                phase = .ready
            }
        }
        isLoadingMore = false
        lastSort = nil
    }

    /// Port of Android's `AssetRepository.getAssetsByAlbum` (spec §3.5).
    /// `cached` is the listing saved last time and `syncState` what its last complete load found, both already
    /// read by `load()`.
    private func loadListing(startingWith first: MetadataSearch, cached: [Asset], syncState: AssetListCache.SyncState?) async throws {
        // 1. Show the listing saved last time right away, sorted. The server may still change it.
        if !cached.isEmpty {
            isLoadingMore = true
            await receive(cached, fromServer: false)
            try await waitWhilePagingHeld()
        }

        // 2. The statistics total is more reliable than the search total, so the larger one wins.
        async let statistics = try? client.searchAssetStatistics(first.statistics)
        let firstPage = try await client.searchAssets(first)
        try Task.checkCancellation()
        let statisticsTotal = await statistics
        reportedTotal = max(statisticsTotal ?? 0, firstPage.total)
        // Without the statistics (a key lacking `asset.statistics`), a newer server's search total is only the
        // page's own size, which says nothing about the album, so the last load's state can't be compared with it.
        let trustedSyncState = statisticsTotal == nil ? nil : syncState
        usesSyncedTotal = trustedSyncState != nil
        let firstItems = owned(firstPage.items)
        // The server also counts other users' photos and hidden clips, which are skipped. Page 1 only shows those
        // on it, so this is an estimate. The last complete load's count, moved by however much the server's
        // changed since, is closer (Android c35554e).
        let pageOneEstimate = max(reportedTotal - foreignIDs.count - hiddenIDs.count, 0)
        let total = trustedSyncState.map { max($0.ownedCount + reportedTotal - $0.rawServerTotal, 0) } ?? pageOneEstimate
        serverTotal = total

        // 3. With several pages, a saved listing that matches the server and its first page is up to date, so
        //    the other pages aren't fetched again. After a complete load, "matches" means the server's count
        //    hasn't changed and nothing was dropped from the listing since.
        let expectedCount = trustedSyncState.map { $0.rawServerTotal == reportedTotal ? $0.ownedCount : -1 } ?? pageOneEstimate
        if first.next(after: firstPage) != nil, Self.isComplete(cached, count: expectedCount, firstPage: firstItems, order: first.order) {
            await receive(firstItems, fromServer: true)
            serverTotal = cached.count
            return
        }

        // 4. Otherwise page through everything. Saved assets the server no longer returned are dropped
        //    only after a complete pass: a partial one just hasn't reached them yet.
        var completedPass = false
        do {
            if let fetched = try await syncPages(startingWith: first, firstPage: firstPage) {
                completedPass = !fetched.isEmpty || cached.isEmpty
                if fetched.count < total {
                    AppLog.w("AssetRepo", "Sync finished but only fetched \(fetched.count) / \(total). Server might be hiding some items.")
                }
                let stale = Set(loaded.map(\.id)).subtracting(fetched)
                if !stale.isEmpty {
                    stalePendingIDs = stale.filter {
                        (deck.decision(for: $0) != nil && !syncedIDs.contains($0)) || favoriteOverrides[$0] != nil || rotations[$0] != nil
                    }
                    removeFromPile(stale)
                    await resort()
                    // Without a card here, their decisions and undo steps would act on nothing visible.
                    // The stored decisions stay: another deck may still list the photo.
                    deck.removeAssets(stale)
                }
            }
        } catch {
            await listingCache.save(loaded, userID: userID, albumID: listingID)
            throw error
        }
        await listingCache.save(loaded, userID: userID, albumID: listingID)
        // After a complete pass the listing holds exactly the photos to sort: that's the total, and it's kept
        // with the server's raw count so the next visit can trust the listing. An empty pass dropped nothing
        // from it, so it can't vouch for it.
        if completedPass {
            serverTotal = loaded.count
            if statisticsTotal != nil {
                await listingCache.saveSyncState(.init(rawServerTotal: reportedTotal, ownedCount: loaded.count), userID: userID, albumID: listingID)
            }
        }
    }

    /// Pages through the search, sorting each page into the deck as it lands. As on Android, that only
    /// happens for a date order: pages arrive by date, so for any other order each one would reshuffle
    /// the deck. Those pages are held back and added together at the end, or when a page fails.
    /// Returns the IDs the server sent after a complete pass, or nil if it stopped early.
    private func syncPages(startingWith first: MetadataSearch, firstPage: SearchPage) async throws -> Set<String>? {
        var request = first
        var page = firstPage
        var fetched: Set<String> = []
        var held: [Asset] = []
        var heldIDs: Set<String> = []
        // Held assets the pile doesn't have yet; the rest replace a saved copy.
        var heldNewCount = 0

        /// Adds this page, and any held back before it, to the deck.
        func receiveHeld(and items: [Asset]) async {
            await receive(held + items, fromServer: true)
            held = []
            heldIDs = []
            heldNewCount = 0
            syncedCount = loaded.count
        }

        do {
            while true {
                let items = owned(page.items)
                fetched.formUnion(items.map(\.id))
                var next = request.next(after: page)
                if next != nil, request.order != sortOrder.searchDirection, let restart = source.firstSearch(order: sortOrder, includeArchived: includeArchived) {
                    // The sort direction changed mid-load. Like Android, start over so the photos that now
                    // come first arrive first. Loaded photos are kept, and the new pass must be complete on its own.
                    next = restart
                    fetched = []
                }
                isLoadingMore = next != nil
                guard let next else {
                    await receiveHeld(and: items)
                    return fetched
                }
                // The next page downloads while this one is sorted in.
                async let following = client.searchAssets(next)
                if Self.showsPagesAsTheyLand(sortOrder) {
                    await receiveHeld(and: items)
                    try await waitWhilePagingHeld()
                } else {
                    for asset in items where heldIDs.insert(asset.id).inserted {
                        held.append(asset)
                        if loadedIndex[asset.id] == nil { heldNewCount += 1 }
                    }
                }
                syncedCount = loaded.count + heldNewCount
                guard syncedCount <= Self.maxListingSize else {
                    await receiveHeld(and: [])
                    return nil
                }
                request = next
                page = try await following
                try Task.checkCancellation()
            }
        } catch let error as CancellationError {
            throw error
        } catch {
            // Android stops at a failed page and still shows everything fetched before it.
            AppLog.e("AssetRepo", "Error page sync: \(error.localizedDescription)")
            await receiveHeld(and: [])
            throw error
        }
    }

    /// Waits out a tutorial, but only while the deck has a card for it to point at. With none it never starts,
    /// and paging would wait forever.
    private func waitWhilePagingHeld() async throws {
        while isPagingHeld, deck.current != nil {
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    /// The photos this user owns. The others are remembered, and take themselves off the deck's total.
    private func owned(_ assets: [Asset]) -> [Asset] {
        let user = userID
        let mine = assets.filter { $0.ownerId == user }
        let visible = mine.filter { $0.visibility != .hidden }
        if mine.count != assets.count || visible.count != mine.count {
            foreignIDs.formUnion(assets.filter { $0.ownerId != user }.map(\.id))
            hiddenIDs.formUnion(mine.filter { $0.visibility == .hidden }.map(\.id))
            // The last complete load's count is better than this estimate, which only knows the pages seen so far.
            if !usesSyncedTotal { serverTotal = max(reportedTotal - foreignIDs.count - hiddenIDs.count, 0) }
        }
        return visible
    }

    /// Home lists an album with none of this user's photos as having nothing to sort. Only a finished load
    /// from the server can say so, so a failed or cancelled one leaves the last answer alone.
    private func recordNothingToSort() {
        guard case .album(let id) = source else { return }
        if deck.assets.isEmpty, !foreignIDs.isEmpty {
            NothingToSort.set(true, albumID: id, userID: userID, defaults: defaults)
        } else if !deck.assets.isEmpty {
            NothingToSort.set(false, albumID: id, userID: userID, defaults: defaults)
        }
    }

    /// A decision made on another user's photo before it was skipped could never be applied, so it would
    /// stay pending for good.
    private func dropPendingDecisionsOnForeignPhotos() {
        guard !foreignIDs.isEmpty else { return }
        AppLog.i("AssetRepo", "Skipped \(foreignIDs.count) assets owned by other users in \(source.albumID)")
        let stuck = foreignIDs.filter { stored[$0]?.isSynced == false }
        guard !stuck.isEmpty else { return }
        do {
            try decisions.remove(assetIDs: stuck, userID: userID)
        } catch {
            AppLog.w("SwipeViewModel", "Could not drop pending decisions on skipped photos: \(error.localizedDescription)")
        }
    }

    /// A decision still to apply on a photo that has since left the server (deleted or locked elsewhere) could
    /// never be applied, so it would stay pending for good. The server is asked rather than assuming the photo
    /// is gone: it may only have left this listing (taken out of an album, say), and another deck can still
    /// apply the decision then. Only a clear "not found" or a trashed photo counts; an unreachable server
    /// leaves the decision for the next time the deck opens.
    private func dropPendingDecisionsOnVanishedPhotos() async {
        let candidates = stalePendingIDs
        stalePendingIDs = []
        var gone: Set<String> = []
        for id in candidates {
            guard !Task.isCancelled else { break }
            do {
                if try await client.getAssetInfo(id: id).isTrashed { gone.insert(id) }
            } catch ImmichError.http(let status, _) where [400, 403, 404].contains(status) {
                // Immich answers 400 "Not found or no asset.read access" for a photo that no longer exists.
                gone.insert(id)
            } catch {
                AppLog.w("AssetRepo", "Could not check whether \(id) is still on the server: \(error.localizedDescription)")
                break
            }
        }
        guard !gone.isEmpty else { return }
        AppLog.i("AssetRepo", "Dropping pending decisions on \(gone.count) photos gone from the server in \(source.albumID)")
        do {
            try decisions.remove(assetIDs: gone, userID: userID)
        } catch {
            AppLog.w("SwipeViewModel", "Could not drop pending decisions on photos gone from the server: \(error.localizedDescription)")
            return
        }
        for id in gone {
            stored[id] = nil
            favoriteOverrides[id] = nil
            rotations[id] = nil
        }
        do {
            try decisions.removePendingEdits(assetIDs: gone, userID: userID)
        } catch {
            AppLog.w("SwipeViewModel", "Could not drop pending edits on photos gone from the server: \(error.localizedDescription)")
        }
    }

    /// Only the date orders match the order pages come from the server in.
    private nonisolated static func showsPagesAsTheyLand(_ order: DeckSortOrder) -> Bool {
        order == .chronologicalDescending || order == .chronologicalAscending
    }

    /// Spec §3.5 step 5: the saved listing has the expected number of photos, and the first page has nothing
    /// new or missing. The page is compared with the saved assets that come before its last one in
    /// the server's own order (creation date), so the check holds whatever order the deck is sorted in.
    private nonisolated static func isComplete(_ cached: [Asset], count: Int, firstPage: [Asset], order: MetadataSearch.SortDirection?) -> Bool {
        guard count > 0, cached.count == count, let last = firstPage.last?.fileCreatedAt else { return false }
        let pageIDs = Set(firstPage.map(\.id))
        guard pageIDs.isSubset(of: cached.map(\.id)) else { return false }
        return cached.allSatisfy { asset in
            let isAhead = order == .asc ? asset.fileCreatedAt < last : asset.fileCreatedAt > last
            return !isAhead || pageIDs.contains(asset.id)
        }
    }

    /// Adds assets to the pile, re-sorts all of it, and picks up stored decisions for the new ones.
    /// An asset already in the pile is replaced, so one from the saved listing gets the server's latest.
    private func receive(_ items: [Asset], fromServer: Bool) async {
        var change = PileChange(since: pileVersion)
        // Where each asset new to the pile sits in `change.added`, for an asset sent twice in one batch.
        var addedPositions: [String: Int] = [:]
        for asset in items where !removedIDs.contains(asset.id) {
            if let index = loadedIndex[asset.id] {
                if let position = addedPositions[asset.id] {
                    change.added[position] = asset
                } else {
                    // A photo that moves in the order can't be merged; the whole pile is sorted again instead.
                    if loaded[index].effectiveDate != asset.effectiveDate { change.keepsOrder = false }
                    change.replaced[asset.id] = asset
                }
                loaded[index] = asset
            } else {
                loadedIndex[asset.id] = loaded.count
                loaded.append(asset)
                addedPositions[asset.id] = change.added.count
                change.added.append(asset)
            }
        }
        await resort(change)
        if fromServer {
            pendingJump = false
            dropFavoritesTheServerAlreadyHas(items)
        }
        mergeStoredDecisions(for: change.added.map(\.id))
    }

    /// What one `receive` did to the pile, so its assets can be merged into the last sort.
    private nonisolated struct PileChange: Sendable {
        /// `pileVersion` before the change.
        let since: Int
        /// New to the pile, in the order they arrived.
        var added: [Asset] = []
        /// Already in the pile, replaced by the server's copy.
        var replaced: [String: Asset] = [:]
        /// False once a replaced asset's date changed, which can move it in the order.
        var keepsOrder = true
    }

    /// The pile as last sorted while loading, with the `pileVersion` and order it was sorted at. Kept only
    /// during a load, so the deck doesn't hold a second copy of a large pile once it's done.
    private var lastSort: (version: Int, order: DeckSortOrder, assets: [Asset])?

    /// Sorts the whole pile and shows it. A sort that the pile or the order changed under is redone,
    /// as Android cancels an outdated sort, so a stale result never overwrites a newer one.
    ///
    /// With `change`, when the last sort is of the pile just before it and nothing in it moves, the change
    /// is merged into that sort instead. The order is the same; the time is a fraction, which matters when
    /// a large library's pages are each sorted in as they land.
    ///
    /// With `fades`, a card this takes off the top fades out.
    private func resort(_ change: PileChange? = nil, fades: Bool = false) async {
        var change = change
        while true {
            let version = pileVersion
            let order = sortOrder
            let ordered: [Asset]
            if !source.supportsSorting {
                ordered = loaded
            } else if let change, change.keepsOrder, let last = lastSort, last.version == change.since, last.order == order,
                      let merged = await Self.merged(change, into: last.assets, by: order, seed: shuffleSeed) {
                ordered = merged
            } else {
                ordered = await Self.sorted(loaded, by: order, seed: shuffleSeed)
            }
            guard version == pileVersion, order == sortOrder else {
                // The pile changed again while this ran, so the change no longer describes it.
                change = nil
                continue
            }
            lastSort = phase == .loading && source.supportsSorting ? (version, order, ordered) : nil
            let before = deck.current
            deck.replaceAssets(ordered, keepPosition: !pendingJump)
            if fades, let before, let current = deck.current, before.id != current.id { outgoingCard = before }
            return
        }
    }

    private func removeFromPile(_ ids: Set<String>) {
        loaded.removeAll { ids.contains($0.id) }
        loadedIndex = Dictionary(uniqueKeysWithValues: loaded.enumerated().map { ($1.id, $0) })
    }

    /// Fetches the current card's full details, as Android does, so a photo from the saved listing
    /// shows the server's latest state. Failures are ignored; the card just keeps what it has.
    func loadCurrentDetails() async {
        guard let id = deck.current?.id,
              let detail = try? await client.getAssetInfo(id: id),
              detail.id == id,
              let index = loadedIndex[id],
              loaded[index] != detail else { return }
        loaded[index] = detail
        deck.updateAssets { if $0.id == id { $0 = detail } }
    }

    /// Saves the description on the server, then shows it on the card, as on Android (`saveDescription`).
    func saveDescription(_ description: String, for assetID: String) async throws {
        do {
            try await client.updateAsset(id: assetID, description: description)
        } catch {
            AppLog.e("AssetRepo", "Failed to update description of asset \(assetID): \(error.localizedDescription)", error)
            throw error
        }
        let apply: (inout Asset) -> Void = { asset in
            guard asset.id == assetID else { return }
            var exif = asset.exifInfo ?? ExifInfo()
            exif.description = description
            asset.exifInfo = exif
        }
        if let index = loadedIndex[assetID] { apply(&loaded[index]) }
        deck.updateAssets(apply)
    }

    /// Sets the star rating on the server right away, as on Android (`rateCurrentAsset`): like adding to an
    /// album it isn't a decision to review, and nothing is lost by sending it. The deck's copy takes it too, so
    /// the details panel shows it without a reload.
    func rate(_ asset: Asset, stars: Int) async throws {
        try await client.updateAssets(ids: [asset.id], rating: stars)
        let apply: (inout Asset) -> Void = { copy in
            guard copy.id == asset.id else { return }
            var exif = copy.exifInfo ?? ExifInfo()
            exif.rating = stars
            copy.exifInfo = exif
        }
        if let index = loadedIndex[asset.id] { apply(&loaded[index]) }
        deck.updateAssets(apply)
    }

    /// Stored decisions that apply here: made for an asset in this deck, wherever they were made.
    private func mergeStoredDecisions(for assetIDs: [String]) {
        var relevant: [String: SwipeDecision] = [:]
        var unsynced: [(id: String, at: Date)] = []
        for id in assetIDs {
            guard let decision = stored[id] else { continue }
            relevant[id] = decision.decision
            if !decision.isSynced { unsynced.append((id, decision.createdAt)) }
        }
        guard !relevant.isEmpty else { return }
        // Unsynced decisions from earlier sessions can still be undone, oldest first.
        deck.mergeStoredDecisions(relevant, unsyncedHistory: unsynced.sorted { $0.at < $1.at }.map(\.id))
    }

    /// Sorting runs off the main actor so the UI stays responsive with large libraries.
    @concurrent
    private nonisolated static func sorted(_ assets: [Asset], by order: DeckSortOrder, seed: Int64) async -> [Asset] {
        order.sorted(assets, seed: seed)
    }

    /// The last sort with the server's copies of replaced assets swapped in and the new ones merged, off the
    /// main actor. Nil for an order that can't merge.
    @concurrent
    private nonisolated static func merged(_ change: PileChange, into sorted: [Asset], by order: DeckSortOrder, seed: Int64) async -> [Asset]? {
        let refreshed = change.replaced.isEmpty ? sorted : sorted.map { change.replaced[$0.id] ?? $0 }
        return order.merging(change.added, into: refreshed, seed: seed)
    }

    // MARK: Sorting

    func setSortOrder(_ order: DeckSortOrder) async {
        if order == sortOrder || !source.supportsSorting {
            // Re-picking the current order jumps back to the first undecided card.
            deck.replaceAssets(deck.assets, keepPosition: false)
            return
        }
        sortOrder = order
        defaults.set(order.rawValue, forKey: Self.sortOrderKey)
        // The deck jumps to the first undecided card now, and again when the next page lands.
        pendingJump = true
        await resort(fades: true)
    }

    /// The card that was on top before the order changed, while it fades out over the new one (Android's
    /// `ResortFade`). Swipes, undo, jumps and pages landing don't set it.
    private(set) var outgoingCard: Asset?

    func outgoingCardFaded() { outgoingCard = nil }

    // MARK: Deciding

    func decide(_ decision: SwipeDecision) {
        let undecidedBefore = deck.undecidedCount
        guard let asset = deck.decideCurrent(decision) else { return }
        hasJustFinished = AlbumFinishedSummary.finishesDeck(
            undecidedBefore: undecidedBefore,
            undecidedAfter: deck.undecidedCount,
            isListingComplete: phase != .loading && !isLoadingMore
        )
        AppLog.d("SwipeViewModel", "Swiped asset \(asset.id): \(decision)")
        swipeFavorites[asset.id] = nil
        pendingJump = false
        lastOutcome = nil
        syncedIDs.remove(asset.id) // a new decision is waiting to be applied, even if the old one was
        persist {
            try decisions.save(decision, assetID: asset.id, albumID: source.albumID, userID: userID, fileSize: asset.fileSize)
        }
    }

    /// Carries out what a swipe is set to do (Android's `performSwipeAction`).
    func swipe(_ action: SwipeAction) {
        switch action {
        case .keep, .delete, .archive, .lock:
            if let decision = action.decision { decide(decision) }
        case .undo:
            undo()
        case .details:
            // The panel belongs to the card, which opens it itself.
            break
        case .album, .rating:
            // The picker, and the strip the card is dropped on, belong to the view. Dropping the card on an
            // album or a star keeps it.
            break
        case .favorite:
            guard let asset = deck.current else { return }
            // Sets rather than toggles, so swiping a photo that is already a favourite doesn't take it away.
            let newlyFavorited = !isFavorite(asset)
            let before = favoriteOverrides[asset.id]
            if newlyFavorited { toggleFavoriteForCurrent() }
            decide(.keep)
            if newlyFavorited { swipeFavorites[asset.id] = .some(before) }
        }
    }

    /// Carries out a swipe on the photo it was started on. A page landing while the card flies off can
    /// make another photo current (say, a newer one sorted in ahead), and the swipe must not land on that
    /// one instead. Does nothing if the photo has left the deck meanwhile.
    func swipe(_ action: SwipeAction, on assetID: String) {
        guard makeCurrent(assetID) else { return }
        swipe(action)
    }

    /// Records a decision for the photo a sheet was opened for, for the same reason `swipe(_:on:)` exists.
    /// Returns false, recording nothing, if the photo has left the deck meanwhile.
    @discardableResult
    func decide(_ decision: SwipeDecision, on assetID: String) -> Bool {
        guard makeCurrent(assetID) else { return false }
        decide(decision)
        return true
    }

    /// Brings the photo to the front, unless it has left the deck.
    private func makeCurrent(_ assetID: String) -> Bool {
        if deck.current?.id == assetID { return true }
        guard let index = deck.assets.firstIndex(where: { $0.id == assetID }) else { return false }
        deck.move(to: index)
        return true
    }

    /// Set by the swipe that sorts the deck's last photo, until the finished screen has started its celebration
    /// (`hasJustFinishedAlbum`). Opening a sorted deck leaves it off, so that shows the end state. So does sorting
    /// every photo loaded while more pages are still coming: the album isn't really finished.
    private(set) var hasJustFinished = false

    /// The finished screen has started its celebration, so coming back to it shows the end state
    /// (`onFinishedAlbumShown`).
    func finishedCelebrationShown() { hasJustFinished = false }

    func undo() {
        guard let assetID = deck.undo() else { return }
        hasJustFinished = false
        lastOutcome = nil
        undoSwipeFavorite(assetID)
        persist { try decisions.remove(assetIDs: [assetID], userID: userID) }
    }

    /// Photos a Favorite swipe favourited, with the favourite override they had before (nil: none), so undoing
    /// the swipe can take the heart back, as on Android.
    private var swipeFavorites: [String: Bool?] = [:]

    private func undoSwipeFavorite(_ assetID: String) {
        guard let before = swipeFavorites.removeValue(forKey: assetID) else { return }
        setFavoriteOverride(before, for: assetID)
    }

    /// Forgets every decision for the photos in this deck.
    func resetDecisions() {
        let ids = Set(deck.assets.map(\.id))
        deck.reset()
        hasJustFinished = false
        swipeFavorites = [:]
        lastOutcome = nil
        persist { try decisions.removeAll(userID: userID, albumID: source.albumID, albumAssetIDs: ids) }
        for id in ids { stored[id] = nil }
        syncedIDs.subtract(ids)
    }

    private func persist(_ write: () throws -> Void) {
        do {
            try write()
            saveError = nil
        } catch {
            AppLog.e("SwipeViewModel", "Error saving decisions", error)
            saveError = error.localizedDescription
        }
    }

    // MARK: Favourites, rotation and navigation

    /// Favourite and rotation changes stay on the device until "Apply changes", like decisions.
    private(set) var favoriteOverrides: [String: Bool] = [:]
    private(set) var rotations: [String: Int] = [:]
    /// Rotations the server now has but whose new images it hasn't made yet, so the old image is still turned
    /// by hand. Not part of the next apply: the photo counts as edited already.
    private var rotationsSettling: [String: Int] = [:]
    /// How often, and for how long, to ask the server whether a rotated photo's new images are ready.
    @ObservationIgnored var regenerationPolling = RegenerationPolling()

    struct RegenerationPolling: Sendable {
        var interval: Duration = .seconds(1.5)
        var timeout: Duration = .seconds(60)
    }

    func isFavorite(_ asset: Asset) -> Bool { favoriteOverrides[asset.id] ?? asset.isFavorite }

    func toggleFavoriteForCurrent() {
        guard let asset = deck.current else { return }
        let newValue = !isFavorite(asset)
        lastOutcome = nil
        // Setting it back to what the server has means there's nothing to send.
        setFavoriteOverride(newValue == asset.isFavorite ? nil : newValue, for: asset.id)
    }

    /// Changes a favourite still to send, here and in the store.
    private func setFavoriteOverride(_ value: Bool?, for assetID: String) {
        favoriteOverrides[assetID] = value
        persist { try decisions.setPendingFavorite(value, assetID: assetID, albumID: source.albumID, userID: userID) }
    }

    /// Changes a rotation still to send, here and in the store.
    private func setRotation(_ angle: Int?, for assetID: String) {
        rotations[assetID] = angle
        persist { try decisions.setPendingRotation(angle, assetID: assetID, albumID: source.albumID, userID: userID) }
    }

    /// A favourite saved earlier may already be on the server, set there from Immich itself, say. Then
    /// there's nothing left to send for it. Only for photos fresh from the server: the saved listing may be
    /// out of date. Not while applying, when the server may just have been told otherwise.
    private func dropFavoritesTheServerAlreadyHas(_ fetched: [Asset]) {
        guard !favoriteOverrides.isEmpty, !isApplying else { return }
        for asset in fetched where favoriteOverrides[asset.id] == asset.isFavorite {
            setFavoriteOverride(nil, for: asset.id)
        }
    }

    /// How far the photo is turned on screen.
    func rotation(of asset: Asset) -> Int { ((rotations[asset.id] ?? 0) + (rotationsSettling[asset.id] ?? 0)) % 360 }

    func rotateCurrent() {
        guard let asset = deck.current else { return }
        let next = ((rotations[asset.id] ?? 0) + 90) % 360
        lastOutcome = nil
        setRotation(next == 0 ? nil : next, for: asset.id)
    }

    func move(to index: Int) { deck.move(to: index) }

    func move(toAssetID id: String) {
        if let index = deck.assets.firstIndex(where: { $0.id == id }) { deck.move(to: index) }
    }

    /// Removes one decision from the review list without moving the deck. Not while applying: the plan being
    /// sent was made before, so the change would still reach the server.
    func removeDecision(for assetID: String) {
        guard !isApplying else { return }
        deck.removeDecision(for: assetID)
        undoSwipeFavorite(assetID)
        lastOutcome = nil
        persist { try decisions.remove(assetIDs: [assetID], userID: userID) }
    }

    /// Decided assets in the pile, grouped by decision, for the review list.
    func decidedAssets() -> [SwipeDecision: [Asset]] {
        Dictionary(grouping: deck.assets.filter { deck.decision(for: $0.id) != nil }) { deck.decision(for: $0.id)! }
    }

    /// Kept in the broad sense, as on Android: kept, archived or locked.
    var keptCount: Int { deck.pileCount(of: [.keep, .archive, .lock]) }
    var deletedCount: Int { deck.pileCount(of: [.delete]) }
    var remainingCount: Int { max(total - decidedCount, 0) }

    /// The asset's page in the Immich web app, which the Immich app also opens if installed.
    func immichURL(for asset: Asset) -> URL {
        client.serverURL.appending(path: "photos").appending(path: asset.id)
    }

    /// Deep link into the Immich iOS app. Only works if that app is installed.
    func immichAppURL(for asset: Asset) -> URL {
        URL(string: "immich://asset?id=\(asset.id)")!
    }

    // MARK: Albums

    /// Real albums for the "Add to album" sheet: the ones last added to first, as on Android, then the rest
    /// alphabetically.
    func loadAlbums() async throws -> [Album] {
        let recentRank = Dictionary(recentAlbumIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return try await client.getAllAlbums()
            // Albums shared with you as a viewer would reject the add.
            .filter { !$0.isVirtual && $0.canAddAssets(userID: userID) }
            .sorted {
                let lhs = recentRank[$0.id] ?? .max, rhs = recentRank[$1.id] ?? .max
                if lhs != rhs { return lhs < rhs }
                return $0.albumName.localizedStandardCompare($1.albumName) == .orderedAscending
            }
    }

    private var recentAlbumIDs: [String] {
        (defaults.string(forKey: Self.recentAlbumIDsKey) ?? "").split(separator: ",").map(String.init)
    }

    /// Moves the album to the front of the recent list, keeping the newest 50.
    private func rememberRecentAlbum(_ id: String) {
        let ids = [id] + recentAlbumIDs.filter { $0 != id }
        defaults.set(ids.prefix(Self.maxRecentAlbums).joined(separator: ","), forKey: Self.recentAlbumIDsKey)
    }

    /// The cover of an album, for the strip the card is dropped on. Nil for an empty album.
    func coverRequest(for album: Album) -> URLRequest? {
        album.albumThumbnailAssetId.map { client.authorizedRequest(for: .thumbnail(assetID: $0)) }
    }

    /// Names of the real albums holding the photo, for the metadata panel. Empty if the request fails, as on Android.
    func albumNames(containing asset: Asset) async -> [String] {
        let albums: [Album]
        do {
            albums = try await client.getAllAlbums(containing: asset.id)
        } catch {
            AppLog.e("SwipeViewModel", "Error loading albums for asset", error)
            return []
        }
        return albums.filter { !$0.isVirtual }.map(\.albumName)
    }

    /// Ids of the real albums holding the photo, for the ticks in the album picker and the drop strip
    /// (Android's `loadAlbumMembership`). Empty if the request fails, so nothing is ticked.
    func albumIDs(containing asset: Asset) async -> Set<String> {
        do {
            return Set(try await client.getAllAlbums(containing: asset.id).filter { !$0.isVirtual }.map(\.id))
        } catch {
            if !(error is CancellationError) { AppLog.e("SwipeViewModel", "Error loading the albums of the asset", error) }
            return []
        }
    }

    /// Adds the photo to an album on the server right away, as on Android. Unlike decisions this
    /// isn't deferred: it only changes the album, never the photo, so there's nothing to review first.
    /// Returns false when the album already held the photo, so a count shown for it can stay as it is.
    @discardableResult
    func add(_ asset: Asset, to album: Album) async throws -> Bool {
        do {
            let results = try await client.addAssetsToAlbum(id: album.id, assetIDs: [asset.id])
            let failure = results.first { !$0.success }
            if let failure, failure.error != "duplicate" {
                throw ImmichError.http(status: 400, message: failure.error)
            }
            rememberRecentAlbum(album.id)
            if failure == nil { onServerChange?() }
            return failure == nil
        } catch {
            AppLog.e("SwipeViewModel", "Error adding asset to album \(album.albumName)", error)
            throw error
        }
    }

    /// Takes the photo out of an album on the server right away, when a ticked album is tapped in the picker.
    /// Only the album changes; the photo stays in the library. Returns false when the photo had already left it.
    @discardableResult
    func remove(_ asset: Asset, from album: Album) async throws -> Bool {
        do {
            let results = try await client.removeAssetFromAlbum(id: album.id, assetIDs: [asset.id])
            let failure = results.first { !$0.success }
            // "not_found": it had already left the album, which is what was wanted.
            if let failure, failure.error != "not_found" {
                throw ImmichError.http(status: 400, message: failure.error)
            }
            // The album's saved listing drops it too (Android's `onAssetRemovedFromAlbum`). Otherwise, if another
            // photo were added meanwhile, the server's count would match and the next visit would still show it.
            await listingCache.remove(assetIDs: [asset.id], userID: userID, albumID: album.id)
            guard failure == nil else { return false }
            onServerChange?()
            return true
        } catch {
            AppLog.e("SwipeViewModel", "Error removing asset from album \(album.albumName)", error)
            throw error
        }
    }

    func createAlbum(named name: String, with asset: Asset) async throws -> Album {
        do {
            let album = try await client.createAlbum(name: name, assetIDs: [asset.id])
            rememberRecentAlbum(album.id)
            onServerChange?()
            return album
        } catch {
            AppLog.e("SwipeViewModel", "Error creating album \(name)", error)
            throw error
        }
    }

    // MARK: Applying changes

    /// Decisions already sent to the server, from earlier sessions or an earlier apply.
    private var syncedIDs: Set<String> = []
    private(set) var isApplying = false {
        didSet { if isApplying != oldValue { onApplyingChange?(isApplying) } }
    }
    private(set) var lastOutcome: ApplyOutcome?
    /// Goes up when cached images were dropped because photos changed on the server.
    private(set) var imageRevision = 0

    /// What applying would do right now.
    var plan: ApplyPlan {
        ApplyPlan.make(deck: deck, pending: Set(deck.decisions.keys).subtracting(syncedIDs), favorites: favoriteOverrides, rotations: rotations)
    }

    /// Sends the pending changes to the server, then brings the deck in line with what happened.
    ///
    /// Run from a `Task` that isn't tied to a view, so closing the sheet part-way doesn't leave a
    /// half-finished apply.
    func apply() async {
        guard !isApplying else { return }
        isApplying = true
        lastOutcome = nil
        let background = BackgroundTime("Apply changes")
        defer { background.end() }
        let plan = self.plan
        let outcome = await ApplyChanges(client: client, decisions: decisions, userID: userID).run(plan)
        // As on Android, the photos are looked up while the apply is still running, and iOS asks to delete
        // them once it's done.
        var localIDs: [String] = []
        if defaults.object(forKey: Setting.Key.syncLocalDeletion) as? Bool ?? Setting.Default.syncLocalDeletion {
            let deleted = Set(outcome.deletedIDs)
            localIDs = await LocalPhotoDeletion.localIdentifiers(matching: plan.delete.filter { deleted.contains($0.id) })
        }
        integrate(outcome, of: plan)
        lastOutcome = outcome
        if !outcome.deletedIDs.isEmpty || !outcome.archivedIDs.isEmpty || !outcome.lockedIDs.isEmpty { onServerChange?() }
        isApplying = false
        if !localIDs.isEmpty {
            do {
                try await LocalPhotoDeletion.delete(localIdentifiers: localIDs)
            } catch {
                AppLog.w("SwipeViewModel", "Deleting \(localIDs.count) photos from the device didn't happen: \(error.localizedDescription)")
            }
        }
    }

    nonisolated struct RotatedPhoto: Sendable {
        let id: String
        /// The thumbhash from before the edit. The new images are ready once the server's differs.
        let thumbhashBefore: String?
    }

    /// Immich makes a photo's new images in the background after an edit, and until it has, it serves the old
    /// ones. Loading them as soon as the edit is accepted would fetch the old image again and cache it, so this
    /// waits for the photo's thumbhash, which the server updates last, to change. Then the old images are dropped
    /// from the caches and `finish` is told which photos are ready. After the timeout it carries on anyway.
    ///
    /// Not tied to the deck: the caches must be cleared even if the screen has closed, or the next deck to show
    /// the photo would get the old thumbnail from them. "Sync all" on Home uses it too.
    nonisolated static func showNewImages(
        of photos: [RotatedPhoto],
        client: ImmichClient,
        polling: RegenerationPolling,
        finish: @MainActor (_ ids: [String]) -> Void
    ) async {
        var pending = photos
        let deadline = ContinuousClock.now + polling.timeout
        while !pending.isEmpty {
            var ready: [String] = []
            for photo in pending {
                if let detail = try? await client.getAssetInfo(id: photo.id), detail.thumbhash != photo.thumbhashBefore {
                    ready.append(photo.id)
                }
            }
            if ready.isEmpty, ContinuousClock.now >= deadline {
                AppLog.w("AssetRepo", "The server hasn't made new images for \(pending.count) rotated photos yet; showing what it has")
                ready = pending.map(\.id)
            }
            if !ready.isEmpty {
                let stale = ready.flatMap { [client.authorizedRequest(for: .preview(assetID: $0)), client.authorizedRequest(for: .thumbnail(assetID: $0))] }
                await ThumbnailLoader.shared.invalidate(stale)
                await finish(ready)
                pending.removeAll { ready.contains($0.id) }
            }
            guard !pending.isEmpty else { return }
            try? await Task.sleep(for: polling.interval)
        }
    }

    /// The new images are ready: the photos stop being turned by hand and every view loads its image again.
    private func finishSettling(_ ids: [String]) {
        for id in ids { rotationsSettling[id] = nil }
        imageRevision += 1
    }

    private func integrate(_ outcome: ApplyOutcome, of plan: ApplyPlan) {
        // Deleted photos are in the Immich trash and locked ones left the library, so neither belongs in the deck.
        let gone = Set(outcome.removedIDs)
        if !gone.isEmpty {
            removeFromPile(gone)
            removedIDs.formUnion(gone)
            Task { [listingCache, userID] in await listingCache.remove(assetIDs: gone, userID: userID) }
            for id in gone {
                stored[id] = nil
                syncedIDs.remove(id)
                favoriteOverrides[id] = nil
                rotations[id] = nil
            }
            persist { try decisions.removePendingEdits(assetIDs: gone, userID: userID) }
            if let serverTotal { self.serverTotal = max(serverTotal - gone.count, 0) }
            deck.removeAssets(gone)
        }

        syncedIDs.formUnion(outcome.syncedIDs)

        // Favourites now live on the server, so the photo itself should say so.
        let favorites = outcome.favoritesApplied
        if !favorites.isEmpty {
            // A favourite changed again while the apply ran is still to send.
            for (id, value) in favorites where favoriteOverrides[id] == value { setFavoriteOverride(nil, for: id) }
            let applyFavorites: (inout Asset) -> Void = { asset in
                if let value = favorites[asset.id] { asset.isFavorite = value }
            }
            for index in loaded.indices { applyFavorites(&loaded[index]) }
            deck.updateAssets(applyFavorites)
        }

        // Rotated photos are now edited on the server, and their old images are out of date.
        let rotated = Set(outcome.rotatedIDs)
        if !rotated.isEmpty {
            let sent = Dictionary(plan.rotations.map { ($0.assetID, $0.angle) }, uniquingKeysWith: { first, _ in first })
            for id in rotated {
                // Keep showing the old image turned: the server only starts on the new ones now. Turned again
                // while the apply ran, the photo keeps the extra turn; it's edited now, so the next apply skips
                // it, as for any edited photo.
                guard let angle = sent[id] else { continue }
                rotationsSettling[id] = angle
                let rest = ((rotations[id] ?? 0) - angle + 360) % 360
                setRotation(rest == 0 ? nil : rest, for: id)
            }
            let markEdited: (inout Asset) -> Void = { asset in
                if rotated.contains(asset.id) { asset.isEdited = true }
            }
            for index in loaded.indices { markEdited(&loaded[index]) }
            deck.updateAssets(markEdited)
            let photos = rotated.map { RotatedPhoto(id: $0, thumbhashBefore: outcome.thumbhashBeforeRotation[$0]) }
            let polling = regenerationPolling
            Task { [weak self, client] in
                await Self.showNewImages(of: photos, client: client, polling: polling) { ids in
                    self?.finishSettling(ids)
                }
            }
        }

        // Rotations on photos Immich already has edits for are never sent (the review says so), and would
        // otherwise wait to be applied for good.
        for id in plan.skippedRotationIDs where rotations[id] != nil { setRotation(nil, for: id) }

        // Applied decisions can't be undone, and the deck returns to the first photo still to sort.
        deck.clearHistory()
        swipeFavorites = [:]
        deck.replaceAssets(deck.assets, keepPosition: false)
    }

    // MARK: Full resolution

    private(set) var fullResolutionOn = false
    private(set) var fullResolutionAssetID: String?
    /// Set by holding the button: full resolution stays on until this deck closes, whatever the setting says
    /// (Android's `isFullResolutionLocked`).
    private(set) var fullResolutionLocked = false

    /// Whether the card shows the original. It stays on while swiping only if the user asked for that, in the
    /// settings or by locking it.
    /// Videos never use it, since they play instead.
    func usesFullResolution(_ asset: Asset, keepWhileSwiping: Bool) -> Bool {
        asset.type != .video
            && (staysFullResolution(keepWhileSwiping: keepWhileSwiping) || (fullResolutionOn && fullResolutionAssetID == asset.id))
    }

    /// Whether the next photos show their originals too, which the button marks with a lock.
    func staysFullResolution(keepWhileSwiping: Bool) -> Bool {
        fullResolutionLocked || (fullResolutionOn && keepWhileSwiping)
    }

    func toggleFullResolution(keepWhileSwiping: Bool) {
        guard let asset = deck.current else { return }
        if usesFullResolution(asset, keepWhileSwiping: keepWhileSwiping) {
            fullResolutionOn = false
            fullResolutionLocked = false
        } else {
            fullResolutionOn = true
            fullResolutionAssetID = asset.id
        }
    }

    /// Keeps full resolution on across swipes, or turns it off when it already stays on.
    func toggleFullResolutionLock(keepWhileSwiping: Bool) {
        guard let asset = deck.current else { return }
        let locks = !staysFullResolution(keepWhileSwiping: keepWhileSwiping)
        fullResolutionOn = locks
        fullResolutionLocked = locks
        if locks { fullResolutionAssetID = asset.id }
    }

    // MARK: Download and share

    enum Transfer: Equatable {
        case saved
        case failed(String)
    }

    private(set) var downloadingAssetID: String?
    /// The result of the last download, shown briefly and then cleared.
    private(set) var transfer: Transfer?

    func clearTransfer() { transfer = nil }

    /// Downloads the current photo's original and adds it to the Photos library.
    func downloadCurrent() async {
        guard let asset = deck.current, downloadingAssetID == nil else { return }
        downloadingAssetID = asset.id
        transfer = nil
        defer { downloadingAssetID = nil }

        var file: URL?
        do {
            let downloaded = try await client.downloadOriginal(of: asset)
            file = downloaded
            try await photoSaver.save(fileAt: downloaded, isVideo: asset.type == .video)
            transfer = .saved
        } catch {
            AppLog.e("Download", "Error saving downloaded file", error)
            transfer = .failed(error.localizedDescription)
        }
        if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }

    func shareable(_ asset: Asset) -> ShareableAsset { ShareableAsset(client: client, asset: asset) }

    // MARK: Media

    func thumbnailRequest(for asset: Asset) -> URLRequest {
        client.authorizedRequest(for: .thumbnail(assetID: asset.id))
    }

    /// The full-resolution image. An edited photo's original is the file as uploaded, so ask for it with
    /// the server's edits applied or it would draw unrotated over the rotated preview.
    func originalRequest(for asset: Asset) -> URLRequest {
        client.authorizedRequest(for: asset.isEdited ? .editedOriginal(assetID: asset.id) : .original(assetID: asset.id))
    }

    func previewRequest(for asset: Asset) -> URLRequest {
        // GIFs only animate from the original; everything else uses the server's preview size.
        client.authorizedRequest(for: asset.isGIF ? .original(assetID: asset.id) : .preview(assetID: asset.id))
    }
}
