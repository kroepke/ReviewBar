import AppKit
import SwiftUI
import ReviewBarCore

/// Detail column: header with actions, summary card, activity, Ask Claude.
struct DetailView: View {
    let detail: DetailItem
    @ObservedObject var store: ReviewStore

    private var item: InboxItem { detail.item }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                actions
                SummaryCard(
                    detail: detail, summary: store.summary(for: detail.id),
                    isSummarizing: store.summarizing.contains(detail.id),
                    onRegenerate: { store.regenerateSummary(detail) })
                ActivityList(detail: detail)
                AskView(detail: detail, store: store)
                    .id(detail.id) // fresh draft per item
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Re-runs when the item changes and once the login is known ("For you" summaries need it).
        .task(id: "\(detail.id)|\(store.login ?? "")") { store.ensureSummary(detail) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SourceChip(item: item)
                Text(verbatim: "\(item.owner)/\(item.repo) #\(item.number)")
                Text(verbatim: "·")
                Text(verbatim: item.author)
                Text(verbatim: "·")
                Text(verbatim: "asked \(ageText(askDate(detail)))")
                    .help(askDate(detail).formatted(date: .abbreviated, time: .shortened))
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            Text(item.title)
                .font(.title2.weight(.bold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 8) {
            Button("Open on GitHub") { openURL(item.url) }
                .buttonStyle(.borderedProminent)
            if let entry = detail.entry {
                let tier = entry.classification.tier
                if tier == .done || tier == .snoozed {
                    Button("Undo") { store.undo(entry) }
                } else {
                    Button("Done") { store.markDone(entry) }
                    Menu("Snooze") {
                        Button("1 day") { store.snooze(entry, for: 86_400) }
                        Button("1 week") { store.snooze(entry, for: 7 * 86_400) }
                    }
                    .fixedSize()
                }
                if tier != .needsInput {
                    Text(entry.classification.reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .controlSize(.large)
    }
}

/// "3d ago", "just now"
private func ageText(_ date: Date) -> String {
    let age = date.shortAge
    return age == "now" ? "just now" : "\(age) ago"
}

// MARK: - Summary

private struct SummaryCard: View {
    let detail: DetailItem
    let summary: CachedSummary?
    let isSummarizing: Bool
    let onRegenerate: () -> Void

    private var item: InboxItem { detail.item }
    /// A summary that succeeded (failed attempts are cached with `ask == nil`).
    private var good: CachedSummary? { summary?.ask == nil ? nil : summary }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("SUMMARY")
                    .font(.caption.weight(.semibold))
                    .tracking(0.4)
                    .foregroundStyle(.secondary)
                Spacer()
                status
                Button(action: onRegenerate) {
                    Label("Regenerate", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(isSummarizing)
                .help("Ask Sonnet for a new summary")
            }

            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 16) {
                GridRow {
                    part("What they need from us", good?.ask, fallback: fallbackAsk)
                    part("What changes", good?.whatChanges, fallback: nil)
                }
                GridRow {
                    part("Things to weigh", weigh, fallback: nil)
                    part("Size", size, fallback: nil)
                }
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        )
    }

    @ViewBuilder
    private var status: some View {
        if isSummarizing {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Summarizing…")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if let good {
            Text("Sonnet · \(ageText(good.createdAt))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(good.createdAt.formatted(date: .abbreviated, time: .shortened))
        } else if let summary, summary.failures > 0 {
            Text("Couldn't summarize")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var fallbackAsk: String { detail.entry?.fallbackText ?? firstSentence(of: item.body) }

    private var weigh: String? {
        guard let good else { return nil }
        guard let toWeigh = good.toWeigh else { return nil }
        return toWeigh.isEmpty ? "Nothing in particular" : toWeigh
    }

    private var size: String {
        var parts: [String] = []
        if item.isPR {
            let files = item.changedFiles == 1 ? "1 file" : "\(item.changedFiles) files"
            parts.append("+\(item.additions) −\(item.deletions), \(files)")
        } else {
            parts.append("Issue")
        }
        if let topic = good?.topic, !topic.isEmpty { parts.append(topic) }
        return parts.joined(separator: " · ")
    }

    /// A labelled part; `nil` text shows the fallback (secondary) or a dash.
    private func part(_ title: String, _ text: String?, fallback: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.semibold)
            Group {
                if let text {
                    Text(text)
                } else {
                    Text(fallback ?? "—").foregroundStyle(.secondary)
                }
            }
            .lineSpacing(2)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: - Activity

private struct ActivityList: View {
    let detail: DetailItem

    var body: some View {
        let events = activity(
            for: detail.item, members: detail.team?.members ?? [], teamSlug: detail.team?.slug)
        VStack(alignment: .leading, spacing: 8) {
            Text("ACTIVITY")
                .font(.caption.weight(.semibold))
                .tracking(0.4)
                .foregroundStyle(.secondary)
            if events.isEmpty {
                Text("No activity").foregroundStyle(.secondary)
            }
            ForEach(events) { event in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(event.at.shortAge)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(width: 40, alignment: .leading)
                        .help(event.at.formatted(date: .abbreviated, time: .shortened))
                    (Text(verbatim: event.who)
                        .fontWeight(.semibold)
                        .foregroundColor(event.isTeamMember ? .accentColor : .primary)
                        + Text(verbatim: " \(event.text)"))
                        .lineLimit(2)
                        .help(event.isTeamMember ? "\(event.who) is on the team" : event.who)
                }
            }
        }
    }
}
