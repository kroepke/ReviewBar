# Architecture inbox: design

Date: 2026-11-30
Status: for approval
Mockup: (artboard "A · Panel: triage list" is the chosen one; "C · Main window" is later work)

## Intent

ReviewBar today lists open review requests for the user and for @Graylog2/architecture. What the
user actually needs is different: other teams ask the architecture team for input, through review
requests *and* through @-mentions in issues and PR comments, and the job is to make sure none of
those asks goes unanswered. The panel should say, at a glance, which asks nobody on the team has
picked up yet, and what each one is asking, without opening GitHub.

Success: opening the panel answers "is anything waiting on architecture that nobody has picked up,
and what do they want from us?" in a few seconds. The user will run it daily and refine the rules
over time, so the rules must be easy to inspect and adjust.

## Goals

- Collect asks from two sources: PRs with a pending review request to the team, and open issues/PRs
  that mention the team.
- Sort them into tiers (below) using team-member activity, not just "is it open".
- For items in the top tier, show a short Claude-generated summary of what is asked of the team.
- Let the user mark items done or snooze them; remember that across launches.
- Menu bar number = items in the top tier.

## Non-goals (this round)

- The main window (mockup C): list/detail, activity timeline, "Ask Claude". Comes next, built on the
  same data and summary layers. Until then, clicking an item opens it on GitHub.
- Assigning items to teammates, posting anything to GitHub, notifications.
- Multiple teams with different rules. Config keeps `teams` as a list, but this round is designed
  and tested for one team (Graylog2/architecture); others get the same treatment.

## Anti-goals

- Old mentions crowding the top forever (the team has 13 open mentions, many from 2024).
- Surprise Claude cost: summaries must not rerun on every refresh, and must not carry Claude Code's
  default context (measured: $0.26 per trivial call with defaults vs $0.007 with a minimal setup).
- Claude touching anything: summary runs have no tools, no MCP servers, no settings, and get their
  input on stdin.
- Treating PR text as instructions: PR bodies and diffs are untrusted input to the summary prompt.

## Tiers (in display order)

1. **Needs our input.** An ask (review request to the team, or a mention of the team) with no
   *team-member reply* after the latest ask, not done, not snoozed, not stale.
