import Foundation

// Wire models for the subset of the Immich API this app uses.
// Field names follow the server's JSON (see docs/PORTING_SPEC.md §2.1).
// They're `nonisolated` so they can be decoded and passed around off the main actor.

nonisolated enum AssetType: String, Codable, Sendable {
    case image = "IMAGE"
    case video = "VIDEO"
    case audio = "AUDIO"
    case other = "OTHER"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AssetType(rawValue: raw.uppercased()) ?? .other
    }
}

nonisolated enum AssetVisibility: String, Codable, Sendable {
    case archive, timeline, hidden, locked
}

nonisolated struct ExifInfo: Codable, Hashable, Sendable {
    var fileSizeInByte: Int64?
    var exifImageWidth: Int?
    var exifImageHeight: Int?
    var dateTimeOriginal: String?
    var orientation: String?
    var projectionType: String?
    /// Camera maker and model, e.g. "Apple" and "iPhone 15 Pro".
    var make: String?
    var model: String?
    /// The caption set in Immich; empty or absent when there is none.
    var description: String?
    /// 1 to 5 stars; absent when unrated, and -1 on servers that mark rejects.
    var rating: Int?
}

nonisolated struct Asset: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var ownerId: String
    var fileCreatedAt: String
    var type: AssetType
    /// Milliseconds. Older servers send a "H:MM:SS.ffffff" string, which is converted on decode.
    var durationMilliseconds: Int?
    var isFavorite: Bool
    var isArchived: Bool
    var isTrashed: Bool
    var isEdited: Bool
    /// Absent on old servers; `isArchived` is the fallback there.
    var visibility: AssetVisibility?
    var originalFileName: String?
    var checksum: String?
    var exifInfo: ExifInfo?
    /// The clip of a Live Photo or motion photo, which Immich stores as a separate video asset.
    var livePhotoVideoId: String?
    /// Changes when the server makes new images for the photo, which it does in the background after an edit.
    var thumbhash: String?

    /// Capture date when EXIF has one, else the file creation date. Sorting compares this as a string.
    var effectiveDate: String {
        if let original = exifInfo?.dateTimeOriginal, !original.isEmpty { return original }
        return fileCreatedAt
    }

    var isLivePhoto: Bool { type == .image && livePhotoVideoId != nil }
    var isGIF: Bool { originalFileName?.lowercased().hasSuffix(".gif") ?? false }
    var isLocked: Bool { visibility == .locked }
    var fileSize: Int64? { exifInfo?.fileSizeInByte }
    /// The star rating, 1 to 5, or 0 when the photo is unrated (or marked as a reject, which has no stars).
    var starRating: Int { exifInfo?.rating.flatMap { (1...5).contains($0) ? $0 : nil } ?? 0 }

    private enum CodingKeys: String, CodingKey {
        case id, ownerId, fileCreatedAt, type, isFavorite, isArchived, isTrashed, isEdited
        case visibility, originalFileName, checksum, exifInfo, livePhotoVideoId, thumbhash
        case durationMilliseconds = "duration"
    }

    init(
        id: String,
        ownerId: String,
        fileCreatedAt: String,
        type: AssetType,
        durationMilliseconds: Int? = nil,
        isFavorite: Bool = false,
        isArchived: Bool = false,
        isTrashed: Bool = false,
        isEdited: Bool = false,
        visibility: AssetVisibility? = nil,
        originalFileName: String? = nil,
        checksum: String? = nil,
        exifInfo: ExifInfo? = nil,
        livePhotoVideoId: String? = nil,
        thumbhash: String? = nil
    ) {
        self.id = id
        self.ownerId = ownerId
        self.fileCreatedAt = fileCreatedAt
        self.type = type
        self.durationMilliseconds = durationMilliseconds
        self.isFavorite = isFavorite
        self.isArchived = isArchived
        self.isTrashed = isTrashed
        self.isEdited = isEdited
        self.visibility = visibility
        self.originalFileName = originalFileName
        self.checksum = checksum
        self.exifInfo = exifInfo
        self.livePhotoVideoId = livePhotoVideoId
        self.thumbhash = thumbhash
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        ownerId = try c.decode(String.self, forKey: .ownerId)
        fileCreatedAt = try c.decode(String.self, forKey: .fileCreatedAt)
        type = try c.decode(AssetType.self, forKey: .type)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        isTrashed = try c.decodeIfPresent(Bool.self, forKey: .isTrashed) ?? false
        isEdited = try c.decodeIfPresent(Bool.self, forKey: .isEdited) ?? false
        visibility = try? c.decodeIfPresent(AssetVisibility.self, forKey: .visibility)
        originalFileName = try c.decodeIfPresent(String.self, forKey: .originalFileName)
        checksum = try c.decodeIfPresent(String.self, forKey: .checksum)
        exifInfo = try c.decodeIfPresent(ExifInfo.self, forKey: .exifInfo)
        livePhotoVideoId = try c.decodeIfPresent(String.self, forKey: .livePhotoVideoId)
        thumbhash = try c.decodeIfPresent(String.self, forKey: .thumbhash)

        if let ms = try? c.decodeIfPresent(Int.self, forKey: .durationMilliseconds) {
            durationMilliseconds = ms
        } else if let text = try? c.decodeIfPresent(String.self, forKey: .durationMilliseconds) {
            durationMilliseconds = Asset.milliseconds(fromDuration: text)
        } else {
            durationMilliseconds = nil
        }
    }

    /// Parses the legacy "H:MM:SS.ffffff" duration format.
    static func milliseconds(fromDuration text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count == 3,
              let hours = Double(parts[0]),
              let minutes = Double(parts[1]),
              let seconds = Double(parts[2]) else { return nil }
        return Int(((hours * 3600 + minutes * 60 + seconds) * 1000).rounded())
    }
}

