import Foundation
import Testing
@testable import Immich_Swipe_iOS

/// Servers older than `ServerVersion.minimum` are turned away, at sign-in and for accounts already signed in.
@MainActor
struct ServerVersionCheckTests {
    let host = "version-\(UUID().uuidString.prefix(8).lowercased()).example.com"
    let userID = "version-check-\(UUID().uuidString)"

    private var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoutingServer.self]
        return URLSession(configuration: configuration)
    }

    private func serve(_ major: Int, _ minor: Int, versionStatus: Int = 200) {
        let userID = userID
        RoutingServer.route(host: host) { path, _ in
            switch path {
            case "/api/users/me": (200, #"{"id":"\#(userID)","email":"a@example.com","name":"Ann"}"#)
            case "/api/server/version": (versionStatus, #"{"major":\#(major),"minor":\#(minor),"patch":0}"#)
            case "/api/api-keys/me": (200, #"{"permissions":["all"]}"#)
            default: (404, "{}")
            }
        }
    }

    private func makeStore() throws -> SessionStore {
        SessionStore(defaults: try #require(UserDefaults(suiteName: userID)), session: session)
    }

    private func cleanUp(_ store: SessionStore) {
        for account in store.accounts { try? store.forget(account) }
        UserDefaults.standard.removePersistentDomain(forName: userID)
    }

    @Test func theMinimumIsInclusive() {
        #expect(!ServerVersion(major: 1, minor: 134, patch: 9).isSupported)
        #expect(ServerVersion(major: 1, minor: 135, patch: 0).isSupported)
        #expect(ServerVersion(major: 4, minor: 0, patch: 1).isSupported)
    }

    @Test func signInRefusesAnOldServerEvenWithWarningsAcknowledged() async throws {
        serve(1, 134)
        let store = try makeStore()
        defer { cleanUp(store) }

        let refusal = SessionStore.SignInError.unsupportedServer(ServerVersion(major: 1, minor: 134, patch: 0))
        await #expect(throws: refusal) {
            try await store.signIn(server: "https://\(host)", apiKey: "KEY", acknowledgeWarnings: true)
        }
        #expect(store.account == nil && store.accounts.isEmpty)
        #expect(!refusal.isServerWarning, "it can't be carried on past")
        #expect(refusal.localizedDescription.contains("1.134.0") && refusal.localizedDescription.contains("1.135.0"))
    }

    @Test func aSignedInAccountIsBlockedUntilItsServerIsUpdated() async throws {
        serve(4, 0)
        let store = try makeStore()
        defer { cleanUp(store) }
        try await store.signIn(server: "https://\(host)", apiKey: "KEY")

        serve(1, 134)
        await store.checkServerVersion()
        #expect(store.unsupportedServer == ServerVersion(major: 1, minor: 134, patch: 0))
        #expect(store.account != nil, "the account and its decisions are kept")

        serve(1, 135)
        await store.checkServerVersion()
        #expect(store.unsupportedServer == nil)
    }

    @Test func aServerThatDoesNotSayIsNotBlocked() async throws {
        serve(4, 0)
        let store = try makeStore()
        defer { cleanUp(store) }
        try await store.signIn(server: "https://\(host)", apiKey: "KEY")

        serve(1, 100, versionStatus: 404)
        await store.checkServerVersion()
        #expect(store.unsupportedServer == nil)
    }
}
