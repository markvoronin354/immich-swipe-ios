import SwiftUI

/// What the current release brought (Android's `WhatsNewPopup`). "Past Releases" adds the notes of the releases
/// before it on the left, a page each, to swipe back through. Opened from the version line in the account sheet,
/// they are there from the start. Closing it, however it was opened, counts as having seen the news.
struct WhatsNewSheet: View {
    /// Newest first: the current release, then the ones before it.
    let releases: [ReleaseNotes]
    /// Records the news as seen. Called once the sheet is gone.
    var onSeen: () -> Void = { WhatsNew.markSeen() }

    @Environment(\.dismiss) private var dismiss
    @State private var showsPast: Bool
    @State private var page: String

    init(withPast: Bool, releases: [ReleaseNotes]? = nil, onSeen: @escaping () -> Void = { WhatsNew.markSeen() }) {
        let releases = releases ?? WhatsNew.releases(withPast: true)
        self.releases = releases
        self.onSeen = onSeen
        _showsPast = State(initialValue: withPast)
        _page = State(initialValue: releases.first?.version ?? "")
    }

    /// Oldest first, so the newest is on the right and the past ones join on its left.
    private var pages: [ReleaseNotes] {
        (showsPast ? releases : Array(releases.prefix(1))).reversed()
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $page) {
                ForEach(pages) { notes in
                    ReleasePage(notes: notes)
                        .tag(notes.version)
                }
            }
            // The system's dots are white, which hides the current one on the light sheet, and they cover the notes.
            .tabViewStyle(.page(indexDisplayMode: .never))
            .safeAreaBar(edge: .bottom) { buttons }
            .navigationTitle(Text("What's New", comment: "Title of the sheet with the release notes."))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .onDisappear(perform: onSeen)
    }

    private var buttons: some View {
        VStack(spacing: 4) {
            if pages.count > 1 {
                PageDots(versions: pages.map(\.version), page: $page)
                    .padding(.bottom, 8)
            }
            Button { dismiss() } label: {
                Text("Got It", comment: "What's New: the button that closes the sheet.")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)

            if !showsPast, releases.count > 1 {
                Button {
                    withAnimation { showsPast = true }
                    // After a moment: VoiceOver would otherwise cut it off as the button goes away under it.
                    Task {
                        try? await Task.sleep(for: .milliseconds(600))
                        AccessibilityNotification.Announcement(String(localized: "Swipe to see earlier versions.", comment: "VoiceOver announcement after Past Releases adds the notes of earlier versions as pages.")).post()
                    }
                } label: {
                    Text("Past Releases", comment: "What's New: the button that adds the notes of earlier versions.")
                }
                .accessibilityHint(Text("Adds the notes of earlier versions as pages before this one.", comment: "VoiceOver hint of the Past Releases button in What's New."))
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

/// Which page is showing. VoiceOver changes the page by swiping up or down on it, as on the system's dots.
private struct PageDots: View {
    let versions: [String]
    @Binding var page: String

    var body: some View {
        HStack(spacing: 8) {
            ForEach(versions, id: \.self) { version in
                Circle()
                    .fill(version == page ? Color.primary : Color.secondary.opacity(0.35))
                    .frame(width: 8, height: 8)
            }
        }
        .animation(.snappy, value: page)
        .accessibilityElement()
        .accessibilityLabel(Text("Version \(page)", comment: "What's New: the version whose notes a page shows."))
        .accessibilityAdjustableAction { direction in
            guard let index = versions.firstIndex(of: page) else { return }
            let next = direction == .increment ? index + 1 : index - 1
            if versions.indices.contains(next) { withAnimation { page = versions[next] } }
        }
    }
}

/// The notes of one release. They scroll when they don’t fit.
private struct ReleasePage: View {
    let notes: ReleaseNotes

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Version \(notes.version)", comment: "What's New: the version whose notes a page shows.")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)

                ForEach(notes.items) { NewsRow(item: $0) }
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct NewsRow: View {
    let item: NewsItem
    @ScaledMetric(relativeTo: .title3) private var badgeSize = 44
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // At accessibility sizes the badge goes above the text, which then has the full width.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        layout {
            Image(systemName: item.systemImage)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: badgeSize, height: badgeSize)
                .background(.tint.opacity(0.15), in: .rect(cornerRadius: badgeSize * 0.3))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.headline)
                Text(item.text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("After an update") {
    WhatsNewSheet(withPast: false, onSeen: {})
}

#Preview("From the account sheet") {
    WhatsNewSheet(withPast: true, onSeen: {})
}
