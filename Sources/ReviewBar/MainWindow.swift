import AppKit
import SwiftUI
import ReviewBarCore

/// The "ReviewBar" window: sidebar (per-team tiers, "For you"), item list, detail.
struct MainWindow: View {
    @ObservedObject var store: ReviewStore

    var body: some View {
        NavigationSplitView {
            Sidebar(store: store)
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
        } content: {
            ItemList(store: store)
                .navigationSplitViewColumnWidth(min: 260, ideal: 340, max: 460)
        } detail: {
            if let detail = selectedDetail {
                DetailView(detail: detail, store: store)
                    .id(detail.id)
            } else {
                Text("Select an item")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("ReviewBar")
        .frame(minWidth: 820, minHeight: 480)
        .background(WindowCloseObserver(onClose: { NSApp.setActivationPolicy(.accessory) }))
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }

    /// The selected item from the current list, or from anywhere (so it stays shown after Done/Snooze moves it).
    private var selectedDetail: DetailItem? {
        guard let id = store.selectedID else { return nil }
        if let found = store.entries(for: store.sidebarSelection).first(where: { $0.id == id }) {
            return found
        }
        for selection in allSidebarItems(store) {
            if let found = store.entries(for: selection).first(where: { $0.id == id }) { return found }
        }
        return nil
    }
}

/// Every sidebar row in display order.
@MainActor
private func allSidebarItems(_ store: ReviewStore) -> [SidebarItem] {
    let teams = store.snapshot?.teams ?? []
    return teams.flatMap { team in sidebarTiers.map { SidebarItem.tier(team: team.id, $0.tier) } } + [.forYou]
}

private let sidebarTiers: [(tier: Tier, title: String, color: Color)] = [
    (.needsInput, "Needs our input", .orange),
    (.teammateHasIt, "A teammate has it", .blue),
    (.stale, "Stale", .gray),
    (.snoozed, "Snoozed", .gray),
    (.done, "Done", .gray),
    (.notAPing, "Not a ping", .gray),
]

func sidebarTitle(_ item: SidebarItem) -> String {
    switch item {
    case .forYou: return "For you"
    case .tier(_, let tier): return sidebarTiers.first { $0.tier == tier }?.title ?? ""
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @ObservedObject var store: ReviewStore

    var body: some View {
        List(selection: selection) {
            ForEach(store.snapshot?.teams ?? []) { team in
                Section {
                    ForEach(sidebarTiers, id: \.tier) { row in
                        SidebarRow(
                            title: row.title, color: row.color,
                            count: team.entries[row.tier]?.count ?? 0)
                            .tag(SidebarItem.tier(team: team.id, row.tier))
                    }
                } header: {
                    Text(verbatim: team.team.handle)
                }
            }
            if let forYou = store.snapshot?.forYou, !forYou.isEmpty {
                Section("You") {
                    SidebarRow(title: "For you", color: .purple, count: forYou.count)
                        .tag(SidebarItem.forYou)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            Text(statusText)
                .font(.caption)
                .foregroundStyle(store.errorMessage == nil ? Color.secondary : Color.red)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await store.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(store.isLoading)
                .help("Refresh now")
            }
        }
    }

    private var selection: Binding<SidebarItem?> {
        Binding(
            get: { store.sidebarSelection },
            set: { if let value = $0 { store.sidebarSelection = value } })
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

private struct SidebarRow: View {
    let title: String
    let color: Color
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title)
            Spacer()
            Text(verbatim: "\(count)")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

// MARK: - List

private struct ItemList: View {
    @ObservedObject var store: ReviewStore

    var body: some View {
        let items = store.entries(for: store.sidebarSelection)
        List(selection: $store.selectedID) {
            ForEach(items) { d in
                ItemRow(detail: d, summary: store.summary(for: d.id))
            }
        }
        .listStyle(.inset)
        .overlay {
            if items.isEmpty {
                Text("Nothing here").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(sidebarTitle(store.sidebarSelection))
        .onChange(of: store.sidebarSelection) { _ in
            let ids = store.entries(for: store.sidebarSelection).map(\.id)
            if let selected = store.selectedID, ids.contains(selected) { return }
            store.selectedID = ids.first
        }
    }
}

private struct ItemRow: View {
    let detail: DetailItem
    let summary: CachedSummary?

    private var item: InboxItem { detail.item }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                SourceChip(item: item)
                Text(verbatim: "\(item.repo) #\(item.number)").lineLimit(1)
                Spacer(minLength: 4)
                Text(askDate(detail).shortAge)
                    .help(askDate(detail).formatted(date: .abbreviated, time: .shortened))
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Text(item.title)
                .fontWeight(.semibold)
                .lineLimit(2)

            Text(summary?.ask ?? firstSentence(of: item.body))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
        .help(item.title)
    }
}

/// When the item's latest ask happened (team entries), else when it was opened.
func askDate(_ d: DetailItem) -> Date {
    d.entry?.classification.latestAsk?.at ?? d.item.createdAt
}

struct SourceChip: View {
    let item: InboxItem

    var body: some View {
        // "For you" items are personal review requests.
        let text = item.sources.isDisjoint(with: [.teamReview, .personal]) ? "Mention" : "Review request"
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.blue)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.blue.opacity(0.12)))
            .lineLimit(1)
            .fixedSize()
    }
}

// MARK: - Opening

/// Panel click: opens the window on `id`; with ⌥ held, opens `url` on GitHub instead.
@MainActor
func showItem(id: String, url: URL, store: ReviewStore, openWindow: OpenWindowAction) {
    if NSEvent.modifierFlags.contains(.option) {
        openURL(url)
        return
    }
    showMainWindow(on: id, store: store, openWindow: openWindow)
}

@MainActor
func showMainWindow(on id: String?, store: ReviewStore, openWindow: OpenWindowAction) {
    store.open(id)
    openWindow(id: "main")
    NSApp.activate(ignoringOtherApps: true)
}

/// Calls `onClose` when the hosting window closes; `onDisappear` alone isn't guaranteed to fire.
private struct WindowCloseObserver: NSViewRepresentable {
    let onClose: () -> Void

    func makeNSView(context: Context) -> NSView { ObservingView(onClose: onClose) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class ObservingView: NSView {
        let onClose: () -> Void
        private var observer: NSObjectProtocol?

        init(onClose: @escaping () -> Void) {
            self.onClose = onClose
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            let onClose = onClose
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { _ in onClose() }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
