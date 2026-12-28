import Foundation
import Testing
@testable import Immich_Swipe_iOS

/// The people and faces calls, against the fake server (Android's `PeopleRepositoryTest`).
struct PeopleClientTests {
    /// Each test gets its own host, so suites running in parallel never share a fake server.
    let host = "people-\(UUID().uuidString.prefix(8).lowercased()).example.com"

    private var client: ImmichClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoutingServer.self]
        return ImmichClient(serverURL: URL(string: "https://\(host)")!, apiKey: "KEY", session: URLSession(configuration: configuration), retry: .none)
    }

    private var requests: [RoutingServer.Request] { RoutingServer.requests(host: host) }

    private static let faceJSON = #"{"id":"f1","imageWidth":1000,"imageHeight":500,"boundingBoxX1":100,"boundingBoxY1":50,"boundingBoxX2":300,"boundingBoxY2":250,"person":{"id":"p1","name":"Ann","thumbnailPath":"/t.jpg","isHidden":false},"sourceType":"machine-learning"}"#

    @Test func facesComeBackAsTheServerSentThem() async throws {
        RoutingServer.route(host: host) { _, _, _ in (200, "[\(Self.faceJSON),{\"id\":\"f2\",\"imageWidth\":1000,\"imageHeight\":500,\"boundingBoxX1\":0,\"boundingBoxY1\":0,\"boundingBoxX2\":10,\"boundingBoxY2\":10,\"person\":null}]") }

        let faces = try await client.getFaces(assetID: "a1")

        #expect(faces == [
            AssetFace(id: "f1", imageWidth: 1000, imageHeight: 500, boundingBoxX1: 100, boundingBoxY1: 50, boundingBoxX2: 300, boundingBoxY2: 250, person: Person(id: "p1", name: "Ann")),
            AssetFace(id: "f2", imageWidth: 1000, imageHeight: 500, boundingBoxX1: 0, boundingBoxY1: 0, boundingBoxX2: 10, boundingBoxY2: 10, person: nil),
        ])
        let request = try #require(requests.single)
        #expect(request.method == "GET" && request.path == "/api/faces")
        #expect(request.body["id"] as? String == "a1")
    }

    @Test func aFacesBoxIsAFractionOfItsPicture() {
        let face = AssetFace(id: "f", imageWidth: 1000, imageHeight: 500, boundingBoxX1: 100, boundingBoxY1: 50, boundingBoxX2: 300, boundingBoxY2: 250)
        #expect(face.box == FaceBox(left: 0.1, top: 0.1, right: 0.3, bottom: 0.5))
        let empty = AssetFace(id: "f", imageWidth: 0, imageHeight: 0, boundingBoxX1: 1, boundingBoxY1: 1, boundingBoxX2: 2, boundingBoxY2: 2)
        #expect(empty.box == FaceBox(left: 1, top: 1, right: 2, bottom: 2), "a zero-sized picture doesn't divide by zero")
    }

    @Test func everyPageOfPeopleIsRead() async throws {
        RoutingServer.route(host: host) { _, _, query in
            query["page"] as? String == "1"
                ? (200, #"{"people":[{"id":"p1","name":"Ann"}],"total":2,"hidden":0,"hasNextPage":true}"#)
                : (200, #"{"people":[{"id":"p2","name":"Bob"}],"total":2,"hidden":0,"hasNextPage":false}"#)
        }

        #expect(try await client.getAllPeople().map(\.id) == ["p1", "p2"])
        #expect(requests.map(\.path) == ["/api/people", "/api/people"])
        let first = try #require(requests.first)
        #expect(first.body["withHidden"] as? String == "false")
        #expect(first.body["size"] as? String == "500")
        #expect(requests.map { $0.body["page"] as? String } == ["1", "2"])
    }

    @Test func aServerThatLeavesThePagingOutGivesOnePage() async throws {
        RoutingServer.route(host: host) { _, _, _ in (200, #"{"people":[{"id":"p1","name":"Ann"}]}"#) }

        #expect(try await client.getAllPeople().map(\.id) == ["p1"])
        #expect(requests.count == 1)
    }

    @Test func aPageWithoutPeopleEndsTheLoopEvenWhenTheServerSaysThereIsMore() async throws {
        RoutingServer.route(host: host) { _, _, _ in (200, #"{"hasNextPage":true}"#) }

        #expect(try await client.getAllPeople().isEmpty)
        #expect(requests.count == 1)
    }

    @Test func aNewPersonIsCreatedWithATrimmedName() async throws {
        RoutingServer.route(host: host) { _, _, _ in (201, #"{"id":"p9","name":"Cat","isHidden":false}"#) }

        #expect(try await client.createPerson(name: "  Cat ") == Person(id: "p9", name: "Cat"))
        let request = try #require(requests.single)
        #expect(request.method == "POST" && request.path == "/api/people")
        #expect(request.body["name"] as? String == "Cat")
    }

    @Test func renamingSendsThePersonsIDAndTheTrimmedName() async throws {
        RoutingServer.route(host: host) { _, _, _ in (200, #"{"id":"p1","name":"Anna"}"#) }

        try await client.renamePerson(id: "p1", name: " Anna ")
        let request = try #require(requests.single)
        #expect(request.method == "PATCH" && request.path == "/api/people/p1")
        #expect(request.body["name"] as? String == "Anna")
    }

    @Test func renamingFallsBackToPutOnAServerBeforeImmich4() async throws {
        RoutingServer.route(host: host) { method, _, _ in method == "PUT" ? (200, #"{"id":"p1","name":"Anna"}"#) : (404, "{}") }

        try await client.renamePerson(id: "p1", name: "Anna")
        #expect(requests.map(\.method) == ["PATCH", "PUT"])
        #expect(requests.allSatisfy { $0.path == "/api/people/p1" && $0.body["name"] as? String == "Anna" })
    }

    /// The server reads the URL's id as the person and the body's id as the face, the opposite of what the path suggests.
    @Test func givingAFaceToAPersonPutsThePersonInThePathAndTheFaceInTheBody() async throws {
        RoutingServer.route(host: host) { _, _, _ in (200, #"{"id":"person1","name":"Ann"}"#) }

        try await client.assignFace(id: "face1", toPerson: "person1")
        let request = try #require(requests.single)
        #expect(request.method == "PUT" && request.path == "/api/faces/person1")
        #expect(request.body["id"] as? String == "face1")
    }

    @Test func removingAFaceIsASoftRemoval() async throws {
        RoutingServer.route(host: host) { _, _, _ in (204, "") }

        try await client.deleteFace(id: "face1")
        let request = try #require(requests.single)
        #expect(request.method == "DELETE" && request.path == "/api/faces/face1")
        #expect(request.body["force"] as? Bool == false)
    }

    @Test func aDrawnFaceIsSentWithItsBoxInTheGivenPixelSpace() async throws {
        RoutingServer.route(host: host) { _, _, _ in (201, "") }

        try await client.createFace(CreateFaceRequest(assetId: "a1", personId: "p1", imageWidth: 1000, imageHeight: 500, x: 100, y: 120, width: 200, height: 220))
        let request = try #require(requests.single)
        #expect(request.method == "POST" && request.path == "/api/faces")
        let body = request.body
        #expect(body["assetId"] as? String == "a1" && body["personId"] as? String == "p1")
        #expect([body["imageWidth"], body["imageHeight"], body["x"], body["y"], body["width"], body["height"]].map { $0 as? Int } == [1000, 500, 100, 120, 200, 220])
    }

    @Test func aRefusalCarriesTheStatusAndThePermissionTheServerNames() async throws {
        RoutingServer.route(host: host) { _, _, _ in (403, #"{"message":"Missing required permission: face.update","statusCode":403}"#) }

        await #expect(throws: ImmichError.http(status: 403, message: "Missing required permission: face.update")) {
            try await client.assignFace(id: "f1", toPerson: "p1")
        }
        let error = await #expect(throws: ImmichError.self) { try await client.deleteFace(id: "f1") }
        #expect(error?.missingPermission == "face.update")
        await #expect(throws: ImmichError.self) { try await client.createFace(CreateFaceRequest(assetId: "a", personId: "p", imageWidth: 1, imageHeight: 1, x: 0, y: 0, width: 1, height: 1)) }
        await #expect(throws: ImmichError.self) { try await client.getFaces(assetID: "a1") }
        await #expect(throws: ImmichError.self) { try await client.getAllPeople() }
        await #expect(throws: ImmichError.self) { try await client.createPerson(name: "Ann") }
        await #expect(throws: ImmichError.self) { try await client.renamePerson(id: "p1", name: "Ann") }
    }

    @Test func aPersonsPictureComesFromThePeopleThumbnail() {
        let url = client.url(for: .personThumbnail(personID: "p1"))
        #expect(url.absoluteString == "https://\(host)/api/people/p1/thumbnail")
    }
}

private extension Array {
    /// The only element, or nil when there are none or several.
    var single: Element? { count == 1 ? first : nil }
}