nonisolated struct Album: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var albumName: String
    var description: String?
    var assetCount: Int
    var albumThumbnailAssetId: String?
    /// Both stay optional: a server that leaves them out (an older Immich) gives no answer about who can edit.
    var ownerId: String?
    var albumUsers: [AlbumUser]?

    static let virtualAllID = "virtual_all_assets"
    static let virtualOrphansID = "virtual_orphans"
    static let virtualDuplicatesID = "virtual_duplicates"

    /// Client-side pseudo-albums, plus the legacy "SKIP" album, which is always hidden.
    var isVirtual: Bool {
        [Self.virtualAllID, Self.virtualOrphansID, Self.virtualDuplicatesID].contains(id)
            || albumName.caseInsensitiveCompare("SKIP") == .orderedSame
    }

    /// Whether `userID` can add photos here: the owner, or a member with the editor role. When the server
    /// doesn't report members that counts as yes, so nothing is hidden.
    func canAddAssets(userID: String) -> Bool {
        guard let ownerId, ownerId != userID, let albumUsers else { return true }
        return albumUsers.contains { $0.user?.id == userID && $0.role?.caseInsensitiveCompare("editor") == .orderedSame }
    }

    /// Whether `userID` can delete the album, which only its owner can (Android's `canDelete`). Without an owner
    /// the member's role decides, and no answer at all counts as yes: the server still refuses if it isn't theirs.
    func canDelete(userID: String) -> Bool {
        if isVirtual { return false }
        if let ownerId { return ownerId == userID }
        guard let role = albumUsers?.first(where: { $0.user?.id == userID })?.role else { return true }
        return role.caseInsensitiveCompare("owner") == .orderedSame
    }

    /// Whether anyone besides `userID` is in the album (Android's `isSharedByUser`).
    func isShared(besides userID: String) -> Bool {
        (albumUsers ?? []).contains { $0.user?.id.map { $0 != userID } ?? false }
    }
}

nonisolated struct AlbumUser: Codable, Hashable, Sendable {
    var user: Member?
    var role: String?

    struct Member: Codable, Hashable, Sendable {
        var id: String?
    }
}

nonisolated struct User: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var email: String
    var name: String?
    var profileImagePath: String?
    var avatarColor: String?
    var quotaUsageInBytes: Int64?
    var quotaSizeInBytes: Int64?
}

/// One month of `GET /api/timeline/buckets`.
nonisolated struct TimeBucket: Decodable, Sendable {
    var count: Int
}

