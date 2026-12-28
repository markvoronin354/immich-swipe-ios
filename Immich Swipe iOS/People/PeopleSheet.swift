import SwiftUI

/// Shows the faces Immich found on a photo, boxed over it (Android's `PeopleDialog`). A face can be given to a
/// person or a new one, its person renamed, or the face removed, and a face Immich missed can be drawn by hand.
/// Every change is saved on the server straight away.
///
/// The photo is the server's edited preview: the faces' boxes are in the edited picture's pixels, so on a
/// rotated photo the unedited one would put them in the wrong place.
struct PeopleSheet: View {
    private let imageRequest: URLRequest
    private let imageRevision: Int
    /// A person's face picture.
    private let avatar: (String) -> URLRequest?

    @Environment(\.dismiss) private var dismiss
    @State private var model: PeopleModel
    /// Dragging on the photo draws a face instead of picking one.
    @State private var isDrawing = false
    @State private var picker: PickerTarget?
    @State private var isConfirmingRemoval = false
    /// The loaded picture's pixel size, for its proportions.
    @State private var loadedSize: CGSize?
    @State private var photoAreaWidth: CGFloat = 0
    @State private var sheetHeight: CGFloat = 0

    /// Share of the sheet a tall photo may take, so what's under it stays in view (Android's `MaxPhotoHeightFraction`).
    private static let maxPhotoHeightFraction: CGFloat = 0.55

    init(client: ImmichClient, asset: Asset, imageRevision: Int = 0) {
        self.init(
            model: PeopleModel(assetID: asset.id, service: client),
            imageRequest: client.authorizedRequest(for: .preview(assetID: asset.id)),
            imageRevision: imageRevision,
            avatar: { client.authorizedRequest(for: .personThumbnail(personID: $0)) }
        )
    }

