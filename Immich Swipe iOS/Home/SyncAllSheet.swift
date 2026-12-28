import SwiftUI

/// The "Sync all" button under the album list (Android's `SyncAllBar`). Home shows it only while something is
/// waiting to be sent.
struct SyncAllButton: View {
    let count: Int
    let isSyncing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if isSyncing {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Syncing…")
                    }
                } else {
                    Text("Sync All (\(count) changes)")
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(isSyncing)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

/// Lists what "Sync all" will send, as the deck's review does, and sends it. On an error it stays open with
/// the error and what's left to send.
struct SyncAllSheet: View {
    let home: HomeModel

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let model = home.syncAll
        NavigationStack {
            List {
                Section {
                    if let plan = model.plan ?? model.sentPlan {
                        PlanLines(plan: plan)
                    } else if let error = model.prepareError {
                        Label("Couldn't read the changes waiting to be sent.", systemImage: "exclamationmark.triangle")
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    }

                    if model.uncheckedRotations > 0 {
                        Text("^[\(model.uncheckedRotations) rotation](inflect: true) will wait for the next sync: the server couldn't say whether the photo already has edits.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if model.planChanged {
                        Label("What's waiting changed. Check the list and tap Sync All again.", systemImage: "arrow.triangle.2.circlepath")
                            .foregroundStyle(.orange)
                    }
                    if let outcome = model.failedOutcome {
                        OutcomeLines(outcome: outcome, isSyncAll: true)
                    }
                    if model.deckApplies > 0 {
                        Label("An album is still applying its changes.", systemImage: "hourglass")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Apply to Server")
                } footer: {
                    if !((model.plan ?? model.sentPlan)?.delete.isEmpty ?? true) {
                        Text("Deleted photos go to the Immich trash, which keeps them for 30 days by default, so you can still restore them.")
                    }
                }
            }
            .safeAreaBar(edge: .bottom) { sendButton(model) }
            .navigationTitle("Sync All Albums")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.failedOutcome == nil ? "Cancel" : "Close") { dismiss() }
                        .disabled(model.isSyncing)
                }
            }
            // Closing mid-sync would hide the result, so it stays until the run finishes.
            .interactiveDismissDisabled(model.isSyncing)
            .task { await model.prepare() }
        }
    }

    /// Red when it deletes, as the deck's Apply button.
    private func sendButton(_ model: SyncAllModel) -> some View {
        Button {
            // A separate task, so nothing cancels half a sync.
            Task {
                let result = await model.sync()
                if result.succeeded { dismiss() }
                await home.refresh(after: result)
            }
        } label: {
            Group {
                if model.isSyncing {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Syncing…")
                    }
                } else {
                    Text("Sync All")
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(((model.plan ?? model.sentPlan)?.delete.isEmpty ?? true) ? .accentColor : .red)
        .disabled(!model.canSync)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}
