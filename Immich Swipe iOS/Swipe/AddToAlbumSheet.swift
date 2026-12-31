import SwiftUI

/// What the album picker shows for one photo, and the changes made from it (Android's add to album dialog
/// state in `SwipeViewModel`). Each time the sheet opens it gets a new picker for the photo it was opened on,
/// so a reply that comes in late only reaches the picker that asked, never one opened later on another photo
/// (Android's `albumDialogSession`).
@Observable
final class AlbumPicker {
    let asset: Asset
    private let model: DeckModel

    /// Nil until loaded.
    private(set) var albums: [Album]?
    /// Albums that already hold the photo; the picker ticks them, and a tap on one removes the photo.
    private(set) var memberIDs: Set<String> = []
    private(set) var isLoadingMembership = true
    /// Albums whose add or remove request is still running.
    private(set) var busyIDs: Set<String> = []
    private(set) var isCreating = false
    var errorMessage: String?

    var isBusy: Bool { !busyIDs.isEmpty || isCreating }

    init(model: DeckModel, asset: Asset) {
        self.model = model
        self.asset = asset
    }

    /// The albums and which of them hold the photo, asked for together.
    func load() async {
        async let members = model.albumIDs(containing: asset)
        do {
            albums = try await model.loadAlbums()
        } catch {
            AppLog.e("SwipeViewModel", "Error loading albums for dialog", error)
            albums = []
            errorMessage = error.localizedDescription
        }
        memberIDs = await members
        isLoadingMembership = false
    }

    /// Adds the photo to the album, or removes it when the album already holds it (Android's
    /// `toggleAssetInAlbum`). The picker stays open, so several albums can be changed in a row. The tick and the
    /// count follow along, and the list keeps its order so rows don't jump.
    func toggle(_ album: Album) async {
        guard !isLoadingMembership, !busyIDs.contains(album.id) else { return }
        let removing = memberIDs.contains(album.id)
        busyIDs.insert(album.id)
        errorMessage = nil
        defer { busyIDs.remove(album.id) }
        do {
            // The tick takes the album's real state either way. The count only moves when the server says the album
            // changed: a photo it already held (or had already lost) leaves the count as it was.
            let changed: Bool
            if removing {
                changed = try await model.remove(asset, from: album)
                memberIDs.remove(album.id)
            } else {
                changed = try await model.add(asset, to: album)
                memberIDs.insert(album.id)
            }
            guard changed else { return }
            let delta = removing ? -1 : 1
            albums = albums?.map { $0.id == album.id ? $0.withAssetCount(max($0.assetCount + delta, 0)) : $0 }
        } catch {
            errorMessage = removing
                ? Self.removalFailureMessage(for: error, albumName: album.albumName)
                : AddToAlbumSheet.failureMessage(for: error, albumName: album.albumName)
        }
    }

    /// Makes a new album holding the photo. It joins the top of the list, ticked, and the picker stays open.
    /// Returns whether it worked. It waits for the membership, whose reply would otherwise replace the tick.
    func createAlbum(named name: String) async -> Bool {
        guard !isCreating, !isLoadingMembership else { return false }
        isCreating = true
        errorMessage = nil
        defer { isCreating = false }
        do {
            let album = try await model.createAlbum(named: name, with: asset)
            memberIDs.insert(album.id)
            albums = [album.withAssetCount(max(album.assetCount, 1))] + (albums ?? []).filter { $0.id != album.id }
            return true
        } catch {
            errorMessage = AddToAlbumSheet.failureMessage(for: error, albumName: name)
            return false
        }
    }

    /// Why taking the photo out of an album failed. Immich answers 403 when the key lacks a permission, and
    /// removing needs `albumAsset.delete`, which the key may well not have as it's optional.
    static func removalFailureMessage(for error: Error, albumName name: String) -> String {
        let refused: Bool = if case ImmichError.http(status: 403, _) = error { true } else { false }
        if let permission = error.missingPermission ?? (refused ? "albumAsset.delete" : nil) {
            return String(localized: "Couldn't remove from \(name). Your API key is missing the \(permission) permission.")
        }
        return String(localized: "Error removing from album: \(name)")
    }
}

private extension Album {
    func withAssetCount(_ count: Int) -> Album {
        var album = self
        album.assetCount = count
        return album
    }
}

/// Adds the photo to albums or takes it out of them, and makes new ones. This writes to the server
/// immediately, like on Android: the albums that hold the photo are ticked, a tap on one removes the photo,
/// a tap on another adds it, and the sheet stays open until Done so several can be changed.
struct AddToAlbumSheet: View {
    let model: DeckModel
    let asset: Asset

    private let prefs = DeckPreferences()

    @Environment(\.dismiss) private var dismiss
    @State private var picker: AlbumPicker
    @State private var query = ""
    @State private var newAlbumName = ""
    /// Set once Archive or Lock has been chosen here, for the confirmation.
    @State private var decided: SwipeDecision?

    init(model: DeckModel, asset: Asset) {
        self.model = model
        self.asset = asset
        _picker = State(initialValue: AlbumPicker(model: model, asset: asset))
    }