    init(model: PeopleModel, imageRequest: URLRequest, imageRevision: Int = 0, avatar: @escaping (String) -> URLRequest?) {
        _model = State(initialValue: model)
        self.imageRequest = imageRequest
        self.imageRevision = imageRevision
        self.avatar = avatar
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    photo
                    drawButton
                    if let failure = model.failure {
                        PeopleNote(systemImage: "exclamationmark.triangle.fill", text: Text(failure.message), isError: true) {
                            model.failure = nil
                        }
                    }
                    panel
                }
                .padding(20)
                .animation(.snappy, value: isDrawing)
                .animation(.snappy, value: model.selectedFaceID)
            }
            // A drag on the photo draws; it mustn't scroll the sheet too.
            .scrollDisabled(isDrawing)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sheetHeight = $0 }
            .navigationTitle(Text("People", comment: "The people editor's title, and the card button, settings section and details row that open it."))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                // Escape closes it too. It waits for a change under way, so a failure shows here rather than being lost.
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(model.isBusy)
                }
            }
            .interactiveDismissDisabled(model.isBusy || isDrawing)
            .sheet(item: $picker) { target in
                PersonPickerSheet(model: model, avatar: avatar) { choice in
                    use(choice, for: target)
                }
            }
            .alert(Text("Remove This Face?", comment: "People editor: title of the alert that confirms removing a face."), isPresented: $isConfirmingRemoval, presenting: model.selectedFaceID) { faceID in
                Button("Cancel", role: .cancel) {}
                Button(role: .destructive) {
                    // Not tied to the view, so a change already sent always finishes.
                    Task { await model.deleteFace(id: faceID) }
                } label: {
                    removeFaceLabel
                }
            } message: { _ in
                Text("It's taken off the photo, and Immich won't detect it again.", comment: "People editor: message of the alert that confirms removing a face.")
            }
            .task { await model.load() }
        }
    }

    // MARK: Photo

    /// The picture's proportions: the loaded image's, else the faces' picture's.
    private var aspectRatio: CGFloat {
        if let loadedSize, loadedSize.width > 0, loadedSize.height > 0 { return loadedSize.width / loadedSize.height }
        if let picture = PeopleModel.facesPicture(model.faces) { return CGFloat(picture.width) / CGFloat(picture.height) }
        return 1
    }

    /// The photo in a rounded frame, at its own proportions and capped in height, with the faces boxed over it.
    private var photo: some View {
        let aspect = aspectRatio
        let maxHeight = sheetHeight > 0 ? sheetHeight * Self.maxPhotoHeightFraction : 420
        let frameHeight = photoAreaWidth > 0 ? min(photoAreaWidth / aspect, maxHeight) : maxHeight
        let photoWidth = max(min(photoAreaWidth, frameHeight * aspect), 1)
        let photoSize = CGSize(width: photoWidth, height: photoWidth / aspect)

        return ZStack(alignment: .topLeading) {
            RemoteImage(request: imageRequest, revision: imageRevision, onLoad: { loadedSize = $0 })
                .accessibilityHidden(true)

            ForEach(model.faces) { face in
                FaceBoxView(
                    face: face,
                    in: photoSize,
                    isSelected: face.id == model.selectedFaceID
                ) {
                    model.selectedFaceID = face.id == model.selectedFaceID ? nil : face.id
                }
                .disabled(isDrawing || model.isBusy)
                // Each face lays out at the photo's size, so a tall box near the bottom or a long name can't
                // grow the stack and shift the photo.
                .frame(width: photoSize.width, height: photoSize.height, alignment: .topLeading)
            }

            if isDrawing {
                DrawFaceLayer(size: photoSize) { box in
                    picker = .newFace(box, PeopleModel.pixelSize(faces: model.faces, loaded: loadedSize, aspectRatio: aspect))
                }
            }

            if model.isLoading || model.isBusy {
                ZStack {
                    Color.black.opacity(0.25)
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                }
                .accessibilityElement()
                .accessibilityLabel(Text("Loading…"))
            }
        }
        .frame(width: photoSize.width, height: photoSize.height)
        .frame(maxWidth: .infinity)
        .frame(height: frameHeight)
        .background(.fill.tertiary)
        .clipShape(.rect(cornerRadius: 16))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { photoAreaWidth = $0 }
    }

    /// The pill under the photo that turns face drawing on and off, filled while drawing so the mode is obvious.
    @ViewBuilder
    private var drawButton: some View {
        let label = Group {
            if isDrawing {
                Label("Done", systemImage: "checkmark")
            } else {
                Label {
                    Text("Add a Face", comment: "People editor: the button that starts drawing a box around a face Immich missed.")
                } icon: {
                    Image(systemName: "person.badge.plus")
                }
            }
        }
        .font(.headline)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)

        let action = {
            isDrawing.toggle()
            model.selectedFaceID = nil
        }
        Group {
            if isDrawing {
                Button(action: action) { label }
                    .buttonStyle(.borderedProminent)
            } else {
                Button(action: action) { label }
                    .buttonStyle(.bordered)
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        // Not while loading: a face drawn then would miss the existing faces' pixel space.
        .disabled(model.isLoading || model.isBusy)
    }

    // MARK: Panel

    @ViewBuilder
    private var panel: some View {
        if isDrawing {
            PeopleNote(systemImage: "hand.draw", text: Text(drawHint))
        } else if let face = model.selectedFace {
            SelectedFacePanel(
                face: face,
                avatar: face.person.flatMap { avatar($0.id) },
                onAssign: { picker = .assign(faceID: face.id) },
                onRename: { personID, name in Task { await model.rename(personID: personID, to: name) } },
                onRemove: { isConfirmingRemoval = true }
            )
            .disabled(model.isBusy)
            // A new face or a new name starts the name field over.
            .id("\(face.id)|\(face.person?.id ?? "")|\(face.person?.name ?? "")")
        } else if model.hasReadFaces && model.faces.isEmpty {
            PeopleNote(systemImage: "info.circle", text: Text("No faces detected. Tap “Add a Face” to draw one.", comment: "People editor: shown when the photo has no faces. “Add a Face” is the button under the photo."))
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(model.faces) { face in
                        FaceChip(face: face, avatar: face.person.flatMap { avatar($0.id) }) {
                            model.selectedFaceID = face.id
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .disabled(model.isBusy)
        }
    }

    private var drawHint: String {
        String(localized: "Drag on the photo to draw a box around a face.", comment: "People editor: hint while drawing a face, and the photo's VoiceOver hint then.")
    }

    /// What the person picker hands back, for the face it was opened for.
    private func use(_ choice: PersonPickerSheet.Choice, for target: PickerTarget) {
        // Not tied to the view, so a change already sent always finishes.
        switch (target, choice) {
        case (.assign(let faceID), .person(let person)):
            Task { await model.assign(faceID: faceID, to: person) }
        case (.assign(let faceID), .newPerson(let name)):
            Task { await model.assign(faceID: faceID, toNewPersonNamed: name) }
        case (.newFace(let box, let size), .person(let person)):
            isDrawing = false
            Task { await model.addFace(for: person.id, box: box, pixelSize: size) }
        case (.newFace(let box, let size), .newPerson(let name)):
            isDrawing = false
            Task { await model.addFace(forNewPersonNamed: name, box: box, pixelSize: size) }
        }
    }

    /// What the person picker does with the person it ends up with.
    private enum PickerTarget: Identifiable {
        case assign(faceID: String)
        case newFace(FaceBox, PeopleModel.PixelSize)

        var id: String {
            switch self {
            case .assign(let faceID): "assign-\(faceID)"
            case .newFace(let box, _): "new-\(box.left)-\(box.top)-\(box.right)-\(box.bottom)"
            }
        }
    }
}

private var removeFaceLabel: Text {
    Text("Remove Face", comment: "People editor: the button that removes the selected face, and the alert's button that confirms it.")
}

private func unnamedText() -> Text {
    Text("Unnamed", comment: "People editor: a face or person without a name.")
}

// MARK: - Faces on the photo

/// A face's box over the photo, with the person's name under it. Selected, it takes the accent colour and a
/// thicker line; a face without a name is dashed, so the difference doesn't rest on colour alone.
private struct FaceBoxView: View {
    let face: AssetFace
    let size: CGSize
    let isSelected: Bool
    let action: () -> Void

    init(face: AssetFace, in size: CGSize, isSelected: Bool, action: @escaping () -> Void) {
        self.face = face
        self.size = size
        self.isSelected = isSelected
        self.action = action
    }

    var body: some View {
        let box = face.box
        let frame = CGRect(
            x: size.width * box.left,
            y: size.height * box.top,
            width: max(size.width * (box.right - box.left), 1),
            height: max(size.height * (box.bottom - box.top), 1)
        )
        let name = face.person?.displayName
        let color: Color = isSelected ? .accentColor : .white

        // The name sits under the box, as on Android. A stack rather than an overlay, so it's laid out below.
        VStack(alignment: .leading, spacing: 2) {
            Button(action: action) {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(color, style: StrokeStyle(lineWidth: isSelected ? 3 : 2, dash: name == nil && !isSelected ? [5, 4] : []))
                    .shadow(color: .black.opacity(0.5), radius: 1)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name.map { Text($0) } ?? unnamedText())
            .accessibilityHint(Text("Shows what you can do with this face.", comment: "People editor: VoiceOver hint of a face's box on the photo and of its chip under it."))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .frame(width: frame.width, height: frame.height)

            if let name {
                Text(name)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(isSelected ? Color.accentColor : Color.black.opacity(0.6), in: .rect(cornerRadius: 4))
                    .fixedSize()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .offset(x: frame.minX, y: frame.minY)
    }
}

/// A see-through layer to draw a box on with a finger or the mouse. `onDrawn` gets it, as fractions of `size`,
/// when the drag ends. VoiceOver can't draw, so it gets an action that adds a box in the middle instead.
private struct DrawFaceLayer: View {
    let size: CGSize
    let onDrawn: (FaceBox) -> Void

    @State private var start: CGPoint?
    @State private var current: CGPoint?

    var body: some View {
        Color.clear
            .contentShape(.rect)
            .overlay(alignment: .topLeading) {
                if let start, let current {
                    Rectangle()
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .frame(width: abs(current.x - start.x), height: abs(current.y - start.y))
                        .offset(x: min(start.x, current.x), y: min(start.y, current.y))
                        .allowsHitTesting(false)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        start = value.startLocation
                        current = value.location
                    }
                    .onEnded { value in
                        start = nil
                        current = nil
                        if let box = PeopleModel.drawnBox(from: value.startLocation, to: value.location, in: size) {
                            onDrawn(box)
                        }
                    }
            )
            .frame(width: size.width, height: size.height)
            .accessibilityElement()
            .accessibilityLabel(Text("Photo"))
            .accessibilityHint(Text("Drag on the photo to draw a box around a face.", comment: "People editor: hint while drawing a face, and the photo's VoiceOver hint then."))
            .accessibilityAction(named: Text("Add a Face in the Middle", comment: "People editor: VoiceOver action that adds a face box in the middle of the photo, since VoiceOver can't draw one.")) {
                onDrawn(FaceBox(left: 0.3, top: 0.25, right: 0.7, bottom: 0.75))
            }
    }
}

// MARK: - Panel under the photo

/// A soft tonal note for hints, empty states and errors (Android's `PeopleNote`).
private struct PeopleNote: View {
    let systemImage: String
    let text: Text
    var isError = false
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(isError ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                .accessibilityHidden(true)
            text
                .font(.subheadline)
                .foregroundStyle(isError ? .primary : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if let onDismiss {
                Button("Close", systemImage: "xmark", action: onDismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, onDismiss == nil ? 16 : 4)
        .padding(.vertical, onDismiss == nil ? 14 : 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isError ? AnyShapeStyle(Color.red.opacity(0.15)) : AnyShapeStyle(Color.accentColor.opacity(0.12)), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
    }
}

/// A person's face picture in a circle. The face symbol sits under it, so it shows while the picture loads and
/// stays when there is none, as for a person just made.
struct PersonAvatar: View {
    let request: URLRequest?
    var size: CGFloat = 44

    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?

    var body: some View {
        Circle()
            .fill(.fill.secondary)
            .overlay {
                if let image {
                    Image(decorative: image, scale: displayScale)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "face.smiling")
                        .resizable()
                        .scaledToFit()
                        .padding(size * 0.2)
                        // Not `.secondary`, which is a shade of the tint colour inside the picker's buttons.
                        .foregroundStyle(Color.secondary)
                }
            }
            .frame(width: size, height: size)
            .clipShape(.circle)
            .accessibilityHidden(true)
            .task(id: request?.url) {
                image = nil
                guard let request else { return }
                image = try? await ThumbnailLoader.shared.image(for: request, maxPixelSize: Int(size * displayScale * 2))
            }
    }
}

/// A face under the photo: the person's picture and name. A tap selects it.
private struct FaceChip: View {
    let face: AssetFace
    let avatar: URLRequest?
    let action: () -> Void

    var body: some View {
        let name = face.person?.displayName
        Button(action: action) {
            HStack(spacing: 8) {
                PersonAvatar(request: avatar, size: 32)
                Group {
                    if let name {
                        Text(name).foregroundStyle(.primary)
                    } else {
                        unnamedText().foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                .lineLimit(1)
            }
            .padding(.leading, 6)
            .padding(.trailing, 12)
            .padding(.vertical, 6)
            .background(.fill.secondary, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Shows what you can do with this face.", comment: "People editor: VoiceOver hint of a face's box on the photo and of its chip under it."))
    }
}

/// The selected face: its person's name to edit, and buttons to give the face to someone else or remove it.
private struct SelectedFacePanel: View {
    let face: AssetFace
    let avatar: URLRequest?
    let onAssign: () -> Void
    let onRename: (_ personID: String, _ name: String) -> Void
    let onRemove: () -> Void

    @State private var name: String
    @FocusState private var isEditingName: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(face: AssetFace, avatar: URLRequest?, onAssign: @escaping () -> Void, onRename: @escaping (String, String) -> Void, onRemove: @escaping () -> Void) {
        self.face = face
        self.avatar = avatar
        self.onAssign = onAssign
        self.onRename = onRename
        self.onRemove = onRemove
        _name = State(initialValue: face.person?.name ?? "")
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { face.person != nil && !trimmed.isEmpty && trimmed != face.person?.name }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                PersonAvatar(request: avatar, size: 44)
                if face.person != nil {
                    TextField(text: $name, prompt: Text("Name", comment: "People editor: placeholder and label of the field that renames the selected face's person.")) {
                        Text("Name", comment: "People editor: placeholder and label of the field that renames the selected face's person.")
                    }
                    .textFieldStyle(.roundedBorder)
                    .focused($isEditingName)
                    .submitLabel(.done)
                    .onSubmit(save)
                    .onChange(of: isEditingName) {
                        // Left blank, nothing is saved, so the name the person still has comes back.
                        if !isEditingName, !canSave { name = face.person?.name ?? "" }
                    }
                    if canSave {
                        Button("Save", systemImage: "checkmark.circle.fill", action: save)
                            .labelStyle(.iconOnly)
                            .font(.title2)
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(.rect)
                    }
                } else {
                    unnamedText()
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Button(action: onAssign) {
                    Label {
                        Text("Assign Person", comment: "People editor: the button that gives the selected face to a person, or to a new one.")
                    } icon: {
                        Image(systemName: "person.crop.circle.badge.checkmark")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button(role: .destructive, action: onRemove) {
                    Label { removeFaceLabel } icon: { Image(systemName: "trash") }
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
    }

    private func save() {
        guard canSave, let person = face.person else { return }
        isEditingName = false
        onRename(person.id, trimmed)
    }
}

// MARK: - Person picker

/// Picks a person from the list, or makes one from what was typed in the search field (Android's
/// `PersonPickerDialog`). "Create" needs the list, or a name already taken could be made a second time.
struct PersonPickerSheet: View {
    enum Choice {
        case person(Person)
        case newPerson(name: String)
    }

    let model: PeopleModel
    let avatar: (String) -> URLRequest?
    let onChoose: (Choice) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var filtered: [Person] {
        guard !trimmed.isEmpty else { return model.people }
        return model.people.filter { $0.displayName?.localizedStandardContains(trimmed) ?? false }
    }

    private var canCreate: Bool {
        model.hasReadPeople && !trimmed.isEmpty
            && !model.people.contains { $0.displayName?.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    var body: some View {
        NavigationStack {
            List {
                if model.isLoadingPeople {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else if let failure = model.peopleFailure {
                    Label {
                        if failure.missingPermission != nil {
                            Text(failure.message)
                        } else {
                            Text("Couldn't load the people. Check your connection and try again.", comment: "People editor's person picker: shown when the list of people couldn't be read.")
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
                if canCreate {
                    Button {
                        choose(.newPerson(name: trimmed))
                    } label: {
                        Label {
                            Text("Create “\(trimmed)”", comment: "People editor's person picker: makes a new person with the name typed in the search field.")
                                .fontWeight(.semibold)
                        } icon: {
                            Image(systemName: "plus.circle.fill")
                        }
                    }
                }
                ForEach(filtered) { person in
                    Button {
                        choose(.person(person))
                    } label: {
                        HStack(spacing: 12) {
                            PersonAvatar(request: avatar(person.id), size: 44)
                            Group {
                                if let name = person.displayName {
                                    Text(name).foregroundStyle(Color.primary)
                                } else {
                                    unnamedText().foregroundStyle(Color.secondary)
                                }
                            }
                            .lineLimit(1)
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: Text("Search or type a new name", comment: "People editor's person picker: prompt of the search field, which also names a new person."))
            .onSubmit(of: .search) {
                if canCreate && filtered.isEmpty { choose(.newPerson(name: trimmed)) }
            }
            .task { await model.retryPeopleIfNeeded() }
            .navigationTitle(Text("Choose a Person", comment: "Title of the people editor's person picker."))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    private func choose(_ choice: Choice) {
        onChoose(choice)
        dismiss()
    }
}

// MARK: - Details panel row

/// The details panel's People row, which opens the editor (Android's `MetadataPanel` People row). A tap
/// gesture rather than a Button, so a drag starting here still moves the panel, like the rating row.
struct PeopleDetailsRow: View {
    let action: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: CardButton.people.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            Text("People")
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text("View and Edit", comment: "Details panel: the action in the People row, which opens the people editor.")
                .fontWeight(.medium)
                .foregroundStyle(.tint)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .padding(.vertical, 10)
        .contentShape(.rect)
        .onTapGesture(perform: action)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

// MARK: - Previews

#if DEBUG
private nonisolated struct PreviewPeopleService: PeopleService {
    static let ann = Person(id: "p1", name: "Ann")
    static let faces = [
        AssetFace(id: "f1", imageWidth: 1000, imageHeight: 750, boundingBoxX1: 180, boundingBoxY1: 160, boundingBoxX2: 380, boundingBoxY2: 420, person: ann),
        AssetFace(id: "f2", imageWidth: 1000, imageHeight: 750, boundingBoxX1: 600, boundingBoxY1: 200, boundingBoxX2: 780, boundingBoxY2: 440, person: Person(id: "p3", name: "")),
    ]

    /// A box over 90% of the height near the bottom, with a name wider than the photo.
    static let tallFaces = [
        AssetFace(id: "f1", imageWidth: 1000, imageHeight: 750, boundingBoxX1: 700, boundingBoxY1: 60, boundingBoxX2: 990, boundingBoxY2: 745,
                  person: Person(id: "p4", name: "Maximiliana Alexandra Wolfeschlegelsteinhausenberger")),
    ]

    var faces = Self.faces
    var refusal: ImmichError?

    func getFaces(assetID: String) async throws -> [AssetFace] {
        if let refusal { throw refusal }
        return faces
    }

    func getAllPeople() async throws -> [Person] {
        [Self.ann, Person(id: "p2", name: "Bob"), Person(id: "p3", name: "")]
    }

    func createPerson(name: String) async throws -> Person { Person(id: "new", name: name) }
    func renamePerson(id: String, name: String) async throws {}
    func assignFace(id faceID: String, toPerson personID: String) async throws {}
    func deleteFace(id: String) async throws {}
    func createFace(_ face: CreateFaceRequest) async throws {}
}

private func previewSheet(_ service: PreviewPeopleService, selecting faceID: String? = nil) -> some View {
    let model = PeopleModel(assetID: "a1", service: service)
    model.selectedFaceID = faceID
    return PeopleSheet(
        model: model,
        imageRequest: URLRequest(url: URL(string: "https://immich.invalid/photo.jpg")!),
        avatar: { _ in nil }
    )
}

#Preview("Faces") {
    previewSheet(PreviewPeopleService())
}

#Preview("Selected face") {
    previewSheet(PreviewPeopleService(), selecting: "f1")
}

#Preview("Tall face, long name") {
    previewSheet(PreviewPeopleService(faces: PreviewPeopleService.tallFaces))
}

#Preview("No faces") {
    previewSheet(PreviewPeopleService(faces: []))
}

#Preview("Missing permission") {
    previewSheet(PreviewPeopleService(refusal: .http(status: 403, message: "Missing required permission: face.read")))
}

#Preview("Details row") {
    PeopleDetailsRow {}
        .padding()
}
#endif
