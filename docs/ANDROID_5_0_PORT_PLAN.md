# Porting plan: Android 4.8.0 → 5.0.0

The iOS app matches Android 4.8.0 (Nov 22 2026). This plan covers what Android added up to commit
`05cc06f` (Dec 27 2026, release 5.0.0) that iOS should get too. Paths are relative to `Immich Swipe iOS/`.
Look up each commit with `git show <hash>` in the Android repo
(https://github.com/markvoronin354/immich-swipe-apk).

Not ported on purpose: the neumorphic and glass app styles, and Android-only animations (popups that morph
out of their buttons, the trash can, photos flying into the counts, flying album covers).

Tick each box when its change is merged.

---

## Phase 1: data safety (do first)

### 1.1 Exact size match for "Sync deletion with device" (06df9e3). Done
- [x] `Swipe/LocalPhotoDeletion.swift`: dropped the 1 MB `sizeTolerance`. `sizeMatches` only returns true when
  both sizes are known and equal, and assets of unknown size aren't looked for at all.
- [x] Comments updated.
- [x] Tests in `MyAppTests/LocalPhotoDeletionTests.swift`.

**Why:** a different photo with the same name, up to 1 MB bigger or smaller, could be deleted from the device.
If Immich didn't know a photo's size, any local file with that name matched.

### 1.2 Keep pending favorites and rotations across restarts (5f985a1). Done
- [x] New SwiftData model `PendingEditRecord` in `Swipe/DecisionStore.swift`: one row per account and asset,
  with `favorite: Bool?`, `rotation: Int?` and the album it was made in. It's added to the schema, which
  SwiftData migrates on its own. Android keeps favourites only (`pending_favorites`); iOS keeps rotations too.
- [x] `DeckModel` loads them when a deck opens and saves every change straight away (`setFavoriteOverride`,
  `setRotation`). They're cleared once applied, and for photos deleted, locked or gone from the server.
  "Remove data" clears them too.
- [x] A saved favourite the server already has is dropped. This is only checked against photos fresh from
  the server, never the saved listing.
- [x] Home's "N to apply" counts them, except for photos that already have a decision waiting.
- [x] Favourites are sent first, before delete, archive and lock (`ApplyChanges.swift`).
- [x] After an apply, only what was actually sent is cleared, so a change made while it ran is kept. A
  rotation on a photo Immich already has edits for is cleared, since it can never be sent.
- [x] Backup export/import: left out on purpose. The format is Android's, and Android doesn't export them either.
- [x] Tests in `DecisionStoreTests`, `DeckModelTests` and `ApplyChangesTests`.

Known gaps, both minor:
- A saved edit on a photo that never shows up in any listing again (deleted elsewhere before the deck reopened,
  with no saved listing) isn't checked, so it can keep the album at "1 to apply". This is the same as
  for decisions today.
- An edit counts under the album it was made in, so taking the photo out of that album leaves the count
  there. Item 2.1/2.3 can count by asset instead.

### 1.3 Block review-list undo while applying (part of acab81b). Done
- [x] `Swipe/DeckReviewSheet.swift`: the "Undo" swipe action is disabled while applying.
- [x] `DeckModel.removeDecision` refuses while applying, which also covers the delete grid and the viewer.
- [x] Test: `ApplyChangesTests.aDecisionCantBeRemovedWhileApplying`.
- [ ] Optional, not done: `markSynced` doesn't check that a decision is unchanged. The UI now blocks every way
  to change one mid-apply.

---

## Phase 2: correct counts

### 2.1 Count only your own photos on Home (684a8e7). Done
- [x] `ImmichClient.ownedAssetCount` sums `GET /api/timeline/buckets` (with `albumId`, `userId`, `visibility`).
  "All Photos" and every album now count the photos you own, and archived ones only with the setting. If the
  server can't say, the old counts are used. That includes a key without `timeline.read`, which Android
  doesn't list as needed either.
- [x] Albums with none of your photos are recorded as "Nothing to sort" without being opened.
- [x] A refresh keeps the last album counts on screen until the new ones are in.
- [x] Tests in `HomeSectionsTests` (`HomeModelArchiveCountTests`). The fake server now passes a GET's query
  items to handlers as the body.

### 2.2 Exact album totals and cache reuse for big albums (c35554e). Done
- [x] `AssetListCache` keeps a `SyncState` for each listing: the server's raw total and how many photos the
  last complete load kept. It's saved only when the statistics call worked, because without it a newer
  server's search total is just the page size.
- [x] `DeckModel.loadListing` trusts the saved listing when the raw total hasn't changed and nothing was
  dropped since, so multi-page albums with other people's or hidden photos past page 1 open from the cache.
  While paging, the total is the last count moved by the server's change, and it's exact after a full pass.
- [ ] Known gap: if another user removes a photo while you add one past page 1, the raw total stays the same
  and the new photo is missed until the next change. Albums with only your own photos already had this.
  Comparing the album's `updatedAt` would close it.

### 2.3 Refresh Home counts after changes are applied (013ee76). Done
- [x] `DeckModel` and `DuplicatesModel` have an `onServerChange` callback. It's called after a delete, archive
  or lock is applied, a photo is added to an album or one is created, or duplicates are trashed.
- [x] `HomeModel.refreshAfterReturning()` reloads everything when Home reappears after such a change, and
  otherwise only reads local progress, as before.
- [x] Follow-up: `.task(id: includeArchived)` already reloaded Home on every return, so the two loaded at once.
  It's now an `onChange`, and a cancelled reload keeps the "server changed" flag.

### 2.4 Backups off the main thread (512bd87). Done
- [x] Export reads and encodes on a background context (`exportBackupInBackground`).
- [x] Import reads and decodes the file in the background. The writes stay on the store's own context, so
  every later read sees them, but they go in batches of 500 that yield to the screen in between.
- [x] Settings shows a spinner in the Database header and disables its buttons while one runs.

### 2.5 Small rotation gaps (977ea6c). Done
- [x] `Swipe/ApplyPlan.swift`: no rotations for photos being locked. Their favourites are still sent, first.
- [x] `Swipe/ApplyChanges.swift`: a 404 from the edits endpoint (a server older than 2.5.0) ends the rotation
  step without a failure. The rotations stay on this device, as on Android.

---

## Phase 3: small features

### 3.1 Different haptics per action (9c5b009). Done
- [x] `SwipeAction.feedback`: a heavy impact for delete, a rigid click for undo, a light tick for the rest.
- [x] A drag plays it once, from the stamp, when it crosses the threshold. Letting go plays nothing more.
- [x] Buttons, keys, edge taps, VoiceOver actions and flicks too short to reach the stamp play it when they
  act (`CardMotion.fly`, and `swipe` in the viewer). Favourite with auto-advance plays only once.
- [x] The old light tick on every decision is gone, and so is the viewer's tick whenever the shown photo's
  favourite state changed.

### 3.2 Tilt from where the photo is grabbed (b52d001). Done
- [x] `CardTilt.factor` (`Settings/Settings.swift`): 1 at the top edge to -1 at the bottom, never closer to 0
  than 0.35. Tests in `SettingsTests.swift`.
- [x] The card (`CardMotion.tiltFactor`) sets it when a drag becomes a card drag and keeps it after letting go,
  so it springs back or flies off leaning the same way. Buttons, keys and taps lean as before.
- [x] The viewer gets the grab point through `ViewerDrag.changed(_, grabY:)`, measured against the screen's
  height as on Android. The tutorial's demo leans as before.

### 3.3 Optional API key permissions on login (09c3ea0). Moved
- Android's list names the permissions for deleting albums, removing photos from albums and managing people.
  iOS has none of those features yet, so listing them now would ask for access nothing uses. Each one now
  adds its own line, in `Session/LoginView.swift:175-184` and `README.md`, with 4.1, 4.3 and 5.1. The alert
  already scrolls when its text is long.

### 3.4 Home wording (29d97ef, b45af21). Done
- [x] "Special Collections" is now "Smart Collections" (chosen 2026-12-27). The names were already plain
  ("All Photos", "Not in Any Album") with no descriptions.
- [x] Completed albums say "Completed · N sorted" on the line under the name, and long names wrap onto two lines.
- [x] Already as on Android: "Search albums", "3 of 10 sorted", "Nothing to sort", and the amber unsynced badge.
- [x] es/fr strings added; the unused "Special Collections" entry is gone.

### 3.5 Button size slider (6d43076). Done
- [x] `Settings/Settings.swift`: `ActionButtonSize` (85–150%, step 5, default 100), stored under Android's
  `action_button_size` key and carried by `CardButtonLayout.sizePercent`. "Reset to defaults" resets it.
- [x] `Settings/InteractionsSettingsView.swift`: a "Button Size" section with a sample of two real card
  buttons (`CardButtonSample`) above a slider that follows the drag. es/fr strings added.
- [x] `metrics(fitting:)` starts from the chosen size and still shrinks a crowded corner, down to iOS's
  existing 36 pt floor (85% is 40.8 pt). The swipe badge keeps clear of the bigger buttons.
- [x] Symbols are drawn with a font of the button's size instead of being stretched, so they stay sharp.

### 3.6 Hide the card's buttons until you tap (05cc06f, 00ef792). Done
- [x] `Settings/Settings.swift`: `CornerButtonVisibility` (Shown / Hidden) under Android's `button_visibility`
  key, default Shown. A "Button Visibility" section on the Action Buttons screen, with a footer that changes
  with the choice. "Reset to defaults" resets it. es/fr strings added.
- [x] `Swipe/CardControlsState.swift`: Android's `CardControlsState`, kept by the card stack for every card.
  With Hidden, a tap in the middle (once it can't become a double tap) brings up the corner buttons for 3 s
  after the last touch; a finger on the card or open details keeps them. The long press still hides
  everything, and the next tap brings it all back. With VoiceOver or Switch Control on the buttons stay.
  Touches come from `CardPinchGesture`'s tracker, which also sees those on the buttons.
- [x] The corner buttons slide off to the side (a row up or down) and the size, video and LIVE pills past the
  nearest edge, fading as they go, and come back the same way. Fade only with Reduce Motion. Pills move into
  the room of buttons that hid by themselves. Tests in `MyAppTests/CardControlsStateTests.swift`.

---

## Phase 4: medium features

### 4.1 Album membership in the add-to-album picker (5b9d35f, badbb98). Done
- [x] `Swipe/AddToAlbumSheet.swift`: a new `AlbumPicker` (Android's dialog state) ticks the albums the photo is
  already in (`DeckModel.albumIDs(containing:)`, virtual ones never). Tapping a ticked one removes the photo
  (`DeckModel.remove(_:from:)`, DELETE `/albums/{id}/assets`), another adds it. The tick follows; the count
  only moves when the server changed the album ("duplicate" and "not_found" leave it). A spinner shows per
  album, the sheet stays open until Done (which replaces Cancel, answers Escape, and waits for changes under
  way so their errors aren't lost), and a new album joins the top ticked (Create waits for the ticks to load).
  Changes call `onServerChange`. Only failures show a message; a 403 on removal names `albumAsset.delete`
  unless the server names another. The "Added to" banner is gone.
- [x] Each opening gets its own picker for its own photo, so a late reply only reaches the picker that asked.
  A removal drops the photo from that album's saved listings (`AssetListCache.remove(assetIDs:userID:albumID:)`,
  Android's `onAssetRemovedFromAlbum`). Recent albums are in UserDefaults, so that write can't fail.
- [x] `AlbumDropStrip.swift`: tiles of albums already holding the dragged photo get a tick, loaded as the drag
  starts. A new drag cancels the last one's load, and ticks for a card that's gone are dropped. Dropping still
  only adds. (Android's strip shows no ticks.)
- [x] `albumAsset.delete` (to remove photos from albums) is under "Optional:" on login and in the README, where
  it had been in the required list. es/fr strings added. Tests in `DeckModelTests.swift`.

### 4.2 "Sync all" from Home (ed16291, 5f985a1). Done
- [x] `Home/SyncAllSheet.swift`: a "Sync All (N changes)" button in a bar under the album list, shown only while
  `totalProgress.unsynced` > 0. It sends every unsynced decision, favourite and rotation of the account,
  whichever album it was made in (`Home/SyncAllModel.swift`, Android's `SyncAllViewModel`).
- [x] The sheet first lists what will be sent with the deck review's `PlanLines`. On an error it stays open with
  `OutcomeLines` and lists what's left; Sync All tries again. Home reloads after (everything if photos were
  trashed, archived or locked, else the progress).
- [x] No deck is open, so the plan comes from the store (`ApplyPlan.make(assets:decisions:...)`, sizes saved
  with the decisions); the server is asked whether a rotated photo already has edits. If it can't say (other
  than a 400/404 for a gone photo), that rotation waits for the next sync and the sheet says so. Rotations
  skipped on edited photos alone still let it run, which clears them. Bookkeeping the deck's `integrate` does
  is in `DecisionStore.clearSentEdits` and `AssetListCache.remove`. History as a deck apply.
- [x] If a step fails (not a 403), the photos it left are checked one by one: a 400 or 404, a trashed photo or
  another owner's drops their decisions and edits, and the rest is sent again, once, as on Android.
- [x] "Sync deletion with device": names and sizes from the saved listings (`AssetListCache.assets(ids:userID:)`),
  else from the server. A deck apply still running holds Sync All back (`DeckModel.onApplyingChange`), and the
  list is made again when it ends. `sync()` reads the plan again first; if it differs from the list, the new
  list is shown and nothing is sent until another tap. es/fr strings added. Tests in `MyAppTests/SyncAllModelTests.swift`.

### 4.3 Select albums with a long press and delete them (5fc0961, 09c3ea0, 96571e4). Done
- [x] `ImmichClient.swift`: `deleteAlbum(id:)` (DELETE `/albums/{id}`, needs the `album.delete` permission).
  `Album.canDelete(userID:)` and `isShared(besides:)` as Android's `canDelete` and `isSharedByUser`.
- [x] `HomeView.swift`: iOS Home has no grid, so only the list. A long press opens a context menu with "Select"
  (for someone else's album it's greyed out, saying only the owner can delete it; smart collections and the
  hidden "SKIP" album have none),
  and VoiceOver gets "Select" as a row action. While selecting, a tap ticks or unticks an album instead of
  opening it, smart collections and other people's albums fade and can't be tapped, the title says "N Selected"
  and Cancel replaces Statistics and the profile. Unticking the last album ends the selection, as on Android.
- [x] "Delete N Albums" (red) takes the place of "Sync All" (`Home/DeleteAlbums.swift`). The alert names the
  albums, says the photos stay, and warns when one is shared that it goes for everyone. Only the album is
  deleted: decisions made in it stay for Sync All; its saved listings and sync state, and its "nothing to sort"
  mark, are dropped. Home loads again after.
- [x] Albums that fail stay selected, and an alert gives each cause a line (`AlbumDeletionFailure`): a 403 names
  the permission the server gives, or `album.delete`; a 400 says only an album's owner can delete it; anything
  else says to check the connection. Try Again shows only with that last cause, and then the permission reads
  "may be missing". An album gone although its request failed counts as deleted. Albums deleted from Home stay
  out of loads that began earlier, and a load drops selected albums that are gone.
- [x] `album.delete` (to delete albums) is under "Optional:" on login and in the README. es/fr strings added.
  Tests in `MyAppTests/AlbumDeletionTests.swift`.

### 4.4 Celebration when you finish an album (398d0c9, 2fb99b0). Done
- [x] `Swipe/AlbumFinishedView.swift` replaces `FinishedView`: a fan of up to 5 kept photos spread over the album
  under the title (on a glass pane, so it reads over any photo), confetti (`Swipe/ConfettiBurst.swift`, a Canvas
  in a TimelineView that is removed after 1.6 s), and counts for deleted, kept and space freed that count up.
  The pending changes line and "Review Decisions" stay. With no photo to show, a party popper takes the fan's place.
- [x] Photos marked for deletion show only when nothing was kept, and locked photos never do. The size reads
  "~ 12 MB" while a photo to delete has no known size (`Deck.isDeletedSizeEstimated`), on the review sheet's
  delete tile too; it's hidden on both when none has a known size, rather than "~ Zero KB". Android also counts unsorted photos of unknown size,
  which a finished deck doesn't have.
- [x] `DeckModel.hasJustFinished` is set only by the decision that sorts the last undecided photo once the listing
  is complete (not while pages are still loading), and cleared once the screen has started, by undo and by "Reset
  album". Opening a sorted album, or deciding a sorted photo again, shows the end state. iOS has no bulk mode yet,
  so only swipes, buttons and drops trigger it.
- [x] It waits while a sheet or the full-screen viewer covers the deck (Keep in the album sheet, a swipe in the
  viewer), then starts once the cover has slid away. It plays once: leaving and coming back shows the end state.
- [x] Reduce Motion: no confetti, fan or counting, just the end state. VoiceOver reads the counts as one summary
  with the final numbers, and the photos are hidden from it. At accessibility text sizes the counts stack.
- [x] French and Spanish "kept" agree with the number. A String Catalog plural must contain its number, so the
  label has two strings, picked by `count == 1` (Xcode's build fails on a plural variant without the number:
  "Plural variation requires referencing the number in the string"); French 0 therefore reads "gardées" (Android: "gardée").
- [x] es/fr strings added; the unused "All sorted", "Deleting frees" and "Kept · Deleted" entries are gone.
  Tests in `AlbumFinishedTests` and `DeckModelTests`.

### 4.5 What's new after an update (567fa78). Done
- [x] Save the last version seen (`whats_new_seen`, as on Android; `Home/WhatsNew.swift`). On Home, open a sheet
  once with the highlights, with the last 10 releases' notes to swipe back through (`Home/WhatsNewSheet.swift`).
  iOS has no fixed `WHATS_NEW_RELEASE`: the sheet tells about the running version's notes, or else the newest
  ones before it, so a fix release without notes shows nothing new. Versions compare as numbers (1.10 > 1.9),
  and the seen version never goes back after a downgrade. A fresh install counts the notes as seen; an app with
  an account or with `initial_install_processed` set (so `WhatsNew.processLaunch()` runs before
  `TutorialFlags.processInstall()`) still sees them. As on Android it waits for Home to load and stays away while
  the one-time storage notice is up. It also waits while Home isn't on top or has a sheet or alert up (Statistics,
  Sync All, the deletion alerts, or the account sheet, which `Navigator.isShowingAccountSheet` reports), since
  SwiftUI turns a second sheet away, then gives a closing sheet 0.6 s to slide off. Closing it any way counts as seen.
- [x] Android's carousel is a paged `TabView`, oldest on the left; "Past Releases" adds up to 10 older pages,
  with the page dots on a backing so they show in light mode. A row is the icon in a tinted badge, title and
  text; at accessibility sizes the badge goes above the text. Close (Escape on the Mac) and "Got It" close it.
  Android's "Choose a style" button has no iOS counterpart (no app styles), and there are no x.y.1 sub-notes yet.
- [x] Reopen it from the version line in `Session/ProfileSheet.swift` ("v1.1 · What's New"), which closes the
  account sheet first and opens it with the past releases already there, as on Android. VoiceOver reads it as
  "What's New in version 1.1"; "Past Releases" announces the new pages after a moment, once the button has gone.
- [x] Notes for iOS in en/fr/es in `Home/ReleaseNotesList.swift`: 1.0 (the first release), 1.1 (Immich 4) and
  1.2 (this port). MARKETING_VERSION is still 1.1, so today it shows 1.1; bumping to 1.2 shows the port's notes.
  Tests in `MyAppTests/WhatsNewTests.swift`.

---

## Phase 5: large feature

### 5.1 People management (b2bc2b9, 0930a41, 8c2fe29, d93bcdb, 87fa5b3). Done
- [x] `Immich/ImmichClient.swift`, `Requests.swift`, `Models.swift`: `getFaces(assetID:)` (GET `/faces?id=`),
  `getAllPeople()` (GET `/people`, 500 a page, hidden people left out, until `hasNextPage` is false or a page is
  empty), `createPerson`, `renamePerson` (names trimmed), `assignFace` (PUT `/faces/{personId}` with the face's id
  in the body, as the server and Immich's web app read it), `deleteFace` (DELETE with `force: false`, so a rescan
  doesn't find it again) and `createFace` (POST `/faces`), logged under Android's "PeopleRepository" tag.
  `Person`, `AssetFace` (its box as fractions of its picture) and `.personThumbnail` for avatars.
- [x] `People/PeopleModel.swift` (`@Observable`, one per sheet, so a new photo always starts over) behind a
  `PeopleService` protocol, as Android's view model sits on `PeopleRepository`. Faces and people load together;
  the faces show as soon as they're in, and a people list a change already read again isn't overwritten. A
  change reads the faces back (and the people after creating or renaming one); a person that couldn't be
  created isn't given the face, but joins the picker straight away (a people list read before it existed
  keeps it), and the people are read back even when a later step fails, so "Create" isn't offered for the name
  again. Faces that can't be read back after a change show an error rather than staying silently out of date.
  Named people first, A to Z. A drawn face goes out in the existing faces' pixel space (faces without a picture
  size are skipped), else the loaded picture's, at least 1 px each way.
- [x] `People/PeopleSheet.swift`: the server's edited preview (`edited=true`, as everywhere in the app), so the
  boxes land on the faces of a rotated photo. The photo is framed with rounded corners and capped at 55% of the
  sheet's height. Boxes: accent and thicker when selected, white for named faces with the name under the box,
  dashed for unnamed ones (so it doesn't rest on colour alone). A tap on a box or on a face chip under the photo
  selects it (on iOS a second tap on the box deselects it); the panel then has the name field (Return or the
  tick saves), "Assign Person" and "Remove Face" (with an alert). "Add a Face" is a labelled capsule under the
  photo, filled while drawing, disabled while the faces load; a drag of at least 3% each way opens the person
  picker. The picker sheet has search, a spinner until the people are in, and "Create “name”" only then and
  only for a name not taken.
- [x] Matches the app's sheets: a `NavigationStack` with the inline title and the Close (xmark) button the other
  sheets use, Escape closes it on the Mac (and Cancel closes the picker). Hints, the empty state and errors are
  tonal rounded notes; the error has a close button. Close and swipe-down wait for a change under way, and
  scrolling is off while drawing so a drag draws. A drag with the mouse draws too.
- [x] A refusal names the missing permission ("Your API key is missing the face.update permission."). iOS
  difference: a 403 that doesn't name one falls back to the permission the refused call needs (`face.read`,
  `person.read`, `person.create`, `person.update`, `face.update`, `face.delete`, `face.create`), as album deletion
  does; other errors say to check the connection, with a load-specific line, and "No faces detected" doesn't show
  when the faces couldn't be read.
- [x] VoiceOver: each box is a button named after its person ("Unnamed" otherwise) with a hint and the selected
  trait; while drawing, the photo says how to draw and offers "Add a Face in the Middle", since VoiceOver can't
  drag a box. At accessibility text sizes the two buttons stack.
- [x] A People card button (`face.smiling`), off by default and top left (`show_people_icon`, `people_icon_pos`,
  as on Android), last when it shares a corner, in Settings › Action Buttons with the others and reset with
  them. Shown on videos too. Android's `MetadataPanel` People row is ported as a "People · View and Edit" row in
  the details panel, under Albums, which opens the same sheet.
- [x] Face (All), `person.read`, `person.create` and `person.update` (to manage people) are under "Optional:" on
  login and in the README (with the face permissions spelled out, and a feature line). es/fr strings added, with
  translator comments. A People note in the 1.2 "What's new" (off by default, turned on in Action Buttons).
  Tests in `MyAppTests/PeopleClientTests.swift`, `PeopleModelTests.swift` and `SettingsTests`.

---

## Phase 6: after 5.0.0

### 6.1 Undo while a card flies off (23eab34). Done
- [x] The Undo button, its shortcut and the viewer's Undo wait for the flight to end and then take back that swipe
  (`CardMotion.undoFromButton`). The swipe already stayed with its own photo on iOS, but then moved the deck past the
  one Undo had brought back. Android drops the swipe instead. Tests in `DeckModelTests`.
- [x] A timeline thumbnail tapped during the flight is shown once the swipe has landed (`CardMotion.jump`).

### 6.2 Rounded corners on the photo itself (3cb16bd). Done
- [x] Photos, GIFs, originals, videos and live photos on a card have the card's 28 pt corners whatever their shape
  (`RemoteImage.cornerRadius`, `PlayerSurface.cornerRadius`). Android does this only in its neumorphic and glass
  styles; iOS has no styles, so always. The full-screen viewers stay square.

### 6.3 Lock full resolution with a long press (a67caeb, 3400902). Done
- [x] Holding the HD button, on the card or in the viewer, keeps originals on until the album is closed, whatever
  "Stay enabled while swiping" says; a tap, or holding again, turns it off (`DeckModel.toggleFullResolutionLock`).
  A lock in the badge's corner shows it stays on, also when that comes from the setting, as on Android.
- [x] Without a lock it still belongs to one photo, so a jump ends it. An original that fails to load leaves the
  lock on, since the preview stays underneath.
- [x] VoiceOver: "Stays on" as the button's value and an action to lock it or turn it off. The setting's footer
  explains the hold. es/fr strings added. Tests in `ActionButtonTests`.

### 6.4 Cards fly off at the speed of the finger (544c607). Done
- [x] `Swipe/CardFlight.swift`: the card leaves at the speed it was let go of (up to 3200 pt/s) and speeds up steadily,
  so a flick is quicker than a slow release. It drifts on along the other axis; in the viewer that axis goes back to
  the middle, as on Android. Buttons, keys and taps leave at full speed. Tests in `CardFlightTests`.
- [x] A card or page flies just far enough to be gone, however it leans (`CardFlight.distanceToClear`), and a viewer
  page leans less on an iPad, as the card does. Longer flights speed up more, so an iPad's take no longer.
- [x] The card's pull-down undo keeps its short slide and fade, which iOS chose over Android's.

### 6.5 Fades (f6473a3, 1ef028f). Done
- [x] The cards fade in when they take the spinner's place (`SwipeDeckView.fadeCardsIn`). When the order changes, the
  old top card stays over the new one and fades out (`DeckModel.outgoingCard`, `OutgoingCard`); a swipe, or an undo
  that brings it back, cuts that short. Both wait up to 0.4 s for the new photo.
- [x] The albums in the add-to-album sheet fade in once loaded. Tests in `DeckModelTests`.

Not ported: 0f4859a (cross-fade between loading, login and home), 8e713dc and 925ca5a (screens rising into place),
a3f60b1 and 09fd0a4 (Android's account popup). ff83b33 (failed favorites) was already right on iOS.

---

## Checked, nothing to port
- a56a8fc (ordered write queue): iOS writes on the main actor in order.
- 0c98ef9 (old account's key): `SessionStore.activate()` swaps the account and client together.
- b1e0feb (Home loads once): `.task(id:)` already does this.
- 270523e (re-sorting on every swipe): iOS only re-sorts when the pile or the order changes.
- 06df9e3 (duplicates scope, session reads, logout): already correct. Only local deletion needed fixing (1.1).
- 9d48c90 (deep links), 5df4c76 (Best Shot), 510f88d (network monitor), 9ec7ba9 (reminder count): iOS doesn't
  have these.
