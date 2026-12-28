import SwiftUI

struct ContentView: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.scenePhase) private var scenePhase
    @State private var navigator = Navigator()
    let decisions: DecisionStore

    var body: some View {
        @Bindable var navigator = navigator
        NavigationStack(path: $navigator.path) {
            if let account = session.account, let client = session.client, let version = session.unsupportedServer {
                UnsupportedServerView(version: version)
                    .navigationDestination(for: SettingsRoute.self) { _ in
                        SettingsView(model: SettingsModel(account: account, client: client, decisions: decisions))
                    }
            } else if let account = session.account, let client = session.client {
                HomeView(account: account, model: HomeModel(client: client, userID: account.userID, decisions: decisions))
                    // A new identity per account, so switching accounts starts with a fresh model.
                    .id(account.userID)
            } else {
                LoginView()
            }
        }
        // Switching or signing out starts a new stack, so a pushed screen never outlives its account.
        .id(session.account?.userID)
        .environment(navigator)
        .onChange(of: session.account?.userID) { navigator.reset() }
        // A deck opened before the answer came must not stay up.
        .onChange(of: session.unsupportedServer) { navigator.reset() }
        // Here rather than on Home, where opening a deck would cancel it. Asks again when the server comes within
        // reach or the app returns, until the server is known to be recent enough.
        .task(id: ServerCheck(userID: session.account?.userID, isOnline: session.connection == .online, isActive: scenePhase == .active)) {
            guard scenePhase == .active else { return }
            await session.checkServerVersion()
        }
    }

    private struct ServerCheck: Equatable {
        let userID: String?
        let isOnline: Bool
        let isActive: Bool
    }
}

/// Takes Home's place when the server is too old to use safely. The account button still switches accounts.
private struct UnsupportedServerView: View {
    @Environment(SessionStore.self) private var session
    @State private var isChecking = false
    let version: ServerVersion

    var body: some View {
        ContentUnavailableView {
            Label("Server Update Needed", systemImage: "exclamationmark.triangle")
        } description: {
            Text(version.unsupportedMessage)
        } actions: {
            Button("Try Again") {
                isChecking = true
                Task {
                    await session.checkServerVersion()
                    isChecking = false
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isChecking)
        }
        .navigationTitle(Text(verbatim: "Immich Swipe"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ProfileButton() }
                .sharedBackgroundVisibility(.hidden)
        }
    }
}

#Preview {
    ContentView(decisions: try! DecisionStore.inMemory())
        .environment(SessionStore(defaults: UserDefaults(suiteName: "preview-content")!))
}

#Preview("Server too old") {
    NavigationStack {
        UnsupportedServerView(version: ServerVersion(major: 1, minor: 134, patch: 0))
    }
    .environment(Navigator())
    .environment(SessionStore(defaults: UserDefaults(suiteName: "preview-content")!))
}
