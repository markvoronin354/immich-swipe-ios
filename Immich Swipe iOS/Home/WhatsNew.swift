import Foundation

/// A version such as "1.2" or "1.10.1", compared part by part as numbers, so 1.10 comes after 1.9. Missing parts
/// count as 0: 1.2 and 1.2.0 are the same.
nonisolated struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    let parts: [Int]

    init?(_ string: String) {
        // Digits only: `Int` alone would also take "+1" or "-1".
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } }) else { return nil }
        self.parts = parts.compactMap { Int($0) }
        guard self.parts.count == parts.count else { return nil }
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { compare(lhs, rhs) == 0 }
    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool { compare(lhs, rhs) < 0 }

    private static func compare(_ lhs: AppVersion, _ rhs: AppVersion) -> Int {
        for index in 0..<max(lhs.parts.count, rhs.parts.count) {
            let left = index < lhs.parts.count ? lhs.parts[index] : 0
            let right = index < rhs.parts.count ? rhs.parts[index] : 0
            if left != right { return left < right ? -1 : 1 }
        }
        return 0
    }
}

/// One thing a release brought (Android's `NewsItem`).
struct NewsItem: Identifiable {
    let systemImage: String
    let title: LocalizedStringResource
    let text: LocalizedStringResource

    var id: String { title.key }
}

/// What a release brought, the most exciting first (Android's `ReleaseNotes`). The notes themselves are in
/// `ReleaseNotes.all`, in `ReleaseNotesList.swift`.
struct ReleaseNotes: Identifiable {
    let version: String
    let items: [NewsItem]

    init(_ version: String, _ items: NewsItem...) {
        self.version = version
        self.items = items
    }

    var id: String { version }
}

/// When the "What's new" sheet opens by itself, with Android's rules (`WhatsNew.kt`, `HomeViewModel`): once after
/// updating to a version with notes, never after a fresh install.
enum WhatsNew {
    /// How many releases before the current one "Past Releases" adds, at most.
    static let pastLimit = 10

    /// The version of this copy of the app.
    static var runningVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// The notes to tell about while `running`: its own, or else those of the newest release before it. A version
    /// that can't be read gets the newest notes.
    static func current(running: String = runningVersion, in all: [ReleaseNotes] = ReleaseNotes.all) -> ReleaseNotes? {
        let sorted = newestFirst(all)
        guard let running = AppVersion(running) else { return sorted.first }
        return sorted.first { AppVersion($0.version).map { $0 <= running } ?? false }
    }

    /// The notes the sheet shows, newest first: the current release, then, `withPast`, up to `pastLimit` before it.
    static func releases(running: String = runningVersion, withPast: Bool, in all: [ReleaseNotes] = ReleaseNotes.all) -> [ReleaseNotes] {
        guard let current = current(running: running, in: all) else { return [] }
        guard withPast else { return [current] }
        let sorted = newestFirst(all)
        let start = sorted.firstIndex { $0.version == current.version } ?? 0
        return Array(sorted[start...].prefix(pastLimit + 1))
    }

    /// Runs at launch, before `TutorialFlags.processInstall()` marks the install as processed. Nothing is new to
    /// someone who just installed the app, so a fresh install counts the current notes as seen. Someone who used
    /// the app before (an account, or tutorial flags from an earlier version) still has to see them.
    static func processLaunch(running: String = runningVersion, in all: [ReleaseNotes] = ReleaseNotes.all, defaults: UserDefaults = .standard) {
        guard defaults.string(forKey: Setting.Key.whatsNewSeen) == nil, !hasUsedBefore(defaults: defaults),
              let current = current(running: running, in: all) else { return }
        defaults.set(current.version, forKey: Setting.Key.whatsNewSeen)
    }

    /// Whether the app was updated to a release whose notes weren't shown yet.
    static func hasUnseenNews(running: String = runningVersion, in all: [ReleaseNotes] = ReleaseNotes.all, defaults: UserDefaults = .standard) -> Bool {
        guard let current = current(running: running, in: all) else { return false }
        guard let seen = defaults.string(forKey: Setting.Key.whatsNewSeen).flatMap(AppVersion.init) else { return true }
        return AppVersion(current.version).map { seen < $0 } ?? false
    }

    /// Closing the sheet, however it was opened, counts as seeing the current notes.
    static func markSeen(running: String = runningVersion, in all: [ReleaseNotes] = ReleaseNotes.all, defaults: UserDefaults = .standard) {
        guard let current = current(running: running, in: all) else { return }
        // Never back: someone who saw newer notes, then went back to an older build, keeps those.
        if let seen = defaults.string(forKey: Setting.Key.whatsNewSeen).flatMap(AppVersion.init),
           let version = AppVersion(current.version), seen > version { return }
        defaults.set(current.version, forKey: Setting.Key.whatsNewSeen)
    }

    private static func hasUsedBefore(defaults: UserDefaults) -> Bool {
        let hasAccount = defaults.data(forKey: SessionStore.accountsKey)
            .flatMap { try? JSONDecoder().decode([Account].self, from: $0) }
            .map { !$0.isEmpty } ?? false
        return hasAccount || defaults.bool(forKey: Setting.Key.initialInstallProcessed)
    }

    private static func newestFirst(_ all: [ReleaseNotes]) -> [ReleaseNotes] {
        all.sorted { (AppVersion($0.version) ?? AppVersion("0")!) > (AppVersion($1.version) ?? AppVersion("0")!) }
    }
}
