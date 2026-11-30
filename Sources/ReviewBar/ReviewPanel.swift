import AppKit
import SwiftUI
import ReviewBarCore

struct ReviewPanel: View {
    @ObservedObject var store: ReviewStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openReviewBarSettings) private var openSettings

    /// Height of the scrollable sections, the fixed header + footer, and the screen's visible area.
    @State private var contentHeight: CGFloat = 0
    @State private var chromeHeight: CGFloat = 0
    @State private var screenHeight: CGFloat = NSScreen.main?.visibleFrame.height ?? 800

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.measured(ChromeHeightKey.self)

            ScrollView(.vertical) {
                sections
                    .frame(width: 400, alignment: .leading)
                    .measured(ContentHeightKey.self)
            }
            // Short content: exactly its height. Long content: scrolls, panel stays on screen.
            .frame(height: min(contentHeight, max(100, screenHeight - 40 - chromeHeight)))

            footer.measured(ChromeHeightKey.self)
        }
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
        .onPreferenceChange(ContentHeightKey.self) { contentHeight = $0 }
        .onPreferenceChange(ChromeHeightKey.self) { chromeHeight = $0 }
        // MenuBarExtra(.window) grows its window when content grows but never
        // shrinks it again (e.g. after collapsing a section), leaving the panel
        // centered in an oversized window. Size the window to the content ourselves.
        .background(PanelWindowSizer(screenHeight: $screenHeight))
        .task { await store.refreshIfStale() }
    }

    @ViewBuilder
    private var sections: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem = store.configProblem {
                HoverRow(action: { showSettings(.teams, store: store, open: openSettings) }) {
                    Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 6)
            } else if store.needsTeamSelection {
                HoverRow(action: { showSettings(.teams, store: store, open: openSettings) }) {
                    Text("Pick teams to watch…")
                }
                .padding(.top, 6)
            }
            if let snapshot = store.snapshot {
                if !snapshot.forYou.isEmpty {
                    ForYouSection(items: snapshot.forYou, store: store)
                }
                ForEach(snapshot.teams) { team in
                    if snapshot.teams.count > 1 {
                        Text(verbatim: team.team.handle)
                            .font(.headline)
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                            .padding(.bottom, 2)
                    }
                    TeamSection(team: team, store: store)
                }
            }
        }
        .padding(.bottom, 10)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HoverRow(action: { showMainWindow(on: oldestNeedsInput, store: store, openWindow: openWindow) }) {
                HStack {
                    Text("Open ReviewBar…")
                    Spacer()
                    Text("⌘O").foregroundStyle(.secondary)
                }
            }
            .keyboardShortcut("o")
            .padding(.top, 6)
            HoverRow(action: { showSettings(.teams, store: store, open: openSettings) }) {
                HStack {
                    Text("Settings…")
                    Spacer()
                    Text("⌘,").foregroundStyle(.secondary)
                }
            }
            .keyboardShortcut(",")
            HoverRow(action: { NSApp.terminate(nil) }) {
                HStack {
                    Text("Quit ReviewBar")
                    Spacer()
                    Text("⌘Q").foregroundStyle(.secondary)
                }
            }
            .keyboardShortcut("q")
            .padding(.bottom, 6)
        }
    }

    /// The "Needs our input" entry asked longest ago, across teams.
    private var oldestNeedsInput: String? {
        let entries = (store.snapshot?.teams ?? []).compactMap { $0.entries[.needsInput]?.first }
        return entries.min {
            ($0.classification.latestAsk?.at ?? .distantFuture) < ($1.classification.latestAsk?.at ?? .distantFuture)
        }?.id
    }

    /// One team: "Architecture inbox"; several teams get their own "@org/slug" sections.
    private var title: String {
        let teams = store.config.watchedTeams
        guard teams.count == 1, let slug = teams[0].split(separator: "/").last else { return "ReviewBar" }
        return Self.title(slug: String(slug))
    }

    /// "architecture" → "Architecture inbox"
    private static func title(slug: String) -> String {
        "\(slug.prefix(1).uppercased())\(slug.dropFirst()) inbox"
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary)
                .frame(width: 30, height: 30)
                .overlay(
                    Image(systemName: "arrow.triangle.pull")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                )
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(statusText)
                    .font(.subheadline)
                    .foregroundStyle(store.errorMessage == nil ? Color.secondary : Color.red)
                    .lineLimit(2)
            }
            Spacer()
            Button {
                Task { await store.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(store.isLoading)
            .help("Refresh now")
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var statusText: String {
        if let error = store.errorMessage { return error }
        if store.isLoading { return "Refreshing…" }
        if let updated = store.lastUpdated {
            let age = updated.shortAge
            return age == "now" ? "Updated just now" : "Updated \(age) ago"
        }
        return "Loading…"
    }
}

// MARK: - Sections

private struct SectionLabel: View {
    let title: String
    let count: Int
    let color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title.uppercased())
                .font(.subheadline.weight(.semibold))
                .tracking(0.4)
                .foregroundStyle(color)
            Text(verbatim: "\(count)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }
}

private struct ForYouSection: View {
    let items: [InboxItem]
    @ObservedObject var store: ReviewStore
    @Environment(\.openWindow) private var openWindow
    private let maxRows = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(title: "For you", count: items.count, color: .purple)
            ForEach(items.prefix(maxRows)) { item in
                HoverRow(action: { showItem(id: item.id, url: item.url, store: store, openWindow: openWindow) }) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).lineLimit(1).truncationMode(.tail)
                        Text(verbatim: "\(item.repo) #\(item.number) · \(item.author) · \(item.createdAt.shortAge)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .help(item.title)
            }
            if items.count > maxRows {
                HoverRow(action: { openURL(GitHubLinks.reviewRequested) }) {
                    Text(verbatim: "+\(items.count - maxRows) more on GitHub").foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct TeamSection: View {
    let team: TeamInbox
    @ObservedObject var store: ReviewStore
    @State private var expanded: Set<Tier> = []

    private func entries(_ tier: Tier) -> [InboxEntry] { team.entries[tier] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let needsInput = entries(.needsInput)
            SectionLabel(title: "Needs our input", count: needsInput.count, color: .orange)
            if needsInput.isEmpty {
                Text("Nothing waiting on the team")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
            }
            VStack(spacing: 8) {
                ForEach(needsInput) { entry in
                    AskCard(entry: entry, store: store)
                }
            }
            .padding(.horizontal, 10)

            let teammate = entries(.teammateHasIt)
            if !teammate.isEmpty {
                SectionLabel(title: "A teammate has it", count: teammate.count, color: .blue)
                ForEach(teammate) { entry in
                    TeammateRow(entry: entry, store: store)
                }
            }

            Divider().padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)
            collapsible(.stale, title: "Stale", hint: "no activity in 60d")
            collapsible(.notAPing, title: "Not a ping", hint: "own team, bumps")
            collapsible(.snoozed, title: "Snoozed", hint: nil)
            collapsible(.done, title: "Done", hint: nil)
        }
    }

    @ViewBuilder
    private func collapsible(_ tier: Tier, title: String, hint: String?) -> some View {
        let list = entries(tier)
        let isOpen = expanded.contains(tier) && !list.isEmpty
        HoverRow(action: {
            if expanded.contains(tier) { expanded.remove(tier) } else { expanded.insert(tier) }
        }) {
            HStack(spacing: 8) {
                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                    .font(.caption)
                    .frame(width: 10)
                Text(title)
                Spacer()
                Text(verbatim: hint.map { "\(list.count) · \($0)" } ?? "\(list.count)")
                    .font(.subheadline)
            }
            .foregroundStyle(.secondary)
        }
        .disabled(list.isEmpty)
        if isOpen {
            ForEach(list) { entry in
                TierRow(entry: entry, store: store, onUndo: tier == .done || tier == .snoozed ? { store.undo(entry) } : nil)
            }
        }
    }
}

// MARK: - Rows

/// Clickable area with a hover highlight that can hold its own buttons (unlike `HoverRow`).
private struct Hoverable<Content: View>: View {
    let action: () -> Void
    let cornerRadius: CGFloat
    let restingFill: Color
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovering = false

    var body: some View {
        content(hovering)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(restingFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(hovering ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(perform: action)
    }
}

private struct AskCard: View {
    let entry: InboxEntry
    @ObservedObject var store: ReviewStore
    @Environment(\.openWindow) private var openWindow

    private var item: InboxItem { entry.item }

    var body: some View {
        Hoverable(action: { showItem(id: item.id, url: item.url, store: store, openWindow: openWindow) }, cornerRadius: 10, restingFill: Color(nsColor: .controlBackgroundColor)) { hovering in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Chip(text: item.sources.contains(.teamReview) ? "Review request" : "Mention", color: .blue)
                    Text(verbatim: "\(item.repo) #\(item.number)")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    ZStack(alignment: .trailing) {
                        Text((entry.classification.latestAsk?.at ?? item.createdAt).shortAge)
                            .foregroundStyle(.secondary)
                            .opacity(hovering ? 0 : 1)
                        actions.opacity(hovering ? 1 : 0).allowsHitTesting(hovering)
                    }
                }
                .font(.subheadline)

                Text(item.title)
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)

                askText
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Text(meta).lineLimit(1)
                    if entry.alsoAskedOfYou {
                        Spacer(minLength: 4)
                        Chip(text: "Also asked of you", color: .purple)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .padding(12)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08))
            )
        }
        .help(item.title)
    }

    private var askText: Text {
        let label = Text("The ask: ").fontWeight(.semibold)
        if let ask = entry.summary?.ask {
            return label + Text(ask)
        }
        return label + Text(entry.fallbackText).foregroundColor(.secondary)
    }

    private var meta: String {
        var parts = [item.author]
        if item.isPR {
            let files = item.changedFiles == 1 ? "1 file" : "\(item.changedFiles) files"
            parts.append("+\(item.additions) −\(item.deletions), \(files)")
        }
        if let topic = entry.summary?.topic, !topic.isEmpty { parts.append(topic) }
        return parts.joined(separator: " · ")
    }

    private var actions: some View {
        HStack(spacing: 6) {
            Button("Done") { store.markDone(entry) }
            Menu("Snooze") {
                Button("1 day") { store.snooze(entry, for: 86_400) }
                Button("1 week") { store.snooze(entry, for: 7 * 86_400) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .controlSize(.small)
    }
}

private struct Chip: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.12)))
            .lineLimit(1)
            .fixedSize()
    }
}

