import Foundation

/// The people and faces calls the editor makes. `ImmichClient` is the real one; tests pass a fake, as Android's
/// tests mock `PeopleRepository`.
nonisolated protocol PeopleService: Sendable {
    func getFaces(assetID: String) async throws -> [AssetFace]
    func getAllPeople() async throws -> [Person]
    func createPerson(name: String) async throws -> Person
    func renamePerson(id: String, name: String) async throws
    func assignFace(id faceID: String, toPerson personID: String) async throws
    func deleteFace(id: String) async throws
    func createFace(_ face: CreateFaceRequest) async throws
}

extension ImmichClient: PeopleService {}

/// Why a people request failed (Android's `PeopleError`).
nonisolated struct PeopleFailure: Equatable, Sendable {
    /// The permission the key lacks: the one the server names, or else the one the refused call needs, since
    /// the face and person permissions are optional and most keys don't have them.
    var missingPermission: String?
    /// The faces or the people couldn't be read, rather than a change saved.
    var duringLoad = false

    init(missingPermission: String? = nil, duringLoad: Bool = false) {
        self.missingPermission = missingPermission
        self.duringLoad = duringLoad
    }

    init(_ error: Error, needing permission: String, duringLoad: Bool = false) {
        if case ImmichError.http(status: 403, _) = error {
            missingPermission = error.missingPermission ?? permission
        }
        self.duringLoad = duringLoad
    }

    var message: String {
        if let missingPermission {
            String(localized: "Your API key is missing the \(missingPermission) permission.")
        } else if duringLoad {
            String(localized: "Couldn't load the faces. Check your connection and try again.", comment: "People editor: shown when the faces or the list of people couldn't be read.")
        } else {
            String(localized: "Couldn't save the change. Check your connection and try again.", comment: "People editor: shown when giving a face to a person, renaming, adding or removing a face failed.")
        }
    }
}

/// The faces Immich found on one photo, and the changes made to them (Android's `PeopleViewModel`): give a face
/// to a person or a new one, rename a person, draw a missed face, or remove a wrong one. Each change reads the
/// faces back (and the people, when it made or renamed one) so the editor shows what the server has.
///
/// Each time the editor opens it gets a new model for its photo, so there's no other photo's state to clear.
@Observable
final class PeopleModel {
    let assetID: String
    private let service: any PeopleService

    /// The faces are being read.
    private(set) var isLoading = true
    /// The people to pick from are being read. That can take several pages, so the faces don't wait for it.
    private(set) var isLoadingPeople = true
    /// A change is being saved.
    private(set) var isBusy = false
    private(set) var faces: [AssetFace] = []
    /// People made here, kept in the list even if a list read before they existed comes in later.
    private var createdPeople: [Person] = []
    /// The faces were read, so an empty list means the photo has none.
    private(set) var hasReadFaces = false
    /// The people were read, so a name that isn't in the list is really a new one.
    private(set) var hasReadPeople = false
    /// Why the people couldn't be read, for the picker. Kept apart from `failure`, which shows only the first one.
    private(set) var peopleFailure: PeopleFailure?
    /// Named people first, A to Z, then the unnamed ones, which Immich finds by the hundred.
    private(set) var people: [Person] = []
    var selectedFaceID: String?
    var failure: PeopleFailure?

    var selectedFace: AssetFace? { faces.first { $0.id == selectedFaceID } }

    init(assetID: String, service: any PeopleService) {
        self.assetID = assetID
        self.service = service
    }

    /// Reads the faces and the people together, and shows the faces as soon as they're in.
    func load() async {
        let service = service
        let assetID = assetID
        async let loadedPeople = Self.catching { try await service.getAllPeople() }
        do {
            faces = try await service.getFaces(assetID: assetID)
            hasReadFaces = true
        } catch is CancellationError {
        } catch {
            failure = failure ?? PeopleFailure(error, needing: "face.read", duringLoad: true)
        }
        isLoading = false

        finishLoadingPeople(await loadedPeople)
        if let peopleFailure { failure = failure ?? peopleFailure }
    }

