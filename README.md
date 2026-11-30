# ReviewBar

Menu bar inbox for asks to your GitHub teams (review requests and @-mentions), sorted by whether the team still owes an answer.

## Build & run

Needs macOS 13+, Xcode or the Command Line Tools (`xcode-select --install`), and `gh auth login` done once.
With the macOS 27 SDK, SwiftUI's `@State` is a macro whose plugin ships only with Xcode; `make-app.sh`
uses Xcode if installed, otherwise builds against the CLT's macOS 26 SDK. (`swift run` needs the same:
`SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk swift run` without Xcode.)

    ./make-app.sh
    cp -R build/ReviewBar.app ~/Applications/
    open ~/Applications/ReviewBar.app

For development: `swift run` (Ctrl-C to stop).

Start at login: System Settings → General → Login Items → `+` → ReviewBar.

On first launch ReviewBar opens its Settings on the Teams page: tick the GitHub teams to watch
(your teams are listed, grouped by organization). Until then the panel shows "Pick teams to watch…"
and only "For you" is filled. There is no built-in default team.

## What it shows

An inbox of asks to each watched team (PRs and issues that request the team's review or @-mention
it), refreshed every 5 min (configurable), on wake and when the panel opens. Each item is in one tier:

- **Needs our input**: the latest ask has no team-member reply yet. The menu bar badge counts these.
- **A teammate has it**: a team member commented or reviewed after the latest ask.
- **Stale**: no activity for 60 days; applies to both tiers above.
- **Not a ping**: author is a team member, dependency bump, or no ask found.
- **Snoozed**: hidden until the chosen time.
- **Done**: marked done by you.

"For you" is a separate small section above the tiers with PRs that request your own review. If
such a PR also asks the team, it shows in both places and the team card is marked "also asked of you".
A done or snoozed item comes back when there is a new ask or a substantial change (body edited, or
diff size changed by more than 20% with a minimum of 50 lines).

## Main window

Click an item in the panel, or use "Open ReviewBar…" (⌘O, which opens the oldest item that needs
input), to open the main window. ⌥-click an item to open it on GitHub instead. A Dock icon shows
while the window is open and goes away when it closes.

The sidebar lists each team's tiers with counts, plus a "For you" row when you have PRs requesting your review. The middle column lists the items of
the selected tier; the detail on the right shows:

- the title, repository, author and age of the ask, with Open on GitHub, Done / Undo and Snooze (1 day, 1 week)
- the Sonnet summary (Regenerate to redo it), or the first sentence of the description if there is none
- an activity list of comments, reviews and review requests
- Ask Claude

### Ask Claude

Ask questions about the selected item. Answers stream in, with the lookups Claude made shown above
them, and Stop ends a running answer (the partial answer is kept). Quitting the app while Claude is
answering stops it, and the unfinished answer is not saved.

It runs `claude -p` with the first-turn context (item text, comments, reviews and the PR diff,
truncated to 150,000 characters, all marked as untrusted data). The only tool is Bash, limited to
ReviewBar's own read-only lookups, called by the binary's absolute path:

- `--gh-pr <owner>/<repo> <number>`: PR title, state, author, refs, head SHA, size, body and changed files
- `--gh-pr-diff <owner>/<repo> <number>`: the PR diff
- `--gh-issue <owner>/<repo> <number>`: issue (or PR conversation) with up to 50 comments
- `--gh-search-issues "<query>"`, `--gh-search-code "<query>"`: up to 20 search results
- `--gh-read <owner>/<repo> <path> [<ref>]`: a file or directory listing at a ref

They only make GET requests to api.github.com, validate every argument strictly and cap output at
200 KB; `gh` itself is not allowed, so the model can't pick another host or open a browser. Nothing is
written to GitHub. Claude runs without MCP servers or settings, in an empty working directory, with
no GitHub token or `GH_*` variables in its environment and only `/usr/bin:/bin` on `PATH`; the
lookups get their token the same way the app does (below). Links in answers are shown as plain text.

Each item has one conversation, saved after every turn as JSON in
`~/Library/Application Support/ReviewBar/conversations/`. Follow-up questions resume the same
Claude session. If the item changes substantially (the rule above) the next question starts a new
session, and the earlier turns stay visible above a "PR changed since this conversation" divider.
A session Claude no longer knows is reported as expired and the next question starts a new one.
Conversations of items not seen for 30 days are deleted along with their state entries.

## Summaries

"Needs our input" items get a short summary of what is asked of the team, from `claude -p` with Sonnet.
They run one at a time, only for new or substantially changed items, at about $0.01-0.15 each. `claude`
must be installed (`~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`) and logged in; otherwise,
or on failure (up to 3 tries per item version), the card shows the first sentence of the description.

It runs without tools, MCP servers or settings, in an empty working directory, with a 90 s timeout:

    claude -p --model sonnet --tools "" --strict-mcp-config --setting-sources "" \
      --no-session-persistence --system-prompt <fixed prompt> \
      --output-format json --json-schema <schema> "<instruction>"   < item text and PR diff on stdin

The GitHub text goes in as marked untrusted data.

## State

Done and snoozed marks, cached summaries and last-seen times live in
`~/Library/Application Support/ReviewBar/state.json`. Entries not seen for 30 days are dropped.

