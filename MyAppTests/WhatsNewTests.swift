import Foundation
import Testing
@testable import Immich_Swipe_iOS

@MainActor
struct WhatsNewTests {
    let defaults = UserDefaults(suiteName: "whats-new-tests-\(UUID().uuidString)")!

    private func notes(_ versions: String...) -> [ReleaseNotes] {
        versions.map { ReleaseNotes($0) }
    }

    private func saveAccount() throws {
        let account = Account(userID: "u1", serverURL: URL(string: "https://immich.example")!, name: "Ada", email: "ada@example.com", avatarColor: nil, lastActive: .now)
        defaults.set(try JSONEncoder().encode([account]), forKey: SessionStore.accountsKey)
    }

    // MARK: Versions

    @Test func versionsCompareAsNumbers() throws {
        #expect(try #require(AppVersion("1.10")) > #require(AppVersion("1.9")))
        #expect(try #require(AppVersion("2.0")) > #require(AppVersion("1.99.99")))
        #expect(try #require(AppVersion("1.2")) == #require(AppVersion("1.2.0")))
        #expect(try #require(AppVersion("1.2.1")) > #require(AppVersion("1.2")))
        #expect(AppVersion("1.x") == nil)
        #expect(AppVersion("") == nil)
        #expect(AppVersion("1..2") == nil)
        #expect(AppVersion("+1.2") == nil)
        #expect(AppVersion("1.-2") == nil)
        #expect(AppVersion(" 1.2") == nil)
    }

    // MARK: Which notes

    @Test func theRunningVersionsOwnNotesShow() {
        #expect(WhatsNew.current(running: "1.1", in: notes("1.2", "1.1", "1.0"))?.version == "1.1")
    }

    @Test func aVersionWithoutNotesShowsTheNewestBeforeIt() {
        let all = notes("1.10", "1.9", "1.2")
        #expect(WhatsNew.current(running: "1.9.3", in: all)?.version == "1.9")
        #expect(WhatsNew.current(running: "1.11", in: all)?.version == "1.10")
        #expect(WhatsNew.current(running: "1.1", in: all) == nil)
    }

    @Test func notesAreOrderedByVersionWhateverTheirOrderInTheList() {
        #expect(WhatsNew.current(running: "2.0", in: notes("1.9", "1.10", "1.2"))?.version == "1.10")
    }

    @Test func pastReleasesStopAtTen() {
        let all = (0...14).reversed().map { ReleaseNotes("1.\($0)") }
        let shown = WhatsNew.releases(running: "1.13", withPast: true, in: all)
        #expect(shown.map(\.version) == (3...13).reversed().map { "1.\($0)" })
        #expect(shown.count == WhatsNew.pastLimit + 1)
        #expect(WhatsNew.releases(running: "1.13", withPast: false, in: all).map(\.version) == ["1.13"])
    }

    @Test func theAppsOwnNotesAreInOrderAndCoverTheVersion() {
        let versions = ReleaseNotes.all.compactMap { AppVersion($0.version) }
        #expect(versions.count == ReleaseNotes.all.count)
        #expect(versions == versions.sorted(by: >))
        #expect(Set(versions.map(\.description)).count == versions.count)
        #expect(ReleaseNotes.all.allSatisfy { !$0.items.isEmpty })
        #expect(WhatsNew.current() != nil)
    }

    // MARK: When it shows

    @Test func aFreshInstallCountsTheNewsAsSeen() {
        let all = notes("1.2", "1.1")
        WhatsNew.processLaunch(running: "1.2", in: all, defaults: defaults)
        #expect(defaults.string(forKey: Setting.Key.whatsNewSeen) == "1.2")
        #expect(!WhatsNew.hasUnseenNews(running: "1.2", in: all, defaults: defaults))
        // The next update brings news.
        #expect(WhatsNew.hasUnseenNews(running: "1.3", in: notes("1.3", "1.2"), defaults: defaults))
    }

    @Test func anUpdateFromAVersionWithoutNewsShowsIt() throws {
        try saveAccount()
        WhatsNew.processLaunch(running: "1.2", in: notes("1.2"), defaults: defaults)
        #expect(defaults.string(forKey: Setting.Key.whatsNewSeen) == nil)
        #expect(WhatsNew.hasUnseenNews(running: "1.2", in: notes("1.2"), defaults: defaults))
    }

    @Test func anEarlierLaunchWithoutAnAccountStillCountsAsUsed() {
        defaults.set(true, forKey: Setting.Key.initialInstallProcessed)
        WhatsNew.processLaunch(running: "1.2", in: notes("1.2"), defaults: defaults)
        #expect(WhatsNew.hasUnseenNews(running: "1.2", in: notes("1.2"), defaults: defaults))
    }

    @Test func itShowsOnceAfterAnUpdateThenNotAgain() {
        let all = notes("1.2", "1.1")
        defaults.set("1.1", forKey: Setting.Key.whatsNewSeen)
        WhatsNew.processLaunch(running: "1.2", in: all, defaults: defaults)
        #expect(WhatsNew.hasUnseenNews(running: "1.2", in: all, defaults: defaults))

        WhatsNew.markSeen(running: "1.2", in: all, defaults: defaults)
        #expect(defaults.string(forKey: Setting.Key.whatsNewSeen) == "1.2")
        #expect(!WhatsNew.hasUnseenNews(running: "1.2", in: all, defaults: defaults))
        // A fix release without notes of its own has nothing new.
        #expect(!WhatsNew.hasUnseenNews(running: "1.2.1", in: all, defaults: defaults))
    }

    @Test func goingBackToAnOlderBuildShowsNothingAndForgetsNothing() {
        let all = notes("1.2", "1.1")
        defaults.set("1.2", forKey: Setting.Key.whatsNewSeen)
        #expect(!WhatsNew.hasUnseenNews(running: "1.1", in: all, defaults: defaults))
        WhatsNew.markSeen(running: "1.1", in: all, defaults: defaults)
        #expect(defaults.string(forKey: Setting.Key.whatsNewSeen) == "1.2")
    }

    @Test func theKeyMatchesAndroid() {
        #expect(Setting.Key.whatsNewSeen == "whats_new_seen")
    }
}
