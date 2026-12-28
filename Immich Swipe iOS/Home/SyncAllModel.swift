import Foundation
import Observation

/// "Sync all" on Home (Android's `SyncAllViewModel`): sends every unsynced decision, favourite and rotation of the
/// account, whichever album it was made in, through the same `ApplyChanges` a deck uses.
///
/// No deck is open, so the plan is made from the store alone: decisions with their saved file sizes, and the
/// favourites and rotations still to send. The server is asked whether a rotated photo already has edits, and
/// the photos deleted are looked up in the saved listings for their names, to find their copies on the device.
@Observable
final class SyncAllModel {
    /// What will be sent, listed before the user confirms. Nil until it's been worked out.
    private(set) var plan: ApplyPlan?
    private(set) var isPreparing = false
    private(set) var isSyncing = false
    /// The last run, kept only when something in it failed, so the sheet can say what.
    private(set) var failedOutcome: ApplyOutcome?
    /// Set when what's waiting couldn't be read from the device.
    private(set) var prepareError: String?
    /// Rotations left out of the plan because the server couldn't say whether their photos already have edits.
    /// They stay to send next time.
    private(set) var uncheckedRotations = 0
    /// Set when what's waiting changed between listing and sending (a deck's apply finished, say). The new list
    /// is shown and nothing is sent until the user taps again.
    private(set) var planChanged = false
    /// What a run that succeeded has sent, still listed while the sheet closes.
    private(set) var sentPlan: ApplyPlan?
    /// Applies started in decks and not finished yet. They carry on after the deck closes and send the same
    /// decisions, so "Sync all" waits for them.
    private(set) var deckApplies = 0

    let client: ImmichClient
    let userID: String
    private let decisions: DecisionStore
    private let defaults: UserDefaults
    private let listingCache: AssetListCache
    /// How long to wait for the new images of rotated photos, as in the deck.
    @ObservationIgnored var regenerationPolling = DeckModel.RegenerationPolling()

    init(client: ImmichClient, userID: String, decisions: DecisionStore, defaults: UserDefaults = .standard, listingCache: AssetListCache = .shared) {
        self.client = client
        self.userID = userID
        self.decisions = decisions
        self.defaults = defaults
        self.listingCache = listingCache
    }

    var canSync: Bool { deckApplies == 0 && !isSyncing && !isPreparing && plan.map(Self.hasWork) == true }

    /// Rotations skipped on photos already edited in Immich count too: running clears them, as a deck's apply
    /// does, or Home would offer to sync them for good.
    private static func hasWork(_ plan: ApplyPlan) -> Bool { !plan.isEmpty || !plan.skippedRotationIDs.isEmpty }

    func noteDeckApplying(_ isApplying: Bool) {
        deckApplies = max(deckApplies + (isApplying ? 1 : -1), 0)
        // A list made while the deck was applying still holds what it has sent since, so it's made again.
        if deckApplies == 0, !isApplying, plan != nil || prepareError != nil, !isSyncing {
            Task { await prepare() }
        }
    }

    /// What a run did, for Home: whether the sheet can close and whether the server's counts changed.
    struct Result: Equatable {
        var succeeded = false
        var changedServer = false
    }

    // MARK: Preparing

    /// Works out what would be sent, to list it before the user confirms.
    func prepare() async {
        isPreparing = true
        defer { isPreparing = false }
        do {
            let prepared = try await makePlan()
            plan = prepared.plan
            sentPlan = nil
            uncheckedRotations = prepared.uncheckedRotations
            prepareError = nil
        } catch {
            AppLog.e("SyncAllViewModel", "Could not read the changes waiting to be sent", error)
            plan = nil
            prepareError = error.localizedDescription
        }
    }

    /// Forgets the sheet's state once it closes.
    func reset() {
        guard !isSyncing else { return }
        plan = nil
        sentPlan = nil
        failedOutcome = nil
        prepareError = nil
        uncheckedRotations = 0
        planChanged = false
    }

    private struct Prepared: Equatable {
        var plan: ApplyPlan
        var uncheckedRotations: Int
    }

