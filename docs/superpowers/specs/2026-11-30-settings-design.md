# Settings window: design

Date: 2026-11-30
Status: for approval
Builds on: `2026-11-30-architecture-inbox-design.md`, `2026-11-30-main-window-design.md` (both implemented)

## Intent

ReviewBar is now shared with colleagues. Today configuration is an optional, hand-written
`~/.config/reviewbar/config.json`, read once at launch; mistakes are silently ignored, and with no
file everyone watches the built-in team `Graylog2/architecture`. A colleague on another team sees
someone else's inbox and has to read the README and write JSON to fix it.

Success: a new user launches ReviewBar, is asked which of their GitHub teams to watch, ticks them,
and the inbox fills in, without touching a file or restarting.

## Goals

- A standard macOS Settings window (⌘,) with two pages: **Teams** and **General**.
- A first-run prompt to pick teams; **no built-in default team**.
- Teams chosen from the user's actual GitHub teams, grouped by organization, searchable.
- General: refresh interval, Ask Claude model and effort, and status of `gh` login and the `claude` CLI.
- Changes apply immediately (no restart) and are saved to the same `config.json`.

## Non-goals

- Tuning the tier rules (60-day stale, dependency-bump patterns, etc.).
- Editing `askMaxBudgetUSD` in the UI (stays a hand-edited key; preserved on save).
- Watching `config.json` for hand edits while the app runs (picked up on next launch, as today).
- Changing how GitHub auth works.

## Anti-goals

- Silently dropping or rewriting settings the UI doesn't know about.
- A first run that looks like an empty or broken app.
- Settings that only take effect after a restart without saying so.

## Constraints

- macOS 13 deployment target. `SettingsLink` / `openSettings` need macOS 14; on 13 the window is
  opened with `NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)` (macOS 13
  selector name; `showPreferencesWindow:` on 12, not needed). The app is an accessory app, so it must
  activate (and, like the main window, become `.regular` while the Settings window is open).
- `gh api user/teams --paginate` works with the existing token (`read:org`); the user has 17 teams
  across 6 orgs. The app calls the REST endpoint `GET /user/teams?per_page=100` through the existing
  `GitHubAPI` (ephemeral session), paginating via the `Link` header.
- `config.json` is also read by `--dump` and `--ask`.

## Approaches considered

1. **SwiftUI `Settings` scene + a Core `ConfigStore` writing `config.json`** (chosen): standard ⌘,
   behaviour, first-run opens just the small Settings window, nothing else changes for the CLI modes.
   Cost: the macOS 13 programmatic-open workaround.
2. Settings as a page inside the main window: simpler window handling, but no standard ⌘, and
   first-run would open the full main window.
3. Store settings in UserDefaults: native, but breaks hand editing, the CLI modes and the README.

## Design

### Config and storage (Core)

- `Config.teams` becomes `[String]?`-backed: absent key → "not configured" (first run); `[]` →
  configured with no teams (valid: only "For you"). Default team removed.
- `ConfigStore` (Core): `load() -> Config` and `save(_ config: Config) throws`.
  - Reads the JSON object, updates only the known keys it manages (`teams`, `refreshMinutes`,
    `askModel`, `askEffort`) and writes back atomically, **preserving unknown keys and
    `askMaxBudgetUSD`**. Creates `~/.config/reviewbar/` if missing.
  - **Broken file:** `load()` returns the config plus an optional `problem: String`. A file that isn't
    valid JSON, or a known key with the wrong type (e.g. `"teams": "Graylog2/architecture"`), is a
    problem: the app does **not** treat it as first run, never overwrites it (`save` throws), and
    shows "config.json couldn't be read: <reason> — fix or delete <path>" both as the single panel
    row (opening Settings) and at the top of the Settings window. Team data stays off until fixed;
    "For you" still works. The problem is re-checked whenever Settings opens.
  - Non-menu but well-typed values (e.g. `refreshMinutes: 2.5`) are not problems; they use the
    "custom: <value>" entry below.
- Valid values: `refreshMinutes` ∈ {1, 2, 5, 10, 15, 30, 60}; `askModel` ∈ {opus, sonnet, haiku};
  `askEffort` ∈ {low, medium, high, xhigh, max}. A hand-written value outside these lists is kept and
  shown as an extra menu entry "custom: <value>" rather than replaced.

### Teams page

- Loads the user's teams via `GitHubAPI.userTeams() -> [String]` ("org/slug", sorted), with a
  Refresh button. Grouped by organization (org sections collapsible; orgs that contain a ticked team
  expanded), a search field filtering by org or slug.
- Ticking/unticking saves immediately and triggers an inbox refresh.
- A configured team that isn't in the fetched list stays listed under its org with "not a member"
  and can be unticked; it is never removed automatically.
- If the teams can't be loaded: `gh` not logged in → "Run `gh auth login` in Terminal, then press
  Refresh"; HTTP 403/404 or missing `read:org` → "Your GitHub token needs the read:org scope
  (`gh auth refresh -s read:org`)"; network error → the error text and Refresh.

### General page

- Refresh interval (menu), Ask Claude model (menu), effort (menu).
- Status rows, re-checked when the page appears and on every refresh: GitHub — "Signed in as @login" or the error;
  Claude Code CLI — the found path or "not found (looked in …)".
- The Claude CLI check is live, not launch-only: when it changes from missing to found (or back),
  summaries and Ask are enabled (or disabled) without a restart.
- Changing the interval restarts the refresh timer; changing model/effort applies to the next Ask
  question (existing sessions resume with the new flags).

### First run

- Condition: config has no `teams` key (including no file).
- On launch: the panel and badge show no team data; the panel shows one row "Pick teams to watch…"
  that opens Settings on the Teams page; the Settings window also opens automatically once, on the
  Teams page, and the app activates.
- "For you" works regardless.
- Closing Settings without ticking anything writes `teams: []` only if the user unticked something;
  otherwise the next launch prompts again (the condition is still "no key").
- `--dump` with no teams (key missing **or** `[]`) prints `== No teams configured (open ReviewBar Settings)` after
  the "For you" block; `--ask` for a team item is unaffected (it searches what was fetched).

### App wiring

- `ReviewStore` holds the current `Config` (published) and a `ConfigStore`; settings views call
  `store.updateConfig { … }`, which saves, publishes, and applies: team changes → `refresh()`,
  interval → timer restart. A save error is shown in the Settings window, and the in-memory config
  is not changed.
- `Settings { SettingsView(store:) }` scene with a `TabView` (Teams, General); a store property
  `settingsTab` selects the page when opened programmatically.
- Opening: ⌘, (standard), a "Settings…" item in the panel footer and the main window, and the
  first-run path. Activation policy `.regular` while Settings is open, `.accessory` when neither it
  nor the main window is open (shared counter with the main window).

## Calls made by Claude (check these)

- No built-in default team; first run = no `teams` key; `[]` is a valid "no teams" choice.
- A broken config file is shown as an error everywhere and never overwritten; it does not trigger first run.
- Claude CLI detection is re-checked live (Settings and every refresh), enabling summaries and Ask without restart.
- `--dump` prints "No teams configured" for both a missing key and an empty list.
- A team you left stays ticked, marked "not a member"; unknown config keys and `askMaxBudgetUSD` are preserved.
- Menu value lists: refresh {1,2,5,10,15,30,60} min, model {opus, sonnet, haiku}, effort {low…max}.

## Left to the builder

- View layout within macOS conventions; the "custom: value" menu details; Link-header pagination
  parsing; how the shared open-window counter is implemented.