    /// Reads the people again if they couldn't be read before. The picker does so each time it opens.
    func retryPeopleIfNeeded() async {
        guard !isLoadingPeople, !hasReadPeople else { return }
        isLoadingPeople = true
        peopleFailure = nil
        let service = service
        finishLoadingPeople(await Self.catching { try await service.getAllPeople() })
    }

    private func finishLoadingPeople(_ people: Result<[Person], any Error>) {
        // A change that read the people again in the meantime has the newer list.
        guard isLoadingPeople else { return }
        isLoadingPeople = false
        switch people {
        case .success(let people):
            show(people)
        case .failure(let error) where !(error is CancellationError):
            peopleFailure = PeopleFailure(error, needing: "person.read", duringLoad: true)
        case .failure:
            break
        }
    }

    /// Fills the picker with the server's list. It leaves out some people, such as those only on archived photos,
    /// so the named ones on this photo and the ones made here are added; "Create" would make them a second time.
    private func show(_ read: [Person]) {
        var people = read
        for person in faces.compactMap(\.person) + createdPeople where person.displayName != nil {
            if !people.contains(where: { $0.id == person.id }) { people.append(person) }
        }
        self.people = Self.sortedForPicker(people)
        hasReadPeople = true
    }

    func assign(faceID: String, to person: Person) async {
        await change {
            try await Self.step("face.update") { try await self.service.assignFace(id: faceID, toPerson: person.id) }
        }
    }

    /// Makes the person, then gives them the face. A person that couldn't be made isn't given anything.
    func assign(faceID: String, toNewPersonNamed name: String) async {
        await change(reloadPeople: true) {
            let person = try await Self.step("person.create") { try await self.service.createPerson(name: name) }
            self.remember(person)
            try await Self.step("face.update") { try await self.service.assignFace(id: faceID, toPerson: person.id) }
        }
    }