    private func makePlan() async throws -> Prepared {
        let pending = try await decisions.allDecisionsInBackground(userID: userID).filter { !$0.value.isSynced }
        let edits = try await decisions.pendingEditsInBackground(userID: userID)

        // A rotation replaces the photo's edit list in Immich, so the deck never sends one for a photo that already
        // has edits. Without the deck's listing the server is asked, only for rotations that would be sent. A photo
        // it says is gone (400, 404) is sent anyway, so it's refused and dropped below. Any other error could hide
        // a crop, so that rotation, and the ones after it, wait for the next sync.
        var edited: Set<String> = []
        var rotations = edits.rotations
        var unchecked: [String] = []
        let toCheck = edits.rotations.filter { $0.value % 360 != 0 && pending[$0.key]?.decision != .delete && pending[$0.key]?.decision != .lock }
        for id in toCheck.keys.sorted() {
            guard unchecked.isEmpty else {
                unchecked.append(id)
                continue
            }
            do {
                if try await client.getAssetInfo(id: id).isEdited { edited.insert(id) }
            } catch ImmichError.http(let status, _) where status == 400 || status == 404 {
                continue
            } catch {
                AppLog.w("SyncAllViewModel", "Could not check whether a rotated photo has edits: \(error.localizedDescription)")
                unchecked.append(id)
            }
        }
        for id in unchecked { rotations[id] = nil }

        let ids = Set(pending.keys).union(edits.favorites.keys).union(edits.rotations.keys)
        // Oldest decision first, so the list reads in the order the photos were sorted.
        let ordered = ids.sorted { (pending[$0]?.createdAt ?? .distantFuture, $0) < (pending[$1]?.createdAt ?? .distantFuture, $1) }
        let assets = ordered.map { id in
            // The decision's saved file size counts the space freed, as on Android.
            Asset(id: id, ownerId: userID, fileCreatedAt: "", type: .image, isEdited: edited.contains(id), exifInfo: pending[id]?.fileSize.map { ExifInfo(fileSizeInByte: $0) })
        }
        let plan = ApplyPlan.make(assets: assets, decisions: pending.mapValues(\.decision), favorites: edits.favorites, rotations: rotations)
        return Prepared(plan: plan, uncheckedRotations: unchecked.count)
    }

    // MARK: Syncing

    /// Sends the plan the user confirmed. Run from a `Task` that isn't tied to a view, so nothing cancels it
    /// part-way.
    func sync() async -> Result {
        guard let listed = plan, Self.hasWork(listed), !isSyncing, !isPreparing, deckApplies == 0 else { return Result() }
        isSyncing = true
        failedOutcome = nil
        planChanged = false
        let background = BackgroundTime("Sync all")
        defer { background.end() }

        // Read again: only what was listed may be sent. If it changed meanwhile (a deck's apply sent some of it),
        // the new list is shown and the user taps again.
        let plan: ApplyPlan
        do {
            let fresh = try await makePlan()
            guard fresh.plan == listed, deckApplies == 0 else {
                AppLog.i("SyncAllViewModel", "What's waiting changed since it was listed; showing the new list")
                self.plan = fresh.plan
                uncheckedRotations = fresh.uncheckedRotations
                planChanged = true
                isSyncing = false
                return Result()
            }
            plan = fresh.plan
            uncheckedRotations = fresh.uncheckedRotations
        } catch {
            AppLog.e("SyncAllViewModel", "Could not read the changes waiting to be sent", error)
            self.plan = nil
            prepareError = error.localizedDescription
            isSyncing = false
            return Result()
        }

        var (outcome, deviceCopies) = await send(plan)
        var changedServer = outcome.changedServerCounts
        // One photo that is gone from the server, or someone else's, gets a whole batch refused, every time. As on
        // Android, the decisions on such photos are dropped and the rest is sent again, once.
        if outcome.hasFailures, !outcome.permissionDenied, await dropUnreachable(after: outcome, of: plan) {
            if let retry = try? await makePlan().plan {
                let (retried, copies) = await send(retry)
                outcome = retried
                deviceCopies += copies
                changedServer = changedServer || retried.changedServerCounts
            }
        }
        let localIDs = deviceCopies.isEmpty ? [] : await LocalPhotoDeletion.localIdentifiers(matching: deviceCopies)

        isSyncing = false
        if outcome.hasFailures {
            // The sheet stays open with the error, listing what's left to send.
            failedOutcome = outcome
            await prepare()
        } else {
            sentPlan = plan
            self.plan = nil
        }

        // As in the deck, iOS asks to delete the device copies once the server side is done.
        if !localIDs.isEmpty {
            do {
                try await LocalPhotoDeletion.delete(localIdentifiers: localIDs)
            } catch {
                AppLog.w("SyncAllViewModel", "Deleting \(localIDs.count) photos from the device didn't happen: \(error.localizedDescription)")
            }
        }
        return Result(succeeded: !outcome.hasFailures, changedServer: changedServer)
    }

