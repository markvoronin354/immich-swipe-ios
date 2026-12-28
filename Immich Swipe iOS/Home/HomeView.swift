import SwiftUI

/// Album list: special collections first, then albums grouped by how far through them the user is.
struct HomeView: View {
    @Environment(SessionStore.self) private var session
    @Environment(Navigator.self) private var navigator
    let account: Account
    @State private var model: HomeModel
    @State private var query = ""
    @State private var isShowingStatistics = false
    @State private var isShowingSyncAll = false
    @State private var isConfirmingDeletion = false
    @State private var isShowingWhatsNew = false
    // Android starts with every album group collapsed except the special collections.
    @State private var expanded: Set<String> = ["Smart Collections"]
    @AppStorage(Setting.Key.backupWarningShown) private var backupWarningShown = Setting.Default.backupWarningShown
    @AppStorage(Setting.Key.includeArchived) private var includeArchived = Setting.Default.includeArchived

    init(account: Account, model: HomeModel) {
        self.account = account
        _model = State(initialValue: model)
    }

    var body: some View {
        let sections = model.sections(query: query)
        List {
            if let errorMessage = model.errorMessage, model.albums.isEmpty {
                LoadErrorRow(message: errorMessage) { Task { await model.load() } }
            }
            HomeSection(title: "Smart Collections", id: "Smart Collections", entries: sections.collections, model: model, expanded: $expanded)
            HomeSection(title: "In Progress", id: "In Progress", entries: sections.inProgress, model: model, expanded: $expanded)
            HomeSection(title: "Not Started", id: "Not Started", entries: sections.notStarted, model: model, expanded: $expanded)
            HomeSection(title: "Completed", id: "Completed", entries: sections.completed, model: model, expanded: $expanded)
        }
        .overlay {
            if !model.hasLoaded {
                ProgressView()
            } else if sections.isEmpty, !query.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        // Under the list, as on Android: "Delete" while selecting, otherwise "Sync All" while something is
        // waiting to be sent from any album.
        .safeAreaBar(edge: .bottom) {
            if model.isSelecting {
                DeleteAlbumsButton(count: model.selectedAlbums.count, isDeleting: model.isDeletingAlbums) { isConfirmingDeletion = true }
            } else if model.hasLoaded, model.totalProgress.unsynced > 0 {
                SyncAllButton(count: model.totalProgress.unsynced, isSyncing: model.syncAll.isSyncing) { isShowingSyncAll = true }
            }
        }
        .alert("Delete \(model.selectedAlbums.count) Albums?", isPresented: $isConfirmingDeletion) {
            Button("Delete", role: .destructive) { deleteSelectedAlbums() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.deletionMessage())
        }
        .alert("Couldn't Delete Albums", isPresented: Binding(get: { model.albumDeletionFailure != nil }, set: { if !$0 { model.dismissAlbumDeletionFailure() } })) {
            // Only offered when some album failed for a reason trying again may fix.
            if model.albumDeletionFailure?.canRetry == true {
                Button("Try Again") { deleteSelectedAlbums() }
            }
            Button("Close", role: .cancel) {}
        } message: {
            Text(model.albumDeletionFailure?.message ?? "")
        }
        .sheet(isPresented: $isShowingSyncAll, onDismiss: { model.syncAll.reset() }) {
            SyncAllSheet(home: model)
        }
        .searchable(text: $query, prompt: "Search albums")
        .navigationTitle(model.isSelecting ? "\(model.selectedAlbums.count) Selected" : "Immich Swipe")
        .navigationDestination(for: HomeEntry.self) { entry in
            // Duplicates have their own screen, as on Android, rather than a swipe deck.
            if entry.kind == .duplicates {
                DuplicatesView(model: {
                    let duplicates = DuplicatesModel(client: model.client, userID: model.userID, decisions: model.decisions)
                    duplicates.onServerChange = { [model] in model.noteServerChange() }
                    return duplicates
                }())
            } else {
                SwipeDeckView(model: {
                    let deck = DeckModel(
                        title: entry.album.albumName,
                        source: DeckSource(entry),
                        client: model.client,
                        userID: model.userID,
                        decisions: model.decisions,
                        shuffleSeed: session.shuffleSeed
                    )
                    deck.onServerChange = { [model] in model.noteServerChange() }
                    deck.onApplyingChange = { [model] in model.noteDeckApplying($0) }
                    return deck
                }())
            }
        }
        .navigationDestination(for: SettingsRoute.self) { _ in
            SettingsView(model: SettingsModel(account: account, client: model.client, decisions: model.decisions))
        }
        .toolbar {
            if model.isSelecting {
                // Android's X in the top bar.
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.clearSelection() }
                        .disabled(model.isDeletingAlbums)
                }
            } else {
                ToolbarItem(placement: .primaryAction) {
                    Button("Statistics", systemImage: "chart.bar") { isShowingStatistics = true }
                }
                ToolbarSpacer(.fixed, placement: .primaryAction)
                // No glass behind the avatar: it is already a round picture.
                ToolbarItem(placement: .primaryAction) {
                    ProfileButton()
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .sheet(isPresented: $isShowingStatistics) {
            StatisticsSheet(
                decisions: model.decisions,
                userID: model.userID,
                totalAlbums: model.albums.count,
                completedAlbums: sections.completed.count
            )
        }
        // One-time notice, like Android's, pointing to "Sync deletion with device".
        .alert("Storage Sync", isPresented: Binding(get: { !backupWarningShown }, set: { if !$0 { backupWarningShown = true } })) {
            Button("Go to Settings") {
                backupWarningShown = true
                navigator.openSettings()
            }
            Button("Confirm") { backupWarningShown = true }
        } message: {
            Text("To prevent Immich from automatically re-uploading photos you delete, you can enable \"Sync deletion with device\" in Settings.\n\nThis will attempt to remove the local copy from your phone whenever you delete a photo from the server.")
        }
        // Once after an update, as on Android: when the albums (or an error) are on screen to show it over. A fresh
        // install has already counted the news as seen.
        .task(id: canShowWhatsNew) {
            guard canShowWhatsNew, WhatsNew.hasUnseenNews() else { return }
            // Lets a sheet that just closed finish sliding away; anything opening meanwhile cancels this.
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, canShowWhatsNew, WhatsNew.hasUnseenNews() else { return }
            isShowingWhatsNew = true
        }
        .sheet(isPresented: $isShowingWhatsNew) {
            WhatsNewSheet(withPast: false)
        }
        .refreshable { await model.load() }
        .task { if !model.hasLoaded { await model.load() } }
        // The counts change with "Include external archives", so Home reloads, as on Android. Only on a change:
        // `.task(id:)` would also run, and load everything again, each time Home reappears.
        .onChange(of: includeArchived) { Task { await model.load() } }
        .task { await model.refreshAfterReturning() }
    }

    /// Whether Home is on top with nothing over it: SwiftUI turns a sheet away while another sheet or an alert is up,
    /// and the storage notice comes first. What's New waits until this is true.
    private var canShowWhatsNew: Bool {
        model.hasLoaded && backupWarningShown && navigator.path.isEmpty && !navigator.isShowingAccountSheet
            && !isShowingStatistics && !isShowingSyncAll && !isConfirmingDeletion && model.albumDeletionFailure == nil
            && !isShowingWhatsNew
    }

    /// A separate task, so leaving Home doesn't cancel half a deletion.
    private func deleteSelectedAlbums() {
        Task { await model.deleteSelectedAlbums() }
    }
}

private struct HomeSection: View {
    let title: LocalizedStringKey
    let id: String
    let entries: [HomeEntry]
    let model: HomeModel
    @Binding var expanded: Set<String>

    private var isExpanded: Bool { expanded.contains(id) }

    var body: some View {
        if !entries.isEmpty {
            Section {
                if isExpanded {
                    ForEach(entries) { entry in
                        if model.isSelecting {
                            selectableRow(entry)
                        } else {
                            NavigationLink(value: entry) {
                                AlbumRow(entry: entry, thumbnail: thumbnailRequest(for: entry))
                            }
                            .contextMenu { if !entry.album.isVirtual { selectButton(entry) } }
                            // Long press isn't something VoiceOver users come across.
                            .accessibilityActions { if model.canDelete(entry.album) { selectButton(entry) } }
                        }
                    }
                }
            } header: {
                Button {
                    withAnimation {
                        if isExpanded { expanded.remove(id) } else { expanded.insert(id) }
                    }
                } label: {
                    HStack {
                        Text(title)
                        Text(entries.count, format: .number)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(isExpanded ? 0 : -90))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            }
        }
    }

    private func thumbnailRequest(for entry: HomeEntry) -> URLRequest? {
        guard let assetID = entry.album.albumThumbnailAssetId else { return nil }
        return model.client.authorizedRequest(for: .thumbnail(assetID: assetID))
    }

    /// Starts selecting, from a long press (Android's `onLongClick`). Someone else's album says why it can't be.
    @ViewBuilder
    private func selectButton(_ entry: HomeEntry) -> some View {
        let canDelete = model.canDelete(entry.album)
        Button {
            model.toggleSelection(entry.album)
        } label: {
            Label("Select", systemImage: "checkmark.circle")
            if !canDelete {
                Text("Only the owner of this album can delete it")
            }
        }
        .disabled(!canDelete)
    }

    /// While selecting, a tap adds or removes the album instead of opening it. Smart collections and other
    /// people's albums fade and can't be tapped.
    private func selectableRow(_ entry: HomeEntry) -> some View {
        let canDelete = model.canDelete(entry.album)
        let isSelected = model.selectedAlbumIDs.contains(entry.id)
        return Button {
            model.toggleSelection(entry.album)
        } label: {
            HStack(spacing: 12) {
                AlbumSelectionMark(isSelected: isSelected, isSelectable: canDelete)
                AlbumRow(entry: entry, thumbnail: thumbnailRequest(for: entry))
            }
            // Not `.primary`, which is the tint colour inside a button.
            .foregroundStyle(Color.primary)
            .opacity(canDelete ? 1 : 0.4)
            .contentShape(.rect)
        }
        .disabled(!canDelete || model.isDeletingAlbums)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(canDelete || entry.album.isVirtual ? Text(verbatim: "") : Text("Only the owner of this album can delete it"))
    }
}

private struct AlbumRow: View {
    let entry: HomeEntry
    let thumbnail: URLRequest?

    var body: some View {
        HStack(spacing: 12) {
            switch entry.kind {
            case .album:
                RemoteThumbnail(request: thumbnail)
            case .all, .orphans, .duplicates:
                CollectionIcon(kind: entry.kind)
            }

            VStack(alignment: .leading, spacing: 2) {
                // Long names wrap onto a second line rather than being cut short, as on Android.
                Text(entry.album.albumName)
                    .lineLimit(2)
                ProgressLine(entry: entry)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if entry.progress.unsynced > 0 {
                Text("\(entry.progress.unsynced, format: .number) to apply")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.orange.opacity(0.18), in: .capsule)
                    .foregroundStyle(.orange)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ProgressLine: View {
    let entry: HomeEntry

    var body: some View {
        if entry.nothingToSort {
            Text("Nothing to sort")
        } else if let total = entry.assetCount {
            if entry.isCompleted {
                // Not a Label: in a List its icon takes the width of a row icon, which leaves a gap.
                // Next to an "N to apply" badge there may only be room for the count; the tick says the rest.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .accessibilityHidden(true)
                        Text("Completed · \(entry.decidedCount) sorted")
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .accessibilityLabel("Completed")
                        Text("\(entry.decidedCount) sorted", comment: "Home: under a completed album, how many of its photos were sorted. Shown after a tick when there's no room for “Completed · … sorted”.")
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                .foregroundStyle(.green)
            } else if entry.decidedCount > 0 {
                Text("\(entry.decidedCount, format: .number) of \(total, format: .number) sorted")
            } else {
                Text("^[\(total) item](inflect: true)")
            }
        } else {
            Text("Count unavailable")
        }
    }
}

private struct CollectionIcon: View {
    let kind: HomeEntry.Kind

    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(color.gradient)
            .frame(width: 56, height: 56)
            .overlay {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(.white)
            }
    }

    private var symbol: String {
        switch kind {
        case .all: "photo.stack"
        case .orphans: "rectangle.stack.badge.minus"
        case .duplicates: "square.on.square"
        case .album: "photo"
        }
    }

    private var color: Color {
        switch kind {
        case .all: .blue
        case .orphans: .purple
        case .duplicates: .teal
        case .album: .gray
        }
    }
}

private struct LoadErrorRow: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("Couldn't load your albums", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                Text(message)
                    .foregroundStyle(.secondary)
                Button("Try Again", action: retry)
            }
            .padding(.vertical, 4)
        }
    }
}
