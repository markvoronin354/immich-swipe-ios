import Observation
import SwiftUI

/// Pushes the settings screen onto the main navigation stack.
struct SettingsRoute: Hashable {}

/// Owns the main navigation path, so any screen (and the profile sheet) can open Settings
/// without knowing how it got where it is.
@Observable
final class Navigator {
    var path = NavigationPath()
    /// While the account sheet, or What's New opened from it, is up. Home waits for it before showing What's New
    /// by itself, since a second sheet would be turned away.
    var isShowingAccountSheet = false

    func openSettings() {
        path.append(SettingsRoute())
    }

    /// Back to the first screen, for example when the account changes. The account sheet goes with the screen
    /// it was opened from, too early to say that it closed.
    func reset() {
        path = NavigationPath()
        isShowingAccountSheet = false
    }
}
