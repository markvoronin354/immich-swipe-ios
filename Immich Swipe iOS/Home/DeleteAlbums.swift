import SwiftUI

/// Why some selected albums couldn't be deleted (Android's `AlbumDeletion` once `failed` is set). Each album
/// can fail for its own reason, so the causes are kept side by side.
nonisolated struct AlbumDeletionFailure: Equatable, Sendable {
    /// A 403: the permission the server names, or `album.delete`, which is optional, so the key may well lack it.
    var missingPermission: String?
    /// A 400: Immich's "Not found or no album.delete access", which it answers when the album isn't the user's.
    var notAllowed = false
    /// Anything else, such as a timeout, which trying again may fix.
    var canRetry = false

    init(missingPermission: String? = nil, notAllowed: Bool = false, canRetry: Bool = false) {
        self.missingPermission = missingPermission
        self.notAllowed = notAllowed
        self.canRetry = canRetry
    }

    init(errors: [Error]) {
        for error in errors {
            switch error {
            case ImmichError.http(status: 403, _):
                missingPermission = missingPermission ?? error.missingPermission ?? "album.delete"
            case ImmichError.http(status: 400, _):
                notAllowed = true
            default:
                canRetry = true
            }
        }
    }

    /// One line per cause. While trying again may help, a missing permission is only a possible cause.
    var message: String {
        var lines: [String] = []
        if let missingPermission {
            lines.append(canRetry
                ? String(localized: "Your API key may be missing the \(missingPermission) permission.")
                : String(localized: "Your API key is missing the \(missingPermission) permission."))
        }
        if notAllowed {
            lines.append(String(localized: "Immich only lets an album's owner delete it."))
        }
        if canRetry {
            lines.append(String(localized: "Check your connection and try again."))
        }
        return lines.joined(separator: "\n")
    }
}

/// The button under the album list that deletes the selected albums (Android's `DeleteAlbumsBar`). It takes
/// the place of "Sync All" while selecting.
struct DeleteAlbumsButton: View {
    let count: Int
    let isDeleting: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if isDeleting {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Deleting…")
                    }
                } else {
                    Label("Delete \(count) Albums", systemImage: "trash")
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(.red)
        .disabled(isDeleting)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

/// The circle in front of an album while selecting, ticked when it's selected. Albums that can't be selected
/// keep the space empty, so the names stay in line.
struct AlbumSelectionMark: View {
    let isSelected: Bool
    let isSelectable: Bool

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.title2)
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            .opacity(isSelectable ? 1 : 0)
            // The row says whether it's selected.
            .accessibilityHidden(true)
    }
}
