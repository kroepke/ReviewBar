import SwiftUI
import ReviewBarCore

/// Ask Claude: the item's conversation (streamed while a turn runs) and the question field.
struct AskView: View {
    let detail: DetailItem
    @ObservedObject var store: ReviewStore
    @State private var question = ""

    var body: some View {
        let conversation = store.conversation(for: detail.id)
        let running = store.isAsking(detail.id)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Ask Claude")
                    .textCase(.uppercase)
                    .font(.caption.weight(.semibold))
                    .tracking(0.4)
                    .foregroundStyle(.secondary)
                Text(verbatim: "\(store.config.askModel), \(store.config.askEffort)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            if let conversation {
                if !conversation.previousTurns.isEmpty {
                    ForEach(conversation.previousTurns) { TurnView(turn: $0) }
                        .opacity(0.7)
                    HStack(spacing: 8) {
                        VStack { Divider() }
                        Text("PR changed since this conversation")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        VStack { Divider() }
                    }
                }
                ForEach(conversation.turns) { turn in
                    TurnView(turn: turn, onStop: { store.stopAsk(detail.id) })
                }
            }
            if running, conversation?.turns.last?.status != .running {
                // Fetching the diff before the turn starts.
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Starting…").font(.caption).foregroundStyle(.secondary)
                    Button("Stop") { store.stopAsk(detail.id) }.controlSize(.small)
                }
            }

            input(running: running)
        }
    }

    @ViewBuilder
    private func input(running: Bool) -> some View {
        if !store.canAsk {
            Text("Claude Code CLI not found (looked in ~/.local/bin, /opt/homebrew/bin, /usr/local/bin)")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Ask about this item…", text: $question)
                    .textFieldStyle(.roundedBorder)
                    .disabled(running || detail.handle.isEmpty)
                    .onSubmit(send)
                if detail.handle.isEmpty {
                    Text("Waiting for GitHub login…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func send() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !detail.handle.isEmpty, !store.isAsking(detail.id) else { return }
        store.ask(text, about: detail)
        question = ""
    }
}

private struct TurnView: View {
    let turn: Turn
    var onStop: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(turn.question)
                .fontWeight(.semibold)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if !turn.answer.isEmpty {
                answer
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !turn.lookups.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(turn.lookups.enumerated()), id: \.offset) { _, lookup in
                        Text(verbatim: "→ \(lookup)")
                    }
                }
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            }

            footer
        }
        .padding(.vertical, 4)
    }

    /// Inline Markdown with links made inert (URL shown as plain text): answers may echo planted links.
    private var answer: Text {
        Text(answerMarkdown(turn.answer))
    }

    @ViewBuilder
    private var footer: some View {
        switch turn.status {
        case .running:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(verbatim: turn.lookups.last.map { "→ \($0)" } ?? "Thinking…")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let onStop {
                    Button("Stop", action: onStop).controlSize(.small)
                }
            }
        case .done:
            note(doneText)
        case .stopped:
            note("stopped")
        case .failed:
            Text(verbatim: "failed: \(turn.error ?? "unknown error")")
                .font(.caption)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
        if turn.status != .failed, turn.status != .running, let error = turn.error {
            Text(verbatim: error)
                .font(.caption)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }
    }

    /// "done in 42 s · 3 lookups"
    private var doneText: String {
        let seconds = Int((turn.duration ?? 0).rounded())
        let n = turn.lookups.count
        return "done in \(seconds) s · \(n) \(n == 1 ? "lookup" : "lookups")"
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(turn.startedAt.formatted(date: .abbreviated, time: .shortened))
    }
}