private struct TeammateRow: View {
    let entry: InboxEntry
    @ObservedObject var store: ReviewStore
    @Environment(\.openWindow) private var openWindow

    private var item: InboxItem { entry.item }

    var body: some View {
        HoverRow(action: { showItem(id: item.id, url: item.url, store: store, openWindow: openWindow) }) {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color.blue.opacity(0.15))
                    .frame(width: 22, height: 22)
                    .overlay(
                        Text(initials)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.blue)
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).lineLimit(1).truncationMode(.tail)
                    Text(verbatim: "\(item.repo) #\(item.number) · \(reply)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .help(item.title)
    }

    private var login: String { entry.classification.teammateLogin ?? "" }

    private var initials: String { String(login.prefix(2)).uppercased() }

    private var reply: String {
        guard let at = entry.classification.teammateReplyAt else { return login }
        let reviewed = item.reviews.contains { $0.author == login && $0.submittedAt == at }
        let age = at.shortAge
        return "\(login) \(reviewed ? "reviewed" : "replied") \(age == "now" ? "just now" : "\(age) ago")"
    }
}

/// Row inside an expanded Stale / Not a ping / Snoozed / Done group.
private struct TierRow: View {
    let entry: InboxEntry
    @ObservedObject var store: ReviewStore
    @Environment(\.openWindow) private var openWindow
    let onUndo: (() -> Void)?

