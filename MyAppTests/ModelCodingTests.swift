import Foundation
import Testing
@testable import Immich_Swipe_iOS

struct ModelCodingTests {
    private func decodeAsset(_ json: String) throws -> Asset {
        try JSONDecoder().decode(Asset.self, from: Data(json.utf8))
    }

    @Test func decodesCurrentServerAsset() throws {
        let asset = try decodeAsset("""
        {"id":"a","ownerId":"u","fileCreatedAt":"2024-01-02T03:04:05.000Z","type":"VIDEO","duration":5250,
         "isFavorite":true,"isArchived":false,"isTrashed":false,"isEdited":true,"visibility":"locked",
         "originalFileName":"clip.MOV","exifInfo":{"fileSizeInByte":1234,"dateTimeOriginal":"2023-12-31T23:00:00.000Z","description":"At the beach"}}
        """)
        #expect(asset.type == .video)
        #expect(asset.exifInfo?.description == "At the beach")
        #expect(asset.durationMilliseconds == 5250)
        #expect(asset.isLocked)
        #expect(asset.isEdited)
        #expect(asset.fileSize == 1234)
        #expect(asset.effectiveDate == "2023-12-31T23:00:00.000Z")
        #expect(!asset.isGIF)
    }

    @Test func readsTheStarRatingAndGivesRejectsAndMissingOnesNone() throws {
        func stars(_ exif: String) throws -> Int {
            try decodeAsset(#"{"id":"a","ownerId":"u","fileCreatedAt":"2024-01-02","type":"IMAGE"\#(exif)}"#).starRating
        }
        #expect(try stars(#","exifInfo":{"rating":4}"#) == 4)
        #expect(try stars(#","exifInfo":{"rating":5}"#) == 5)
        // -1 marks a reject on servers that have them; there are no stars to show.
        #expect(try stars(#","exifInfo":{"rating":-1}"#) == 0)
        #expect(try stars(#","exifInfo":{"rating":9}"#) == 0)
        #expect(try stars(#","exifInfo":{"fileSizeInByte":1}"#) == 0)
        #expect(try stars("") == 0)
    }

    @Test func decodesLegacyServerAsset() throws {
        let asset = try decodeAsset("""
        {"id":"b","ownerId":"u","fileCreatedAt":"2024-01-02T03:04:05.000Z","type":"IMAGE",
         "duration":"0:01:02.500000","isFavorite":false,"isArchived":true,"isTrashed":false,"originalFileName":"cat.GIF"}
        """)
        #expect(asset.durationMilliseconds == 62_500)
        #expect(asset.isArchived)
        #expect(asset.visibility == nil)
        #expect(asset.isGIF)
        #expect(asset.effectiveDate == "2024-01-02T03:04:05.000Z")
    }

    @Test func toleratesUnknownEnumValuesAndMissingFields() throws {
        let asset = try decodeAsset("""
        {"id":"c","ownerId":"u","fileCreatedAt":"x","type":"PANORAMA","duration":null,"visibility":"somethingNew"}
        """)
        #expect(asset.type == .other)
        #expect(asset.visibility == nil)
        #expect(asset.durationMilliseconds == nil)
        #expect(!asset.isFavorite)
    }

    @Test func blankEXIFDateFallsBackToFileDate() throws {
        let asset = try decodeAsset("""
        {"id":"d","ownerId":"u","fileCreatedAt":"2024-05-05","type":"IMAGE","exifInfo":{"dateTimeOriginal":""}}
        """)
        #expect(asset.effectiveDate == "2024-05-05")
    }

    @Test func searchBodyLeavesOutNilFields() throws {
        let body = String(decoding: try JSONEncoder().encode(MetadataSearch(isNotInAlbum: true, visibility: .timeline, order: .desc)), as: UTF8.self)
        #expect(body.contains(#""isNotInAlbum":true"#))
        #expect(body.contains(#""visibility":"timeline""#))
        #expect(!body.contains("albumIds"))
        #expect(!body.contains("cursor"))
        #expect(!body.contains("page"))
    }

    private func json(_ search: MetadataSearch) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(search)) as? [String: Any])
    }

    @Test func aCursorSearchIsSentInTheNewShapeWithoutTheFlatFilters() throws {
        let body = try json(MetadataSearch(albumIds: ["a"], isNotInAlbum: true, visibility: .timeline, type: .image, isFavorite: true, order: .asc, cursor: "c1"))
        #expect(body["cursor"] as? String == "c1")
        #expect(body["size"] as? Int == 500 && body["withExif"] as? Bool == true)
        #expect((body["orderBy"] as? [String: Any])?["direction"] as? String == "asc")
        let filter = try #require(body["filter"] as? [String: Any])
        #expect((filter["albumIds"] as? [String: Any])?["any"] as? [String] == ["a"])
        #expect((filter["hasAlbums"] as? [String: Any])?["eq"] as? Bool == false)
        #expect((filter["visibility"] as? [String: Any])?["eq"] as? String == "timeline")
        #expect((filter["type"] as? [String: Any])?["eq"] as? String == "IMAGE")
        #expect((filter["isFavorite"] as? [String: Any])?["eq"] as? Bool == true)
        // The server answers 400 when any of these comes with a cursor.
        for key in ["albumIds", "isNotInAlbum", "visibility", "type", "isFavorite", "order", "page"] {
            #expect(body[key] == nil, "\(key) must not be sent with a cursor")
        }
    }

    @Test func aCursorSearchWithNothingToFilterByHasNoFilter() throws {
        let body = try json(MetadataSearch(cursor: "c1"))
        #expect(body["filter"] == nil && body["orderBy"] == nil)
        #expect(body["cursor"] as? String == "c1")
    }

    @Test func virtualAndSkipAlbumsAreVirtual() {
        #expect(Album(id: Album.virtualAllID, albumName: "All", assetCount: 0).isVirtual)
        #expect(Album(id: "x", albumName: "skip", assetCount: 0).isVirtual)
        #expect(!Album(id: "x", albumName: "Holidays", assetCount: 0).isVirtual)
    }
}

struct PagingTests {
    private let base = MetadataSearch()

    @Test func prefersCursorWhenServerSendsOne() {
        let next = base.next(after: SearchPage(items: [], total: 0, nextPage: "2", nextCursor: "abc"))
        #expect(next?.cursor == "abc")
        #expect(next?.page == nil)
    }

    @Test func fallsBackToPageNumbers() {
        let next = base.next(after: SearchPage(items: [], total: 0, nextPage: "2", nextCursor: nil))
        #expect(next?.page == 2)
        #expect(next?.cursor == nil)
    }

    @Test func stopsOnLastPage() {
        #expect(base.next(after: SearchPage(items: [], total: 0, nextPage: nil, nextCursor: nil)) == nil)
    }

    @Test func aPageWithoutATotalCountsItsItems() throws {
        let response = try JSONDecoder().decode(SearchResponse.self, from: Data("""
        {"assets":{"items":[{"id":"a","ownerId":"u","fileCreatedAt":"2024-01-02T03:04:05.000Z","type":"IMAGE"}],
         "nextCursor":"abc"}}
        """.utf8))
        #expect(response.assets.items.map(\.id) == ["a"])
        #expect(response.assets.total == 1)
        #expect(response.assets.nextCursor == "abc")
    }
}