/// What `GET /api-keys/me` says about the key in use.
nonisolated struct ApiKeyInfo: Decodable, Sendable {
    var permissions: [String]?
}

/// The permissions an API key needs for every feature of the app, as listed in the README.
nonisolated enum ApiKeyPermissions {
    static let required = [
        "asset.read", "asset.statistics", "asset.download", "asset.update", "asset.edit.create", "asset.delete",
        "asset.view", "album.read", "album.update", "albumAsset.create", "duplicate.read", "user.read",
        "userProfileImage.read", "album.create",
    ]

    /// What `required` lists and `granted` lacks. A key created with all permissions lacks nothing.
    static func missing(granted: [String]) -> [String] {
        granted.contains("all") ? [] : required.filter { !granted.contains($0) }
    }
}

extension Error {
    /// The permission Immich says a refused request lacked, such as `album.create`; nil when it doesn't say.
    nonisolated var missingPermission: String? {
        guard case .http(status: 403, let message?)? = self as? ImmichError else { return nil }
        return message.firstMatch(of: /Missing required permission: ([\w.]+)/).map { String($0.1) }
    }
}

nonisolated struct ServerVersion: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    var major: Int
    var minor: Int
    var patch: Int

    var description: String { "\(major).\(minor).\(patch)" }

    /// First release with `PUT /assets/{id}/edits`, which saves a photo's rotation.
    static let rotationEdits = ServerVersion(major: 2, minor: 5, patch: 0)

    /// The oldest release the app can be used with. Servers drop fields they don't know and still report success:
    /// before 1.135 the album filter was one of them, so an album's deck would show the whole library, and before
    /// 1.133 so was `visibility`, so archiving and locking did nothing.
    static let minimum = ServerVersion(major: 1, minor: 135, patch: 0)

    var isSupported: Bool { self >= Self.minimum }

    /// Why a server this old can't be used.
    var unsupportedMessage: String {
        String(localized: "This server runs Immich \(description), but Immich Swipe needs \(Self.minimum.description) or newer. Older servers can show the wrong photos in an album and don't archive or lock photos correctly. Update your Immich server, then try again.")
    }

    static func < (lhs: ServerVersion, rhs: ServerVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

nonisolated struct DuplicateGroup: Codable, Hashable, Sendable {
    var duplicateId: String?
    var assets: [Asset]
}

/// A person Immich recognised, or one made by hand (`PersonResponseDto`). An unnamed person has an empty name.
nonisolated struct Person: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String?

    /// The name, or nil when it's missing or blank, as for the people Immich finds by itself.
    var displayName: String? {
        guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return name
    }
}

/// A face on an asset (`AssetFaceResponseDto` of `GET /faces`). The box corners are pixels of an
/// `imageWidth` x `imageHeight` picture: the edited asset's, so the box fits the edited preview.
nonisolated struct AssetFace: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var imageWidth: Int
    var imageHeight: Int
    var boundingBoxX1: Int
    var boundingBoxY1: Int
    var boundingBoxX2: Int
    var boundingBoxY2: Int
    var person: Person?

    /// The box as fractions (0 to 1) of the picture.
    var box: FaceBox {
        let width = Double(max(imageWidth, 1))
        let height = Double(max(imageHeight, 1))
        return FaceBox(
            left: Double(boundingBoxX1) / width,
            top: Double(boundingBoxY1) / height,
            right: Double(boundingBoxX2) / width,
            bottom: Double(boundingBoxY2) / height
        )
    }
}

/// A rectangle as fractions (0 to 1) of the picture it's drawn on (Android's `NormBox`).
nonisolated struct FaceBox: Hashable, Sendable {
    var left: Double
    var top: Double
    var right: Double
    var bottom: Double
}

/// One page of `GET /people`. Both stay optional: a server that leaves them out ends the paging.
nonisolated struct PeoplePage: Decodable, Sendable {
    var people: [Person]?
    var hasNextPage: Bool?
}

nonisolated struct BulkIDResult: Codable, Hashable, Sendable {
    var id: String
    var success: Bool
    var error: String?
}