    func rename(personID: String, to name: String) async {
        await change(reloadPeople: true) {
            try await Self.step("person.update") { try await self.service.renamePerson(id: personID, name: name) }
            if let index = self.createdPeople.firstIndex(where: { $0.id == personID }) {
                self.createdPeople[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    /// Removes the face. Immich remembers that, so it isn't found again when the photo is scanned again.
    func deleteFace(id: String) async {
        await change {
            try await Self.step("face.delete") { try await self.service.deleteFace(id: id) }
        }
    }

    /// Adds a face drawn by hand. `pixelSize` is the pixel space the server gets the box in.
    func addFace(for personID: String, box: FaceBox, pixelSize: PixelSize) async {
        let request = Self.faceRequest(assetID: assetID, personID: personID, box: box, pixelSize: pixelSize)
        await change {
            try await Self.step("face.create") { try await self.service.createFace(request) }
        }
    }

    func addFace(forNewPersonNamed name: String, box: FaceBox, pixelSize: PixelSize) async {
        let assetID = assetID
        await change(reloadPeople: true) {
            let person = try await Self.step("person.create") { try await self.service.createPerson(name: name) }
            self.remember(person)
            let request = Self.faceRequest(assetID: assetID, personID: person.id, box: box, pixelSize: pixelSize)
            try await Self.step("face.create") { try await self.service.createFace(request) }
        }
    }

    /// Adds a person just made to the picker straight away, so "Create" isn't offered for the name again even
    /// if a later step fails or the people can't be read back.
    private func remember(_ person: Person) {
        createdPeople.append(person)
        if !people.contains(where: { $0.id == person.id }) {
            people = Self.sortedForPicker(people + [person])
        }
    }

    /// Runs a change, then reads the faces (and the people, if `reloadPeople`) back. On a failure the faces stay
    /// as they were and the failure is shown; the people are still read back, as a person may have been made
    /// before the step that failed. The selection goes once its face has.
    private func change(reloadPeople: Bool = false, _ action: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        failure = nil
        defer { isBusy = false }
        var succeeded = true
        do {
            try await action()
        } catch let refused as Refused {
            failure = refused.failure
            succeeded = false
        } catch {
            failure = PeopleFailure()
            succeeded = false
        }
        if succeeded {
            do {
                faces = try await service.getFaces(assetID: assetID)
                hasReadFaces = true
            } catch is CancellationError {
            } catch {
                // Saved, but what's shown may be out of date.
                failure = PeopleFailure(error, needing: "face.read", duringLoad: true)
            }
        }
        if reloadPeople, let people = try? await service.getAllPeople() {
            show(people)
            isLoadingPeople = false
            peopleFailure = nil
        }
        if let selectedFaceID, !faces.contains(where: { $0.id == selectedFaceID }) {
            self.selectedFaceID = nil
        }
    }

    /// A failed call, with the permission it needs, so a bare refusal can still say which one is missing.
    private struct Refused: Error {
        let failure: PeopleFailure
    }

    private static func step<T>(_ permission: String, _ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch {
            throw Refused(failure: PeopleFailure(error, needing: permission))
        }
    }

    private nonisolated static func catching<T: Sendable>(_ work: @Sendable () async throws -> T) async -> Result<T, any Error> {
        do {
            return .success(try await work())
        } catch {
            return .failure(error)
        }
    }

    // MARK: Pure helpers

    /// A picture's size in pixels.
    nonisolated struct PixelSize: Hashable, Sendable {
        var width: Int
        var height: Int
    }

    /// Named people first, A to Z; the unnamed ones last.
    nonisolated static func sortedForPicker(_ people: [Person]) -> [Person] {
        people.sorted { a, b in
            switch (a.displayName, b.displayName) {
            case let (a?, b?): a.localizedCaseInsensitiveCompare(b) == .orderedAscending
            case (.some, nil): true
            case (nil, _): false
            }
        }
    }

    /// The pixel space a drawn face is sent in: the existing faces' picture, so every box on the photo shares
    /// one space, or else the picture that was loaded, or else 1000 pixels high at the photo's proportions.
    nonisolated static func pixelSize(faces: [AssetFace], loaded: CGSize?, aspectRatio: CGFloat) -> PixelSize {
        if let picture = facesPicture(faces) { return picture }
        if let loaded, loaded.width > 0, loaded.height > 0 {
            return PixelSize(width: Int(loaded.width.rounded()), height: Int(loaded.height.rounded()))
        }
        return PixelSize(width: max(Int(1000 * aspectRatio), 1), height: 1000)
    }

    /// The picture the faces' boxes are in: the first face's that has a real size. Nil when none has.
    nonisolated static func facesPicture(_ faces: [AssetFace]) -> PixelSize? {
        faces.first { $0.imageWidth > 0 && $0.imageHeight > 0 }.map { PixelSize(width: $0.imageWidth, height: $0.imageHeight) }
    }

    /// The drawn box in pixels. A box too small to round to a pixel is still one pixel wide and high.
    nonisolated static func faceRequest(assetID: String, personID: String, box: FaceBox, pixelSize: PixelSize) -> CreateFaceRequest {
        let width = Double(pixelSize.width)
        let height = Double(pixelSize.height)
        return CreateFaceRequest(
            assetId: assetID,
            personId: personID,
            imageWidth: pixelSize.width,
            imageHeight: pixelSize.height,
            x: Int((box.left * width).rounded()),
            y: Int((box.top * height).rounded()),
            width: max(Int(((box.right - box.left) * width).rounded()), 1),
            height: max(Int(((box.bottom - box.top) * height).rounded()), 1)
        )
    }

    /// Turns a drag on a `size` picture into a box, clamped to the picture. Nil for a drag too short either way
    /// to be a face rather than a tap (3% of the picture, as on Android).
    nonisolated static func drawnBox(from start: CGPoint, to end: CGPoint, in size: CGSize) -> FaceBox? {
        guard size.width > 0, size.height > 0 else { return nil }
        func clamp(_ value: CGFloat) -> Double { Double(min(max(value, 0), 1)) }
        let box = FaceBox(
            left: clamp(min(start.x, end.x) / size.width),
            top: clamp(min(start.y, end.y) / size.height),
            right: clamp(max(start.x, end.x) / size.width),
            bottom: clamp(max(start.y, end.y) / size.height)
        )
        guard box.right - box.left > minDrawnFraction, box.bottom - box.top > minDrawnFraction else { return nil }
        return box
    }

    nonisolated static let minDrawnFraction = 0.03
}
