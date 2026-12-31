import Foundation

// The notes the "What's new" sheet tells about. To add a release, put its notes at the top, under its
// MARKETING_VERSION, with a title and a one-line text per item and the most exciting first. Keep the strings in
// Localizable.xcstrings in English, French and Spanish. A build that has no notes of its own shows the newest ones
// before it, so a small fix release needs no entry.
extension ReleaseNotes {
    static let all: [ReleaseNotes] = [
        ReleaseNotes(
            "1.3",
            NewsItem(
                systemImage: "hand.draw",
                title: LocalizedStringResource("Flick and it flies", comment: "What's new in 1.3: title of a note."),
                text: LocalizedStringResource("Photos leave at the speed of your finger: flick them away, or let go gently and they glide off.", comment: "What's new in 1.3: text of a note.")
            ),
            NewsItem(
                systemImage: "lock",
                title: LocalizedStringResource("Full resolution that stays on", comment: "What's new in 1.3: title of a note."),
                text: LocalizedStringResource("Touch and hold the HD button to see every photo in full resolution until you leave the album. Tap it to turn it off.", comment: "What's new in 1.3: text of a note.")
            ),
            NewsItem(
                systemImage: "photo",
                title: LocalizedStringResource("Softer cards", comment: "What's new in 1.3: title of a note."),
                text: LocalizedStringResource("Photos and videos have rounded corners on their card, and cards fade in when you open an album or change the order.", comment: "What's new in 1.3: text of a note.")
            ),
            NewsItem(
                systemImage: "arrow.uturn.backward",
                title: LocalizedStringResource("No more skipped photos", comment: "What's new in 1.3: title of a note."),
                text: LocalizedStringResource("Tapping Undo or a photo in the timeline while a card was flying off could skip the photo you wanted. Not anymore.", comment: "What's new in 1.3: text of a note.")
            )
        ),
        ReleaseNotes(
            "1.2",
            NewsItem(
                systemImage: "arrow.triangle.2.circlepath",
                title: LocalizedStringResource("Sync every album at once", comment: "What's new in 1.2: title of a note."),
                text: LocalizedStringResource("Sync All on Home sends the changes waiting in all your albums together, favorites and rotations included.", comment: "What's new in 1.2: text of a note.")
            ),
            NewsItem(
                systemImage: "trash",
                title: LocalizedStringResource("Delete albums", comment: "What's new in 1.2: title of a note."),
                text: LocalizedStringResource("Touch and hold an album on Home, or right-click it on a Mac, and choose Select. Then delete the albums you no longer need. The photos stay in Immich.", comment: "What's new in 1.2: text of a note.")
            ),
            NewsItem(
                systemImage: "rectangle.stack.badge.plus",
                title: LocalizedStringResource("A smarter album picker", comment: "What's new in 1.2: title of a note."),
                text: LocalizedStringResource("See which albums a photo is already in, and add it to them or take it out.", comment: "What's new in 1.2: text of a note.")
            ),
            NewsItem(
                systemImage: "face.smiling",
                title: LocalizedStringResource("People on your photos", comment: "What's new in 1.2: title of a note."),
                text: LocalizedStringResource("See the faces Immich found, name them, draw one it missed or remove a wrong one, from the details panel. A People button for the card is off by default; turn it on in Action Buttons.", comment: "What's new in 1.2: text of a note.")
            ),
            NewsItem(
                systemImage: "party.popper",
                title: LocalizedStringResource("Finish an album in style", comment: "What's new in 1.2: title of a note."),
                text: LocalizedStringResource("Confetti and a fan of the photos you kept, with what you deleted and the space you freed.", comment: "What's new in 1.2: text of a note.")
            ),
            NewsItem(
                systemImage: "hand.draw",
                title: LocalizedStringResource("Livelier swiping", comment: "What's new in 1.2: title of a note."),
                text: LocalizedStringResource("Photos tilt from where you grab them, and every action has its own haptic.", comment: "What's new in 1.2: text of a note.")
            ),
            NewsItem(
                systemImage: "circle.grid.2x2",
                title: LocalizedStringResource("Buttons your way", comment: "What's new in 1.2: title of a note."),
                text: LocalizedStringResource("Make the card's buttons smaller or larger, or hide them until you tap the photo.", comment: "What's new in 1.2: text of a note.")
            ),
            NewsItem(
                systemImage: "sparkles.rectangle.stack",
                title: LocalizedStringResource("A clearer Home", comment: "What's new in 1.2: title of a note."),
                text: LocalizedStringResource("Special Collections are now called Smart Collections, and Home counts only your own photos and refreshes after you sort.", comment: "What's new in 1.2: text of a note.")
            ),
            NewsItem(
                systemImage: "checkmark.icloud",
                title: LocalizedStringResource("Safer syncing", comment: "What's new in 1.2: title of a note."),
                text: LocalizedStringResource("Favorites and rotations waiting to be sent survive a restart, and copies on your device are deleted only on an exact match.", comment: "What's new in 1.2: text of a note.")
            ),
            NewsItem(
                systemImage: "character.bubble",
                title: LocalizedStringResource("Right numbers in French and Spanish", comment: "What's new in 1.2: title of a note."),
                text: LocalizedStringResource("Some counts showed huge, wrong numbers in French and Spanish. They're correct now.", comment: "What's new in 1.2: text of a note.")
            ),
            NewsItem(
                systemImage: "server.rack",
                title: LocalizedStringResource("Immich 1.135 or newer", comment: "What's new in 1.2: title of a note."),
                text: LocalizedStringResource("The app now needs Immich 1.135 or newer, as older servers can show the wrong photos in an album.", comment: "What's new in 1.2: text of a note.")
            ),
            NewsItem(
                systemImage: "gift",
                title: LocalizedStringResource("What's new, right here", comment: "What's new in 1.2: title of a note about this What's New sheet."),
                text: LocalizedStringResource("After an update, this sheet shows what changed. Open it again from the version line in your account.", comment: "What's new in 1.2: text of a note about this What's New sheet.")
            )
        ),
        ReleaseNotes(
            "1.1",
            NewsItem(
                systemImage: "server.rack",
                title: LocalizedStringResource("Ready for Immich 4", comment: "What's new in 1.1: title of a note."),
                text: LocalizedStringResource("Albums and collections load again on Immich 4 servers, which answer searches differently.", comment: "What's new in 1.1: text of a note.")
            ),
            NewsItem(
                systemImage: "rotate.right",
                title: LocalizedStringResource("Steadier rotations", comment: "What's new in 1.1: title of a note."),
                text: LocalizedStringResource("After a rotation, the app waits for the server's new image before showing it.", comment: "What's new in 1.1: text of a note.")
            ),
            NewsItem(
                systemImage: "checklist",
                title: LocalizedStringResource("Tidier pending changes", comment: "What's new in 1.1: title of a note."),
                text: LocalizedStringResource("Decisions on photos removed from the server are dropped instead of failing to sync.", comment: "What's new in 1.1: text of a note.")
            ),
            NewsItem(
                systemImage: "xmark.circle",
                title: LocalizedStringResource("Fewer false alarms", comment: "What's new in 1.1: title of a note."),
                text: LocalizedStringResource("Leaving a screen while it loads no longer shows an error.", comment: "What's new in 1.1: text of a note.")
            )
        ),
        ReleaseNotes(
            "1.0",
            NewsItem(
                systemImage: "hand.draw",
                title: LocalizedStringResource("Swipe to sort", comment: "What's new in 1.0, the first release: title of a note."),
                text: LocalizedStringResource("Swipe right to keep and left to delete, and choose what swiping up and down does.", comment: "What's new in 1.0, the first release: text of a note.")
            ),
            NewsItem(
                systemImage: "checklist",
                title: LocalizedStringResource("Review before applying", comment: "What's new in 1.0, the first release: title of a note."),
                text: LocalizedStringResource("Check every decision and the space you'll free before anything changes in Immich.", comment: "What's new in 1.0, the first release: text of a note.")
            ),
            NewsItem(
                systemImage: "square.on.square",
                title: LocalizedStringResource("Collections and duplicates", comment: "What's new in 1.0, the first release: title of a note."),
                text: LocalizedStringResource("Sort all your photos or the ones in no album, and compare duplicates side by side.", comment: "What's new in 1.0, the first release: text of a note.")
            ),
            NewsItem(
                systemImage: "livephoto",
                title: LocalizedStringResource("Live photos and star ratings", comment: "What's new in 1.0, the first release: title of a note."),
                text: LocalizedStringResource("Play live photos, GIFs and videos on the card, and rate photos with stars.", comment: "What's new in 1.0, the first release: text of a note.")
            ),
            NewsItem(
                systemImage: "rectangle.stack.badge.plus",
                title: LocalizedStringResource("Albums as you go", comment: "What's new in 1.0, the first release: title of a note."),
                text: LocalizedStringResource("Add photos to albums, the ones you used last first, or swipe down onto a strip of albums.", comment: "What's new in 1.0, the first release: text of a note.")
            ),
            NewsItem(
                systemImage: "slider.horizontal.3",
                title: LocalizedStringResource("Make it yours", comment: "What's new in 1.0, the first release: title of a note."),
                text: LocalizedStringResource("Arrange the card's buttons and the toolbar, and set video sound and auto-advance.", comment: "What's new in 1.0, the first release: text of a note.")
            ),
            NewsItem(
                systemImage: "iphone.slash",
                title: LocalizedStringResource("Tidy your device too", comment: "What's new in 1.0, the first release: title of a note."),
                text: LocalizedStringResource("Turn on Sync deletion with device to also remove a photo's copy from this device when you delete it from Immich.", comment: "What's new in 1.0, the first release: text of a note.")
            ),
            NewsItem(
                systemImage: "person.2",
                title: LocalizedStringResource("Several accounts", comment: "What's new in 1.0, the first release: title of a note."),
                text: LocalizedStringResource("Switch between Immich accounts, each with its own progress, and bring over backups from the Android app.", comment: "What's new in 1.0, the first release: text of a note.")
            ),
            NewsItem(
                systemImage: "macbook.and.iphone",
                title: LocalizedStringResource("iPhone, iPad and Mac", comment: "What's new in 1.0, the first release: title of a note."),
                text: LocalizedStringResource("Sort on Apple silicon Macs with the arrow keys too, and learn the gestures with short tutorials.", comment: "What's new in 1.0, the first release: text of a note.")
            )
        ),
    ]
}
