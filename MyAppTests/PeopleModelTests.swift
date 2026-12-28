import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import Immich_Swipe_iOS

/// Stands in for the server's people and faces calls, as Android's tests mock `PeopleRepository`. Each answer
/// can be changed between steps, and `peopleGate` holds the people list back until it's opened.
private nonisolated final class FakePeopleService: PeopleService {
    struct State: Sendable {
        var faces: Result<[AssetFace], ImmichError> = .success([])
        var people: Result<[Person], ImmichError> = .success([])
        var created: Result<Person, ImmichError> = .success(Person(id: "new", name: "New"))
        var change: Result<Void, ImmichError> = .success(())
        var calls: [String] = []
        var createdFaces: [CreateFaceRequest] = []
    }

    let state = Mutex(State())
    /// While set, the people list waits for `openPeopleGate()`.
    private let gate = Mutex<(closed: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

    func closePeopleGate() { gate.withLock { $0.closed = true } }

    func openPeopleGate() {
        let waiting = gate.withLock { gate in
            gate.closed = false
            defer { gate.waiting = [] }
            return gate.waiting
        }
        waiting.forEach { $0.resume() }
    }

    func update(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
    var calls: [String] { state.withLock { $0.calls } }
    var createdFaces: [CreateFaceRequest] { state.withLock { $0.createdFaces } }

    private func record(_ call: String) { state.withLock { $0.calls.append(call) } }

    func getFaces(assetID: String) async throws -> [AssetFace] {
        record("getFaces \(assetID)")
        return try state.withLock { $0.faces }.get()
    }

    func getAllPeople() async throws -> [Person] {
        // Recorded and read together, before waiting: once a test sees the call, the answer is fixed, so a change
        // made afterwards doesn't reach this load's answer.
        let answer = state.withLock { state in
            state.calls.append("getAllPeople")
            return state.people
        }
        await withCheckedContinuation { continuation in
            let wait = gate.withLock { gate in
                if gate.closed { gate.waiting.append(continuation) }
                return gate.closed
            }
            if !wait { continuation.resume() }
        }
        return try answer.get()
    }

    func createPerson(name: String) async throws -> Person {
        record("createPerson \(name)")
        return try state.withLock { $0.created }.get()
    }

    func renamePerson(id: String, name: String) async throws {
        record("renamePerson \(id) \(name)")
        try state.withLock { $0.change }.get()
    }

    func assignFace(id faceID: String, toPerson personID: String) async throws {
        record("assignFace \(faceID) \(personID)")
        try state.withLock { $0.change }.get()
    }

    func deleteFace(id: String) async throws {
        record("deleteFace \(id)")
        try state.withLock { $0.change }.get()
    }

    func createFace(_ face: CreateFaceRequest) async throws {
        record("createFace \(face.personId)")
        try state.withLock { state in
            state.createdFaces.append(face)
            return state.change
        }.get()
    }
}

/// The people editor's model (Android's `PeopleViewModelTest`).
@MainActor
struct PeopleModelTests {
    private let ann = Person(id: "p1", name: "Ann")
    private let bob = Person(id: "p2", name: "Bob")
    private let unnamed = Person(id: "p3", name: "")

    /// A 1000 x 500 picture, so a box's pixels are easy to check by eye.
    private func face(_ id: String, _ person: Person? = nil) -> AssetFace {
        AssetFace(id: id, imageWidth: 1000, imageHeight: 500, boundingBoxX1: 100, boundingBoxY1: 50, boundingBoxX2: 300, boundingBoxY2: 250, person: person)
    }

    private func refused(_ permission: String) -> ImmichError {
        .http(status: 403, message: "Missing required permission: \(permission)")
    }

    private let service = FakePeopleService()

    private func loaded(faces: [AssetFace]? = nil, people: [Person]? = nil) async -> PeopleModel {
        let faces = faces ?? [face("f1", ann)]
        let people = people ?? [bob, unnamed, ann]
        service.update {
            $0.faces = .success(faces)
            $0.people = .success(people)
        }
        let model = PeopleModel(assetID: "a1", service: service)
        await model.load()
        return model
    }

    @Test func loadingShowsTheFacesAndThePeopleNamedOnesFirst() async {
        let model = await loaded()

        #expect(!model.isLoading && !model.isLoadingPeople)
        #expect(model.hasReadFaces)
        #expect(model.faces.map(\.id) == ["f1"])
        #expect(model.people == [ann, bob, unnamed])
        #expect(model.failure == nil)
    }

    @Test func aRefusedLoadNamesTheMissingPermissionAndStillShowsWhatItCouldRead() async {
        service.update {
            $0.faces = .failure(refused("face.read"))
            $0.people = .success([ann])
        }
        let model = PeopleModel(assetID: "a1", service: service)

        await model.load()

        #expect(!model.isLoading)
        #expect(model.faces.isEmpty)
        #expect(!model.hasReadFaces, "so the editor doesn't claim the photo has no faces")
        #expect(model.people == [ann])
        #expect(model.failure == PeopleFailure(missingPermission: "face.read", duringLoad: true))
        #expect(model.failure?.message == "Your API key is missing the face.read permission.")
    }

    @Test func aBareRefusalNamesThePermissionTheCallNeeds() async {
        service.update {
            $0.people = .failure(.http(status: 403, message: "Forbidden"))
        }
        let model = PeopleModel(assetID: "a1", service: service)

        await model.load()

        #expect(model.failure == PeopleFailure(missingPermission: "person.read", duringLoad: true))
    }

    @Test func theFacesShowWhileThePeopleAreStillLoading() async {
        service.update {
            $0.faces = .success([face("f1", ann)])
            $0.people = .success([bob, ann])
        }
        service.closePeopleGate()
        let model = PeopleModel(assetID: "a1", service: service)

        let loading = Task { await model.load() }
        // The people are read in a child task, which may start after the faces are in; wait for its call too.
        while model.isLoading || !service.calls.contains("getAllPeople") { await Task.yield() }

        #expect(model.isLoadingPeople)
        #expect(model.faces.map(\.id) == ["f1"])

        service.openPeopleGate()
        await loading.value

        #expect(!model.isLoadingPeople)
        #expect(model.people == [ann, bob])
    }

    @Test func peopleReloadedByAChangeAreNotOverwrittenByTheFirstLoad() async {
        let cat = Person(id: "p9", name: "Cat")
        service.update {
            $0.faces = .success([face("f1")])
            $0.people = .success([ann])
        }
        service.closePeopleGate()
        let model = PeopleModel(assetID: "a1", service: service)
        let loading = Task { await model.load() }
        // The people are read in a child task, which may start after the faces are in; wait for its call too.
        while model.isLoading || !service.calls.contains("getAllPeople") { await Task.yield() }

        service.update {
            $0.created = .success(cat)
            $0.people = .success([ann, cat])
        }
        let change = Task { await model.assign(faceID: "f1", toNewPersonNamed: "Cat") }
        // The change's own people reload waits at the gate too; opening it lets both through.
        while service.calls.filter({ $0 == "getAllPeople" }).count < 2 { await Task.yield() }
        service.openPeopleGate()
        await change.value
        await loading.value

        #expect(model.people == [ann, cat])
        #expect(!model.isLoadingPeople)
    }

    @Test func aFailedLoadForAnotherReasonNamesNoPermission() async {
        service.update {
            $0.faces = .failure(.http(status: 500, message: nil))
            $0.people = .failure(.http(status: 500, message: nil))
        }
        let model = PeopleModel(assetID: "a1", service: service)

        await model.load()

        #expect(model.failure == PeopleFailure(missingPermission: nil, duringLoad: true))
        #expect(model.failure?.message == "Couldn't load the faces. Check your connection and try again.")
        #expect(!model.isLoading)
    }

    @Test func givingAFaceToAPersonReadsTheFacesBack() async {
        let model = await loaded()
        service.update { $0.faces = .success([face("f1", bob)]) }
        model.selectedFaceID = "f1"

        await model.assign(faceID: "f1", to: bob)

        #expect(service.calls.contains("assignFace f1 p2"))
        #expect(model.faces.single?.person == bob)
        #expect(model.selectedFaceID == "f1")
        #expect(!model.isBusy)
        #expect(model.failure == nil)
    }

    @Test func aFaceCanBeGivenToANewPerson() async {
        let cat = Person(id: "p9", name: "Cat")
        let model = await loaded()
        service.update {
            $0.created = .success(cat)
            $0.faces = .success([face("f1", cat)])
            $0.people = .success([ann, bob, cat])
        }

        await model.assign(faceID: "f1", toNewPersonNamed: "Cat")

        #expect(model.faces.single?.person == cat)
        #expect(model.people == [ann, bob, cat])
        #expect(service.calls.suffix(4) == ["createPerson Cat", "assignFace f1 p9", "getFaces a1", "getAllPeople"])
    }

    @Test func aPersonThatCouldNotBeCreatedIsNotGivenTheFace() async {
        let model = await loaded()
        service.update { $0.created = .failure(refused("person.create")) }

        await model.assign(faceID: "f1", toNewPersonNamed: "Cat")

        #expect(!service.calls.contains { $0.hasPrefix("assignFace") })
        #expect(model.failure == PeopleFailure(missingPermission: "person.create"))
        #expect(!model.isBusy)
    }

    @Test func aPersonMadeBeforeAFailedStepIsInThePickerAndTheFirstLoadDoesntDropIt() async {
        let cat = Person(id: "p9", name: "Cat")
        service.update {
            $0.faces = .success([face("f1")])
            $0.people = .success([ann])
        }
        service.closePeopleGate()
        let model = PeopleModel(assetID: "a1", service: service)
        let loading = Task { await model.load() }
        // The people are read in a child task, which may start after the faces are in; wait for its call too.
        while model.isLoading || !service.calls.contains("getAllPeople") { await Task.yield() }

        // Made, but not given the face; and the people can't be read back either.
        service.update {
            $0.created = .success(cat)
            $0.change = .failure(refused("face.update"))
            $0.people = .failure(.http(status: 500, message: nil))
        }
        let change = Task { await model.assign(faceID: "f1", toNewPersonNamed: "Cat") }
        while service.calls.filter({ $0 == "getAllPeople" }).count < 2 { await Task.yield() }
        #expect(model.people.contains(cat), "in the picker straight away")
        service.openPeopleGate()
        await change.value
        await loading.value

        #expect(model.failure == PeopleFailure(missingPermission: "face.update"))
        #expect(model.people == [ann, cat], "the first load's older list keeps the new person")
        #expect(!model.isLoadingPeople)
    }

    @Test func peopleThatCantBeReadSaySoInThePickerEvenAfterAFaceFailure() async {
        service.update {
            $0.faces = .failure(refused("face.read"))
            $0.people = .failure(refused("person.read"))
        }
        let model = PeopleModel(assetID: "a1", service: service)
        await model.load()

        #expect(model.failure == PeopleFailure(missingPermission: "face.read", duringLoad: true))
        #expect(model.peopleFailure == PeopleFailure(missingPermission: "person.read", duringLoad: true))
        #expect(!model.hasReadPeople, "so the picker doesn't offer to create a name that may exist")

        service.update { $0.people = .success([ann]) }
        await model.retryPeopleIfNeeded()
        #expect(model.people == [ann] && model.hasReadPeople && model.peopleFailure == nil)

        let calls = service.calls.count
        await model.retryPeopleIfNeeded()
        #expect(service.calls.count == calls, "read once is enough")
    }

    /// Immich's list leaves out people who are only on archived photos.
    @Test func peopleTheServersListLeavesOutAreStillInThePicker() async {
        let old = Person(id: "p8", name: "Old"), cat = Person(id: "p9", name: "Cat")
        service.update {
            $0.faces = .success([face("f1", old), face("f2")])
            $0.people = .success([ann])
            $0.created = .success(cat)
        }
        let model = PeopleModel(assetID: "a1", service: service)
        await model.load()
        #expect(model.people == [ann, old], "someone on this photo")

        await model.assign(faceID: "f2", toNewPersonNamed: "Cat")
        #expect(model.people == [ann, cat, old], "someone just made")

        await model.rename(personID: "p9", to: " Dog ")
        #expect(model.people.map(\.name) == ["Ann", "Dog", "Old"], "by the new name")
    }

    @Test func aFailedStepStillReadsThePeopleBack() async {
        let cat = Person(id: "p9", name: "Cat")
        let model = await loaded()
        service.update {
            $0.created = .success(cat)
            $0.change = .failure(.http(status: 500, message: nil))
            $0.people = .success([ann, bob, cat])
        }

        await model.addFace(forNewPersonNamed: "Cat", box: FaceBox(left: 0.1, top: 0.2, right: 0.3, bottom: 0.6), pixelSize: .init(width: 1000, height: 500))

        #expect(service.calls.last == "getAllPeople")
        #expect(model.people == [ann, bob, cat])
        #expect(model.failure == PeopleFailure())
    }

    @Test func facesThatCantBeReadBackAfterAChangeSaySo() async {
        let model = await loaded()
        service.update { $0.faces = .failure(.http(status: 500, message: nil)) }

        await model.assign(faceID: "f1", to: bob)

        #expect(model.failure == PeopleFailure(duringLoad: true))
        #expect(model.faces.single?.person == ann, "the last faces read stay")
    }

    @Test func aRefusedChangeKeepsTheFacesAndCanBeDismissed() async {
        let model = await loaded()
        service.update { $0.change = .failure(.http(status: 403, message: nil)) }

        await model.assign(faceID: "f1", to: bob)

        #expect(model.faces.single?.person == ann)
        #expect(model.failure == PeopleFailure(missingPermission: "face.update"), "a bare 403 names what assigning needs")

        model.failure = nil
        #expect(model.failure == nil)
    }

    @Test func aChangeThatFailsForAnotherReasonSaysToTryAgain() async {
        let model = await loaded()
        service.update { $0.change = .failure(.http(status: 500, message: nil)) }

        await model.deleteFace(id: "f1")

        #expect(model.failure == PeopleFailure())
        #expect(model.failure?.message == "Couldn't save the change. Check your connection and try again.")
    }

    @Test func removingAFaceClearsTheSelection() async {
        let model = await loaded()
        service.update { $0.faces = .success([]) }
        model.selectedFaceID = "f1"

        await model.deleteFace(id: "f1")

        #expect(service.calls.contains("deleteFace f1"))
        #expect(model.faces.isEmpty)
        #expect(model.selectedFaceID == nil)
    }

    @Test func renamingAPersonReloadsTheFacesAndThePeople() async {
        let model = await loaded()
        let anna = Person(id: "p1", name: "Anna")
        service.update {
            $0.faces = .success([face("f1", anna)])
            $0.people = .success([bob, anna])
        }

        await model.rename(personID: "p1", to: "Anna")

        #expect(service.calls.contains("renamePerson p1 Anna"))
        #expect(model.faces.single?.person == anna)
        #expect(model.people == [anna, bob])
    }

    @Test func aDrawnFaceIsSentInPixelsOfTheFacesPicture() async {
        let model = await loaded()

        await model.addFace(for: "p1", box: FaceBox(left: 0.1, top: 0.2, right: 0.3, bottom: 0.6), pixelSize: .init(width: 1000, height: 500))

        #expect(service.createdFaces == [CreateFaceRequest(assetId: "a1", personId: "p1", imageWidth: 1000, imageHeight: 500, x: 100, y: 100, width: 200, height: 200)])
        #expect(model.failure == nil)
    }

    @Test func aDrawnFaceForANewPersonCreatesThePersonFirst() async {
        let model = await loaded()
        service.update { $0.created = .success(Person(id: "p9", name: "Cat")) }

        await model.addFace(forNewPersonNamed: "Cat", box: FaceBox(left: 0.1, top: 0.2, right: 0.3, bottom: 0.6), pixelSize: .init(width: 1000, height: 500))

        #expect(service.calls.contains("createPerson Cat"))
        #expect(service.createdFaces.map(\.personId) == ["p9"])
        #expect(service.createdFaces.first?.x == 100)
    }

    @Test func aRefusedDrawnFaceNamesFaceCreate() async {
        let model = await loaded()
        service.update { $0.change = .failure(.http(status: 403, message: nil)) }

        await model.addFace(for: "p1", box: FaceBox(left: 0.1, top: 0.2, right: 0.3, bottom: 0.6), pixelSize: .init(width: 1000, height: 500))

        #expect(model.failure == PeopleFailure(missingPermission: "face.create"))
    }

    @Test func aBoxThatRoundsToNothingIsStillAtLeastOnePixel() {
        let request = PeopleModel.faceRequest(assetID: "a1", personID: "p1", box: FaceBox(left: 0.1, top: 0.2, right: 0.1, bottom: 0.2), pixelSize: .init(width: 1000, height: 500))
        #expect(request == CreateFaceRequest(assetId: "a1", personId: "p1", imageWidth: 1000, imageHeight: 500, x: 100, y: 100, width: 1, height: 1))
    }

    @Test func aDrawnFaceSharesTheExistingFacesPixelSpace() {
        #expect(PeopleModel.pixelSize(faces: [face("f1")], loaded: CGSize(width: 1440, height: 720), aspectRatio: 2) == .init(width: 1000, height: 500))
        #expect(PeopleModel.pixelSize(faces: [], loaded: CGSize(width: 1440, height: 720), aspectRatio: 2) == .init(width: 1440, height: 720))
        #expect(PeopleModel.pixelSize(faces: [], loaded: nil, aspectRatio: 1.5) == .init(width: 1500, height: 1000))
        let sizeless = AssetFace(id: "f0", imageWidth: 0, imageHeight: 0, boundingBoxX1: 0, boundingBoxY1: 0, boundingBoxX2: 0, boundingBoxY2: 0)
        #expect(PeopleModel.pixelSize(faces: [sizeless], loaded: CGSize(width: 1440, height: 720), aspectRatio: 2) == .init(width: 1440, height: 720), "a face without a picture size is skipped")
        #expect(PeopleModel.facesPicture([sizeless, face("f1")]) == .init(width: 1000, height: 500))
        #expect(PeopleModel.facesPicture([sizeless]) == nil)
    }

    @Test func aDragTurnsIntoABoxClampedToThePicture() throws {
        let size = CGSize(width: 200, height: 100)
        let box = try #require(PeopleModel.drawnBox(from: CGPoint(x: 150, y: 80), to: CGPoint(x: 250, y: -10), in: size))
        #expect(box == FaceBox(left: 0.75, top: 0, right: 1, bottom: 0.8), "dragged up and left, and past the edges")
        #expect(PeopleModel.drawnBox(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 12, y: 60), in: size) == nil, "too narrow to be a face")
        #expect(PeopleModel.drawnBox(from: .zero, to: CGPoint(x: 50, y: 50), in: .zero) == nil)
    }

    @Test func namedPeopleComeFirstAToZ() {
        let sorted = PeopleModel.sortedForPicker([unnamed, Person(id: "z", name: "zoe"), bob, Person(id: "n", name: nil), ann])
        #expect(sorted.map(\.id) == ["p1", "p2", "z", "p3", "n"] || sorted.map(\.id) == ["p1", "p2", "z", "n", "p3"])
        #expect(sorted.prefix(3).map(\.id) == ["p1", "p2", "z"])
    }

    @Test func eachEditorStartsOverOnItsOwnPhoto() async {
        let first = await loaded()
        first.selectedFaceID = "f1"
        service.update { $0.faces = .success([]) }

        let second = PeopleModel(assetID: "a2", service: service)
        await second.load()

        #expect(second.assetID == "a2")
        #expect(second.faces.isEmpty)
        #expect(second.selectedFaceID == nil)
        #expect(service.calls.contains("getFaces a2"))
    }
}

private extension Array {
    var single: Element? { count == 1 ? first : nil }
}
