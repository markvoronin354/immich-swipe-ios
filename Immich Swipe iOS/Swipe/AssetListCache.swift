import Foundation

/// Each deck's asset listing, kept on the device between visits (spec §2.2 `album_assets`, §3.5).
///
/// A reopened deck shows its whole pile right away, already sorted, while the server is checked for
/// changes. One file per user and album, holding the assets in the order they arrived.
nonisolated struct AssetListCache: Sendable {
    let directory: URL

    static let shared = AssetListCache(directory: .cachesDirectory.appending(path: "AlbumAssets", directoryHint: .isDirectory))

    /// The saved listing, or empty when there is none or it can't be read.
    @concurrent func assets(userID: String, albumID: String) async -> [Asset] {
        Self.read(file(userID: userID, albumID: albumID)) ?? []
    }

    /// A listing that fails to save only costs a full reload next time, so errors are ignored.
    @concurrent func save(_ assets: [Asset], userID: String, albumID: String) async {
        let url = file(userID: userID, albumID: albumID)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(assets).write(to: url, options: .atomic)
    }

    /// The saved copies of these assets from any of the user's listings, by ID (Android's `getCachedAssetFiles`).
    /// "Sync all" has no deck to take them from, and needs their names to find their copies on the device.
    @concurrent func assets(ids: Set<String>, userID: String) async -> [String: Asset] {
        let folder = directory.appending(path: userID, directoryHint: .isDirectory)
        guard !ids.isEmpty, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [:] }
        var found: [String: Asset] = [:]
        for url in files {
            for asset in Self.read(url) ?? [] where ids.contains(asset.id) && found[asset.id] == nil {
                found[asset.id] = asset
            }
            if found.count == ids.count { break }
        }
        return found
    }

    /// Drops assets from every listing saved for the user, once they're deleted or locked.
    @concurrent func remove(assetIDs: Set<String>, userID: String) async {
        let folder = directory.appending(path: userID, directoryHint: .isDirectory)
        guard !assetIDs.isEmpty, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for url in files {
            guard let assets = Self.read(url) else { continue }
            let kept = assets.filter { !assetIDs.contains($0.id) }
            if kept.count != assets.count { try? JSONEncoder().encode(kept).write(to: url, options: .atomic) }
        }
    }

    /// Drops assets from one album's listings, both with and without archived photos (the deck's `listingID`),
    /// once they've been taken out of that album.
    @concurrent func remove(assetIDs: Set<String>, userID: String, albumID: String) async {
        guard !assetIDs.isEmpty else { return }
        for url in [file(userID: userID, albumID: albumID), file(userID: userID, albumID: "\(albumID)-timeline")] {
            guard let assets = Self.read(url) else { continue }
            let kept = assets.filter { !assetIDs.contains($0.id) }
            if kept.count != assets.count { try? JSONEncoder().encode(kept).write(to: url, options: .atomic) }
        }
    }

    /// Forgets an album's listings and what their last loads found, with and without archived photos, once the
    /// album is deleted. Decisions made in it are kept elsewhere.
    @concurrent func removeListings(userID: String, albumID: String) async {
        for listing in [albumID, "\(albumID)-timeline"] {
            try? FileManager.default.removeItem(at: file(userID: userID, albumID: listing))
            try? FileManager.default.removeItem(at: stateFile(userID: userID, albumID: listing))
        }
    }

    /// What the last complete load of a listing found (Android's `album_sync_state`): the server's raw total, which
    /// counts other users' photos and hidden clips too, and how many photos the listing kept.
    struct SyncState: Codable, Equatable, Sendable {
        var rawServerTotal: Int
        var ownedCount: Int
    }

    @concurrent func syncState(userID: String, albumID: String) async -> SyncState? {
        guard let data = try? Data(contentsOf: stateFile(userID: userID, albumID: albumID)) else { return nil }
        return try? JSONDecoder().decode(SyncState.self, from: data)
    }

    @concurrent func saveSyncState(_ state: SyncState, userID: String, albumID: String) async {
        let url = stateFile(userID: userID, albumID: albumID)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: url, options: .atomic)
    }

    private func file(userID: String, albumID: String) -> URL {
        directory.appending(path: userID, directoryHint: .isDirectory).appending(path: "\(albumID).json")
    }

    /// In a folder of its own, so `remove` doesn't take it for a listing.
    private func stateFile(userID: String, albumID: String) -> URL {
        directory.appending(path: userID, directoryHint: .isDirectory).appending(path: "sync-state", directoryHint: .isDirectory).appending(path: "\(albumID).json")
    }

    private static func read(_ url: URL) -> [Asset]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([Asset].self, from: data)
    }
}