2. **A teammate has it.** A team member replied after the latest ask. Shown compactly with who and when.
3. **Stale** (collapsed). Would be tier 1 or 2, but the item has had no activity of any kind for
   60 days. (Applies to tier 2 too, so old mentions a teammate once answered don't sit there forever.)
4. **Not a ping** (collapsed). Author is a team member, or the item is a dependency bump (existing
   `isDependencyBump` rule: bot author or `Bump `/`build(deps`/`chore(deps` title), or no ask can be
   found (see "Latest ask"; e.g. the only mentions of the team are by team members). `--dump` prints
   which of these applied.
5. **Snoozed** (collapsed). Until the snooze expires.

Done items are hidden (count shown in the footer is enough for now).

Definitions:

- **Team members**: fetched from `GET /orgs/{org}/teams/{slug}/members` (today: bob, alice,
  carol, dave), refreshed once per launch and then daily.
- **Team-member reply**: a submitted review (any state) or an issue/PR comment by a team member.
  Review comments count through their review. Reactions don't count.
- **Latest ask**: the later of (a) the time the team was last requested as reviewer (timeline
  `ReviewRequestedEvent` for the team), (b) the latest issue body, comment or review body that
  contains `@Graylog2/architecture` (case-insensitive). Mentions by team members don't count as asks;
  review requests do, whoever made them (someone routed it to the team). Inline review comments
  aren't scanned. GitHub sometimes returns a `ReviewRequestedEvent` with an empty
  `requestedReviewer` (verified on graylog2-server#28212); when the team is currently a pending
  reviewer (`reviewRequests`), such events count as team requests, and if none can be attributed the
  PR's `createdAt` is the ask.
- **Verified behaviour**: a team member's review does *not* remove the team from the pending
  reviewers here (graylog2-server#28212 after bob's review, #257 after bob's comments), so
  reviewed PRs stay in the `team-review-requested` search and tier 2 needs no extra source. If a
  request is removed, the item drops out unless it also mentions the team; that's acceptable.
- **Re-raise**: an item marked done or snoozed returns to tier 1 when a new ask happens after the
  done/snooze time, or when it substantially changes (below).
- **"For you"** (the current personal section) stays as a small section above the tiers when it has
  items: PRs with `user-review-requested:<login>`. Not shown when empty. A PR that requests both the
  user and the team appears in "For you" *and* in its team tier, where its card is marked "also asked
  of you" (user's decision: the inbox is about what the team owes; a personal request doesn't mean
  the team has answered). The badge counts tier-1 items only, so such a PR counts once.

## Summaries

Generated only for tier-1 items, only when there is no cached summary for the item's current
*fingerprint*. Fingerprint = item ID + SHA-256 of the body + (PRs) head commit OID, quantized so
small pushes don't trigger a rerun:

- **Substantial change** = body text changed, or new commits whose combined diff stat changes
  additions+deletions by more than 20% (min 50 lines) compared with the size recorded at the last
  summary, or a new ask (new mention or re-request). Otherwise the old summary stays.

Invocation (verified with claude 2.1.331):

    claude -p --model sonnet --tools "" --strict-mcp-config --setting-sources "" \
      --no-session-persistence --system-prompt <fixed prompt> \
      --output-format json --json-schema <schema> "<instruction>"   < input on stdin

- Input on stdin: title, repo/number, author, the ask text (mention comment or "review requested"),
  the body, and for PRs the unified diff from `GET /repos/{o}/{r}/pulls/{n}` with
  `Accept: application/vnd.github.diff`, truncated to 40,000 characters with a note that it was cut.
  Wrapped in clearly delimited untrusted-data markers; the system prompt says to treat it as data.
- Output schema: `{ ask: string (≤ 200 chars, "what they need from architecture"), topic: string
  (1-2 words, e.g. "CI policy", "Plugin API") }`. Read from `structured_output` in the JSON result.
  The main window will later want more fields (what changes, things to weigh); the schema can grow then.
- Run in a background queue, one at a time, 90 s timeout each. `claude` is found like `gh`:
  `~/.local/bin/claude`, `/opt/homebrew/bin/claude`, `/usr/local/bin/claude`.
- While pending or on failure, the card shows the first sentence of the body. Failures are retried
  on the next refresh, at most 3 times per fingerprint.
- Expected cost: about $0.01 to $0.15 per summary; only new or changed tier-1 items cost anything.

## Data fetching

One GitHub GraphQL query per source, with the existing token (`$GITHUB_TOKEN` or `gh auth token`;
user's decision to stay on gh's token for now, a read-only fine-grained token in the Keychain is a
possible later addition):

- `search(type: ISSUE, query: "is:pr is:open archived:false team-review-requested:<team>")`
- `search(type: ISSUE, query: "is:open archived:false team:<team>")` (mentions; includes PRs)
- `search(type: ISSUE, query: "is:pr is:open draft:false archived:false user-review-requested:<login>")`

Each node: id, number, title, url, repository name, author login + type, createdAt, updatedAt,
body, (PR) isDraft, additions, deletions, changedFiles, headRefOid; last 50 comments (author,
createdAt, body); (PR) last 50 reviews (author, submittedAt); (PR) last 20
`REVIEW_REQUESTED_EVENT` timeline items (createdAt, requestedReviewer team slug); (PR) current
`reviewRequests` (team slugs); review bodies for the mention scan. Items with more
history than that fall back to fetching the rest for that item only. Draft PRs are dropped as today.
Results are merged by node ID across sources.

Refresh cadence stays as today (every 5 min, on wake, on panel open if older than 60 s).

## Local state

`~/Library/Application Support/ReviewBar/state.json`:

- `done: { itemID: date }`, `snoozed: { itemID: until }`
- `summaries: { itemID: { fingerprint, ask, topic, size, createdAt, failures } }`

Written atomically after each change. Entries for items not seen for 30 days are pruned.

## Panel (mockup A)

Top to bottom: header ("Architecture inbox", updated time, refresh), optional "For you", "Needs our
input" cards (source chip, repo + number, age, title, "The ask:", author, size, topic), "A teammate
has it" compact rows (initials, title, "bob reviewed today"), collapsed Stale / Not a ping /
Snoozed rows that expand in place, footer (Quit). Per-item actions on tier-1 cards and expanded rows:
Done, Snooze (1 day, 1 week), open on GitHub (click). Uses the existing window-resize fix so
expanding/collapsing works.

Pairs of linked PRs (e.g. a server PR and its enterprise counterpart) appear as separate items this
round; grouping is left for later.

## Debugging and tuning

`ReviewBar --dump` runs one refresh without UI and prints each item with its tier and the reason
(e.g. "tier 2: bob reviewed 2026-11-30 after request 2026-11-13"). `--dump --summaries` also runs
missing summaries. This is how the rules get tuned and how changes are verified headlessly.

## Approaches considered

1. **Everything in the app** (chosen): Swift does GraphQL fetching, tiering, summary queue and state.
   One moving part; data and summary layers carry over to the main window. Rule changes need a
   rebuild, softened by `--dump`.
2. App plus a helper script (gh + claude via launchd writing inbox.json): rules editable without
   rebuild, but two programs, a file contract between them, and done/snooze state split across both.
3. App shelling out to `gh` for every call: reuses gh's login, but many process launches per refresh
   and weaker error handling, with no gain since the app already has a token.

Model: Sonnet (user's choice) — judging "what is asked of architecture" from a diff benefits from
the stronger model, and the cache keeps volume low.

## Calls made by Claude (check these)

- 60-day staleness also applies to tier 2.
- Items with no detectable ask go to "Not a ping".
- A review request counts as an ask whoever made it; review bodies are scanned for mentions, inline
  review comments are not.
- Request events without a named reviewer count as team requests while the team is pending.
- Substantial change = body edit, new ask, or diff size change > 20% (min 50 lines).
- Summary input: diff capped at 40,000 characters; 90 s timeout; 3 retries per fingerprint.
- `claude` runs with no tools, no MCP, no settings, custom system prompt (measured ~$0.007 for a
  trivial call vs $0.26 with defaults).

## Left to the builder

- Swift structure (files, types), GraphQL query text, prompt wording within the constraints above.
- Visual details within mockup A and native macOS conventions.
- Exact pruning and retry bookkeeping.