## Command line

    swift run ReviewBar --dump                 # print the tiers, no UI
    swift run ReviewBar --dump --summaries     # also generate missing summaries (calls claude)

    swift run ReviewBar --gh-read <owner>/<repo> <path> [<ref>]
                                               # print a file or directory listing (output capped at 200 KB)
    swift run ReviewBar --gh-pr <owner>/<repo> <number>        # PR details and changed files
    swift run ReviewBar --gh-pr-diff <owner>/<repo> <number>   # PR diff
    swift run ReviewBar --gh-issue <owner>/<repo> <number>     # issue with comments
    swift run ReviewBar --gh-search-issues "<query>"           # issue/PR search, up to 20 results
    swift run ReviewBar --gh-search-code "<query>"             # code search, up to 20 results
    swift run ReviewBar --ask <owner>/<repo>#<number> "<question>" [--resume]
                                               # ask Claude about an inbox item, answer printed to stdout

The `--gh-*` commands are the read-only lookups Ask Claude uses (exit 2 on invalid arguments, 1 on
GitHub errors); for `--gh-read`, `<path>` may be `.` for the repo root and `<ref>` defaults to the
default branch. A search query is 1-256 characters without control characters. `--ask` needs the
item to be in the current inbox; it saves to the same conversation file as the window. Without
`--resume` it starts a new session, and the window then shows the earlier turns under the
"PR changed since this conversation" divider. Don't ask about the same item from the app and the
command line at the same time: each saves its own copy and the last save wins. `--dump` reads and
updates `state.json`; `--ask` reads `state.json` and updates the item's conversation file. A
conversation file that can't be read is moved aside to `<name>.json.bak`.

Both `--dump` forms read and update `state.json`. The running app and `--dump` each keep their own copy of it in memory, so quit the app before running `--dump --summaries` (otherwise the app's next save drops the new summaries). Tests: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`

## Settings and config

Settings (⌘, — also "Settings…" in the panel and the main window's toolbar):

- **Teams**: your GitHub teams, grouped by organization and searchable. Ticking saves right away and
  refreshes the inbox. A watched team you're no longer in stays listed as "not a member" until you
  untick it. If the list can't load, the page says why (`gh auth login`, or
  `gh auth refresh -s read:org` for the missing scope).
- **General**: refresh interval, Ask Claude model and effort, and the status of your GitHub login and
  the Claude Code CLI (re-checked live, so installing `claude` doesn't need a restart).

Changes apply immediately. Dock icon while Settings is open.

Settings are stored in `~/.config/reviewbar/config.json`, which you can also edit by hand (read at
launch):

    { "teams": ["Graylog2/architecture"], "refreshMinutes": 5,
      "askModel": "opus", "askEffort": "high", "askMaxBudgetUSD": 2 }

- `teams`: no default. A missing key means "not chosen yet" (first run); `[]` means no teams.
- `refreshMinutes` (default 5, minimum 1), `askModel` (default `opus`) and `askEffort` (default
  `high`, passed to `claude --model` / `--effort`) are what Settings edits. Values outside Settings'
  menus are kept and shown as "custom".
- `askMaxBudgetUSD` (default: none) is hand-edit only; passed as `--max-budget-usd` when above 0.
- Saving from Settings keeps keys it doesn't manage. A file that isn't valid JSON, or has a key of the
  wrong type, is never overwritten: the panel and Settings show the error until you fix or delete it,
  and `--dump` / `--ask` refuse to run. `--dump` prints `== No teams configured` when no team is set.

## Auth

`$GITHUB_TOKEN` if set, else `gh auth token` (looked up in /opt/homebrew/bin, /usr/local/bin, /usr/bin
because GUI apps don't get your shell PATH). The token needs `repo` and `read:org` scopes
(gh's default login has both).

## Files

`Sources/ReviewBarCore` (logic, tested in `Tests/ReviewBarCoreTests`):

- `GitHubAPI.swift`, `GraphQLQueries.swift`: token lookup, GraphQL queries and parsing, PR diff
- `Refresher.swift`: fetches personal and team items, resolves team members
- `InboxItem.swift`: item, comment, review and request-event models
- `Tiering.swift`: latest ask and tier classification
- `Baseline.swift`: done/snooze marks and the substantial-change rule
- `Inbox.swift`: builds the snapshot (tiers, badge) and the summary jobs
- `Summarizer.swift`, `SummaryQueue.swift`: `claude -p` invocation and the one-at-a-time queue
- `UserState.swift`: `state.json` persistence
- `Text.swift`: mention matching, first sentence
- `Dump.swift`: `--dump` output
- `Config.swift`: config file reading/writing (`ConfigStore`) and links
- `UserTeams.swift`: your GitHub teams and the Teams settings rows
- `Command.swift`, `GitHubRead.swift`, `GitHubLookup.swift`: command line parsing, `--gh-read` and the other read-only `--gh-*` lookups
- `AskProtocol.swift`, `AskSession.swift`, `Conversation.swift`, `StreamingProcess.swift`: Ask Claude arguments, stream parsing, session, saved conversations
- `Activity.swift`: the detail's activity list

`Sources/ReviewBar` (app):

- `Entry.swift`: entry point and the command-line modes
- `ReviewBarApp.swift`: MenuBarExtra (.window style), menu bar label
- `ReviewStore.swift`: app state, refresh timer, done/snooze actions
- `ReviewPanel.swift`: the panel UI
- `MainWindow.swift`, `DetailView.swift`, `AskView.swift`: the main window
- `SettingsView.swift`: the Settings window (Teams, General)
- `WindowPresence.swift`: Dock icon while a window is open, opening Settings from code
