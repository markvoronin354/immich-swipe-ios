import Foundation

// Request and response bodies for the JSON endpoints in docs/PORTING_SPEC.md §1.2.
// Optional properties that are nil are left out of the encoded JSON.

/// Body for `POST /search/metadata`.
nonisolated struct MetadataSearch: Encodable, Hashable, Sendable {
    var albumIds: [String]?
    var isNotInAlbum: Bool?
    var visibility: AssetVisibility?
    var type: AssetType?
    var isFavorite: Bool?
    var withExif: Bool? = true
    /// Deprecated since server v3.2.0 but still honoured without a cursor; kept so older servers sort the same way.
    var order: SortDirection?
    var size: Int? = 500
    /// Page number for servers before v3.2.0.
    var page: Int?
    /// Paging token for servers from v3.2.0. Takes the place of `page` when set.
    var cursor: String?

    enum SortDirection: String, Encodable, Sendable { case asc, desc }

    /// Search filters only, as accepted by `POST /search/statistics`.
    var statistics: StatisticsSearch {
        StatisticsSearch(albumIds: albumIds, isNotInAlbum: isNotInAlbum, visibility: visibility, type: type, isFavorite: isFavorite)
    }

    private enum FlatKeys: String, CodingKey {
        case albumIds, isNotInAlbum, visibility, type, isFavorite, withExif, order, size, page
    }

    /// Without a cursor the search goes out with the flat filters above. With one it goes out in the newer
    /// shape (`filter` and `orderBy`), because the server answers 400 when a cursor comes with the flat
    /// filters. The flat fields stay on the value either way: the paging logic reads them.
    func encode(to encoder: any Encoder) throws {
        guard cursor == nil else {
            try ShapedSearch(self).encode(to: encoder)
            return
        }
        var container = encoder.container(keyedBy: FlatKeys.self)
        try container.encodeIfPresent(albumIds, forKey: .albumIds)
        try container.encodeIfPresent(isNotInAlbum, forKey: .isNotInAlbum)
        try container.encodeIfPresent(visibility, forKey: .visibility)
        try container.encodeIfPresent(type, forKey: .type)
        try container.encodeIfPresent(isFavorite, forKey: .isFavorite)
        try container.encodeIfPresent(withExif, forKey: .withExif)
        try container.encodeIfPresent(order, forKey: .order)
        try container.encodeIfPresent(size, forKey: .size)
        try container.encodeIfPresent(page, forKey: .page)
    }
}

/// `MetadataSearch` in the shape servers from v3.2.0 take with a cursor. Every filter is an object of its own;
/// the server rejects keys it doesn't know. The order's field is left out so it keeps its default, the
/// creation date, which is what the flat search sorted by.
private nonisolated struct ShapedSearch: Encodable {
    struct Match<Value: Encodable & Sendable>: Encodable, Sendable {
        var eq: Value
    }

    struct Ids: Encodable, Sendable {
        var any: [String]

        private enum CodingKeys: String, CodingKey { case any }
    }

    struct Filter: Encodable, Sendable {
        var albumIds: Ids?
        /// "Not in any album" is `hasAlbums` false in this shape.
        var hasAlbums: Match<Bool>?
        var visibility: Match<AssetVisibility>?
        var type: Match<AssetType>?
        var isFavorite: Match<Bool>?

        var isEmpty: Bool {
            albumIds == nil && hasAlbums == nil && visibility == nil && type == nil && isFavorite == nil
        }
    }

    struct OrderBy: Encodable, Sendable {
        var direction: MetadataSearch.SortDirection
    }

    var filter: Filter?
    var orderBy: OrderBy?
    var withExif: Bool?
    var size: Int?
    var cursor: String?

    init(_ search: MetadataSearch) {
        var filter = Filter()
        filter.albumIds = search.albumIds.map { Ids(any: $0) }
        if search.isNotInAlbum == true { filter.hasAlbums = Match(eq: false) }
        filter.visibility = search.visibility.map { Match(eq: $0) }
        filter.type = search.type.map { Match(eq: $0) }
        filter.isFavorite = search.isFavorite.map { Match(eq: $0) }
        self.filter = filter.isEmpty ? nil : filter
        orderBy = search.order.map { OrderBy(direction: $0) }
        withExif = search.withExif
        size = search.size
        cursor = search.cursor
    }
}

/// Body for `POST /search/statistics`.
nonisolated struct StatisticsSearch: Encodable, Hashable, Sendable {
    var albumIds: [String]?
    var isNotInAlbum: Bool?
    var visibility: AssetVisibility?
    var type: AssetType?
    var isFavorite: Bool?
}

nonisolated struct SearchPage: Decodable, Sendable {
    var items: [Asset]
    var total: Int
    var nextPage: String?
    var nextCursor: String?

    var hasMore: Bool { nextCursor != nil || nextPage != nil }
}

extension SearchPage {
    private enum CodingKeys: String, CodingKey {
        case items, total, nextPage, nextCursor
    }

    /// Servers from v4 leave `total` out of the page. It then counts this page's items; the deck takes the
    /// statistics total when that is larger, so the real size still comes through.
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decode([Asset].self, forKey: .items)
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? items.count
        nextPage = try c.decodeIfPresent(String.self, forKey: .nextPage)
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
    }
}

nonisolated struct SearchResponse: Decodable, Sendable {
    var assets: SearchPage
}

nonisolated struct SearchStatistics: Decodable, Sendable {
    var total: Int
}

nonisolated struct CreateAlbumRequest: Encodable, Sendable {
    var albumName: String
    var description: String?
    var assetIds: [String]?
}

nonisolated struct BulkIDsRequest: Encodable, Sendable {
    var ids: [String]
}

nonisolated struct DeleteAssetsRequest: Encodable, Sendable {
    var ids: [String]
    /// False moves assets to the Immich trash; true deletes them permanently.
    var force: Bool
}

/// Body for `PUT /assets/{id}`. An empty description clears it.
nonisolated struct UpdateAssetRequest: Encodable, Sendable {
    var description: String
}

nonisolated struct UpdateAssetsRequest: Encodable, Sendable {
    var ids: [String]
    var isFavorite: Bool?
    var visibility: AssetVisibility?
    /// 1 to 5 stars.
    var rating: Int?
}

/// Body for `PUT /assets/{id}/edits` with a single rotation.
nonisolated struct RotateEditRequest: Encodable, Sendable {
    struct Edit: Encodable, Sendable {
        struct Parameters: Encodable, Sendable { var angle: Int }
        var action = "rotate"
        var parameters: Parameters
    }

    var edits: [Edit]

    init(angle: Int) {
        edits = [Edit(parameters: .init(angle: angle))]
    }
}

/// Body for `POST /people` and `PATCH /people/{id}` (`PUT` before Immich 4).
nonisolated struct PersonRequest: Encodable, Sendable {
    var name: String
}

/// Body for `PUT /faces/{personId}`: the face to give to the person named in the URL.
nonisolated struct ReassignFaceRequest: Encodable, Sendable {
    var id: String
}

/// Body for `DELETE /faces/{id}`. False hides the face for good, so a rescan doesn't find it again.
nonisolated struct DeleteFaceRequest: Encodable, Sendable {
    var force: Bool
}

/// Body for `POST /faces`: a face drawn by hand. The box is in the `imageWidth` x `imageHeight` pixel space.
nonisolated struct CreateFaceRequest: Encodable, Hashable, Sendable {
    var assetId: String
    var personId: String
    var imageWidth: Int
    var imageHeight: Int
    var x: Int
    var y: Int
    var width: Int
    var height: Int
}