    var body: some View {
        Hoverable(
            action: { showItem(id: entry.id, url: entry.item.url, store: store, openWindow: openWindow) },
            cornerRadius: 6, restingFill: .clear) { _ in
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.item.title).lineLimit(1).truncationMode(.tail)
                    Text(verbatim: "\(entry.item.repo) #\(entry.item.number) · \(entry.classification.reason)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let onUndo {
                    Spacer(minLength: 4)
                    Button("Undo", action: onUndo).controlSize(.small)
                }
            }
            .padding(.leading, 18) // line up with the group title, past the chevron
            .padding(.trailing, 10)
            .padding(.vertical, 5)
        }
        .help(entry.item.title)
        .padding(.horizontal, 6)
    }
}

/// Full-width row with a rounded hover highlight, Tailscale-menu style.
struct HoverRow<Content: View>: View {
    private let action: () -> Void
    private let content: Content
    @State private var hovering = false

    init(action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.action = action
        self.content = content()
    }

    var body: some View {
        Button(action: action) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, 6)
    }
}

// MARK: - Window sizing

/// Placed in the panel's background: reports the panel's size and resizes the
/// hosting MenuBarExtra window to match, keeping its top edge under the menu bar.
/// Also reports the visible height of the window's screen so the panel can cap itself.
private struct PanelWindowSizer: View {
    @Binding var screenHeight: CGFloat

    var body: some View {
        GeometryReader { geo in
            WindowResizer(size: geo.size, screenHeight: $screenHeight)
        }
    }
}

private struct WindowResizer: NSViewRepresentable {
    let size: CGSize
    @Binding var screenHeight: CGFloat

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let target = size
        let reportScreen = $screenHeight
        // Defer until the view is in its window and the current layout pass is done.
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame.height,
                abs(visible - reportScreen.wrappedValue) > 0.5
            {
                reportScreen.wrappedValue = visible
            }
            guard target.height > 0 else { return }
            let current = window.contentRect(forFrameRect: window.frame)
            guard abs(current.height - target.height) > 0.5 || abs(current.width - target.width) > 0.5 else { return }
            var frame = window.frameRect(forContentRect: NSRect(origin: current.origin, size: target))
            frame.origin.y = window.frame.maxY - frame.height // keep the top edge fixed
            window.setFrame(frame, display: true, animate: false)
        }
    }
}

// MARK: - Measuring

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Header and footer heights add up.
private struct ChromeHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}

private extension View {
    func measured<K: PreferenceKey>(_ key: K.Type) -> some View where K.Value == CGFloat {
        background(GeometryReader { Color.clear.preference(key: key, value: $0.size.height) })
    }
}

@MainActor
func openURL(_ url: URL) {
    NSWorkspace.shared.open(url)
}