    /// Sends one plan and does the deck's bookkeeping in the store. Also returns the deleted photos to look for
    /// on the device, read before they leave the saved listings.
    private func send(_ plan: ApplyPlan) async -> (ApplyOutcome, deviceCopies: [Asset]) {
        let outcome = await ApplyChanges(client: client, decisions: decisions, userID: userID).run(plan)
        let deviceCopies = await deletedPhotosOnDevice(outcome.deletedIDs)

        // ApplyChanges forgets deleted and locked decisions and marks the rest synced; the deck's `integrate`
        // does the rest, which is done here without one.
        let gone = Set(outcome.removedIDs)
        if !gone.isEmpty {
            await listingCache.remove(assetIDs: gone, userID: userID)
            local("forget edits on removed photos") { try decisions.removePendingEdits(assetIDs: gone, userID: userID) }
        }
        let rotated = Set(outcome.rotatedIDs)
        let sentRotations = Dictionary(plan.rotations.filter { rotated.contains($0.assetID) }.map { ($0.assetID, $0.angle) }, uniquingKeysWith: { first, _ in first })
        local("clear sent edits") {
            try decisions.clearSentEdits(favorites: outcome.favoritesApplied, rotations: sentRotations, droppedRotations: Set(plan.skippedRotationIDs), userID: userID)
        }
        if !rotated.isEmpty {
            // The cached images of rotated photos are out of date once the server has made new ones.
            let photos = rotated.map { DeckModel.RotatedPhoto(id: $0, thumbhashBefore: outcome.thumbhashBeforeRotation[$0]) }
            let polling = regenerationPolling
            Task { [client] in
                await DeckModel.showNewImages(of: photos, client: client, polling: polling) { _ in }
            }
        }
        return (outcome, deviceCopies)
    }

    /// "Sync deletion with device": the deleted photos with their names and sizes, from the saved listings or,
    /// failing that, from the server, which still has them in its trash. Nothing when the setting is off.
    private func deletedPhotosOnDevice(_ deletedIDs: [String]) async -> [Asset] {
        guard !deletedIDs.isEmpty,
              defaults.object(forKey: Setting.Key.syncLocalDeletion) as? Bool ?? Setting.Default.syncLocalDeletion,
              LocalPhotoDeletion.hasAccess else { return [] }
        let cached = await listingCache.assets(ids: Set(deletedIDs), userID: userID)
        var found: [Asset] = []
        for id in deletedIDs {
            if let asset = cached[id] {
                found.append(asset)
            } else if let asset = try? await client.getAssetInfo(id: id) {
                found.append(asset)
            }
        }
        return found
    }

    /// Forgets the decisions, favourites and rotations still to send on photos this account can no longer change:
    /// deleted from the server, trashed, or someone else's. Only photos in the steps that failed are checked.
    /// Returns whether there were any.
    private func dropUnreachable(after outcome: ApplyOutcome, of plan: ApplyPlan) async -> Bool {
        var candidates: [String] = []
        func add(_ step: ApplyOutcome.Step, _ ids: [String], done: [String]) {
            guard outcome.failures[step] != nil else { return }
            let done = Set(done)
            candidates += ids.filter { !done.contains($0) }
        }
        add(.favorites, plan.favoritesOn + plan.favoritesOff, done: Array(outcome.favoritesApplied.keys))
        add(.delete, plan.delete.map(\.id), done: outcome.deletedIDs)
        add(.archive, plan.archive.map(\.id), done: outcome.archivedIDs)
        add(.lock, plan.lock.map(\.id), done: outcome.lockedIDs)
        add(.rotation, plan.rotations.map(\.assetID), done: outcome.rotatedIDs)

        var checked: Set<String> = []
        var unreachable: [String] = []
        for id in candidates where checked.insert(id).inserted {
            do {
                let asset = try await client.getAssetInfo(id: id)
                if asset.ownerId != userID || asset.isTrashed { unreachable.append(id) }
            } catch ImmichError.http(let status, _) where status == 400 || status == 404 {
                // Immich answers 400 "Not found or no asset.read access" for a photo that no longer exists. Not 403,
                // which means the key lacks a permission and says nothing about the photo.
                unreachable.append(id)
            } catch {
                // The server can't be asked, which says nothing about the photo: its decision stays.
                AppLog.w("SyncAllViewModel", "Could not check a refused photo: \(error.localizedDescription)")
                break
            }
        }
        guard !unreachable.isEmpty else { return false }
        AppLog.w("SyncAllViewModel", "Dropping decisions on \(unreachable.count) unreachable photos")
        do {
            try decisions.remove(assetIDs: unreachable, userID: userID)
            try decisions.removePendingEdits(assetIDs: unreachable, userID: userID)
        } catch {
            AppLog.e("SyncAllViewModel", "Could not drop the decisions on unreachable photos", error)
            return false
        }
        await listingCache.remove(assetIDs: Set(unreachable), userID: userID)
        return true
    }

    /// Bookkeeping after a server change: its failure is only logged, as in `ApplyChanges`.
    private func local(_ what: String, _ work: () throws -> Void) {
        do {
            try work()
        } catch {
            AppLog.w("SyncAllViewModel", "Local step '\(what)' failed after the server change was applied: \(error.localizedDescription)")
        }
    }
}

extension ApplyOutcome {
    /// Whether the server's counts changed: photos trashed, archived or locked.
    var changedServerCounts: Bool { !deletedIDs.isEmpty || !archivedIDs.isEmpty || !lockedIDs.isEmpty }
}