    var body: some View {
        NavigationStack {
            List {
                // One group, as on Android: archive and lock (separate rows, as they are different actions), then
                // the new album. Archive and lock only show when neither a toolbar button nor a swipe does them.
                Section {
                    if !prefs.showArchiveButton && !prefs.swipes.contains(.archive) && matches("Archive", aliases: ["archive", "archiv"]) {
                        DecisionRow(systemImage: "archivebox.fill", title: "Archive") { decide(.archive) }
                            .disabled(picker.isBusy || decided != nil)
                    }
                    if !prefs.showLockButton && !prefs.swipes.contains(.lock) && matches("Locked folder", aliases: ["lock", "verrouil", "bloque"]) {
                        DecisionRow(systemImage: "lock.fill", title: "Locked folder") { decide(.lock) }
                            .disabled(picker.isBusy || decided != nil)
                    }
                    HStack {
                        TextField("New album name", text: $newAlbumName)
                            .onSubmit(createAlbum)
                        if picker.isCreating {
                            ProgressView()
                        } else {
                            Button("Create", action: createAlbum)
                                .disabled(newAlbumName.trimmingCharacters(in: .whitespaces).isEmpty || picker.isLoadingMembership)
                        }
                    }
                }

                if let errorMessage = picker.errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }

                Section("Albums") {
                    if let albums = picker.albums {
                        ForEach(filtered(albums)) { album in
                            AlbumRow(
                                album: album,
                                isMember: picker.memberIDs.contains(album.id),
                                isBusy: picker.busyIDs.contains(album.id)
                            ) {
                                // Not tied to the view, so a change already sent always finishes.
                                Task { await picker.toggle(album) }
                            }
                            .disabled(picker.isLoadingMembership || picker.busyIDs.contains(album.id) || decided != nil)
                        }
                    } else {
                        ProgressView()
                    }
                }
            }
            // The albums fade in as they take the spinner's place, as on Android.
            .animation(.smooth(duration: 0.3), value: picker.albums == nil)
            .searchable(text: $query, prompt: "Search albums")
            .navigationTitle("Add to Album")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                // Every tap is saved as it is made, so there is nothing to cancel; Escape closes it too. It waits
                // for changes still under way, so a failure is shown here rather than lost once the sheet is gone.
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(picker.isBusy)
                }
            }
            .interactiveDismissDisabled(picker.isBusy)
            .overlay {
                if let decided {
                    Label(decided == .archive ? "Asset archived" : "Asset locked", systemImage: decided == .archive ? "archivebox.fill" : "lock.fill")
                        .font(.headline)
                        .padding()
                        .glassEffect(.regular.tint(.green.opacity(0.3)), in: .capsule)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .task { await picker.load() }
        }
    }

    private func filtered(_ albums: [Album]) -> [Album] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? albums : albums.filter { $0.albumName.localizedStandardContains(trimmed) }
    }

    /// A row stays while the search is empty or matches its title or one of its keywords, like Android's
    /// locked folder row.
    private func matches(_ title: String.LocalizationValue, aliases: [String]) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return true }
        let q = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return String(localized: title).localizedStandardContains(trimmed)
            || aliases.contains { $0.contains(q) }
    }

    /// Records the decision, the same as the toolbar button, then closes. Android doesn't animate the card here.
    private func decide(_ decision: SwipeDecision) {
        // The photo this sheet was opened for, which may no longer be the current card.
        guard model.decide(decision, on: asset.id) else {
            dismiss()
            return
        }
        withAnimation { decided = decision }
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            dismiss()
        }
    }

    private func createAlbum() {
        let name = newAlbumName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !picker.isCreating, !picker.isLoadingMembership else { return }
        Task {
            // The sheet stays open, so clear the name and the search to show the new album, ticked, at the top.
            guard await picker.createAlbum(named: name) else { return }
            newAlbumName = ""
            query = ""
        }
    }

    /// Why adding to an album failed, for this sheet and for the strip a card is dropped on.
    static func failureMessage(for error: Error, albumName name: String) -> String {
        if let permission = error.missingPermission {
            String(localized: "Couldn't add to \(name). Your API key is missing the \(permission) permission.")
        } else {
            error.localizedDescription
        }
    }
}

/// An album in the picker: its name and count, ticked when it holds the photo, with a spinner while a change
/// to it is under way.
private struct AlbumRow: View {
    let album: Album
    let isMember: Bool
    let isBusy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(album.albumName)
                Spacer()
                Text(album.assetCount, format: .number)
                    .foregroundStyle(.secondary)
                Group {
                    if isBusy {
                        ProgressView()
                    } else if isMember {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                            .accessibilityLabel("In this album")
                    } else {
                        Image(systemName: "circle")
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: 24)
            }
            // Not `.primary`, which is the tint colour inside a button.
            .foregroundStyle(Color.primary)
        }
    }
}

/// A one-line row above the album list for a decision that has no toolbar button or swipe: an icon and a
/// title, compact as on Android.
private struct DecisionRow: View {
    let systemImage: String
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.tint, in: .rect(cornerRadius: 8))
                Text(title)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(.tint)
            }
        }
    }
}
