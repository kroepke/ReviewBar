import ReviewBarCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: ReviewStore

    var body: some View {
        TabView(selection: $store.settingsTab) {
            TeamsSettings(store: store)
                .tabItem { Label("Teams", systemImage: "person.3") }
                .tag(SettingsTab.teams)
            GeneralSettings(store: store)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
        }
        .frame(width: 520, height: 480)
        .tracksWindowPresence("settings")
        .task {
            store.reloadConfigProblem()
            await store.recheckClaude()
        }
    }
}

// MARK: - Teams

private struct TeamsSettings: View {
    @ObservedObject var store: ReviewStore
    @State private var available: [String] = []
    /// false until the user's team list has loaded once; until then nobody is "not a member".
    @State private var membershipKnown = false
    @State private var loading = false
    @State private var loadError: TeamsLoadError?
    @State private var saveError: String?
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let problem = store.configProblem {
                Banner(text: problem, color: .red)
            }
            if store.needsTeamSelection {
                Text("Pick the teams whose review requests and mentions ReviewBar should watch.")
                    .foregroundStyle(.secondary)
            }
            if let saveError { Banner(text: saveError, color: .red) }
            HStack {
                TextField("Search teams", text: $filter)
                    .textFieldStyle(.roundedBorder)
                Button("Refresh") { Task { await load() } }
                    .disabled(loading)
            }
            if let loadError {
                Banner(text: loadError.message, color: .orange)
            }
            if loading && available.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            }
            List {
                let rows = teamRows(
                    available: available, watched: store.config.watchedTeams, filter: filter,
                    membershipKnown: membershipKnown)
                ForEach(rows.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }, id: \.self) { org in
                    let orgRows = rows[org] ?? []
                    DisclosureGroup(isExpanded: expansion(org, rows: orgRows)) {
                        ForEach(orgRows) { row in
                            Toggle(isOn: watched(row)) {
                                HStack {
                                    Text(verbatim: row.slug)
                                    if !row.isMember {
                                        Text("not a member")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(store.configProblem != nil)
                        }
                    } label: {
                        Text(verbatim: org).font(.headline)
                    }
                }
            }
        }
        .padding()
        .task { await load() }
    }

    @State private var expanded: [String: Bool] = [:]

    /// Orgs with a watched team, or any org while searching, start expanded.
    private func expansion(_ org: String, rows: [TeamRow]) -> Binding<Bool> {
        Binding(
            get: { expanded[org] ?? (!filter.isEmpty || rows.contains(where: \.isWatched)) },
            set: { expanded[org] = $0 })
    }

    private func watched(_ row: TeamRow) -> Binding<Bool> {
        Binding(
            get: { row.isWatched },
            set: { on in
                saveError = store.updateConfig { config in
                    var teams = config.watchedTeams.filter { $0.lowercased() != row.id.lowercased() }
                    if on { teams.append(row.id) }
                    config.teams = teams
                }
            })
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            available = try await store.userTeams()
            membershipKnown = true
            loadError = nil
        } catch {
            loadError = classifyTeamsError(error)
        }
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @ObservedObject var store: ReviewStore
    @State private var saveError: String?

    var body: some View {
        Form {
            if let problem = store.configProblem {
                Banner(text: problem, color: .red)
            }
            if let saveError { Banner(text: saveError, color: .red) }

            Picker("Refresh every", selection: binding(\.refreshMinutes)) {
                ForEach(options(ConfigChoices.refreshMinutes, current: store.config.refreshMinutes), id: \.self) { m in
                    Text(ConfigChoices.refreshMinutes.contains(m) ? minutesLabel(m) : "custom: \(minutesLabel(m))").tag(m)
                }
            }
            Picker("Ask Claude model", selection: binding(\.askModel)) {
                ForEach(options(ConfigChoices.models, current: store.config.askModel), id: \.self) { m in
                    Text(ConfigChoices.models.contains(m) ? m : "custom: \(m)").tag(m)
                }
            }
            Picker("Ask Claude effort", selection: binding(\.askEffort)) {
                ForEach(options(ConfigChoices.efforts, current: store.config.askEffort), id: \.self) { e in
                    Text(ConfigChoices.efforts.contains(e) ? e : "custom: \(e)").tag(e)
                }
            }

            Section("Status") {
                LabeledContent("GitHub") {
                    if let login = store.login {
                        Text(verbatim: "Signed in as @\(login)")
                    } else if let error = store.errorMessage {
                        Text(error).foregroundStyle(.red)
                    } else {
                        Text("Checking…").foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Claude Code CLI") {
                    if let path = store.claudePath {
                        Text(verbatim: path).textSelection(.enabled)
                    } else {
                        Text("not found (looked in ~/.local/bin, /opt/homebrew/bin, /usr/local/bin)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(store.configProblem != nil)
    }

    private func binding<T: Equatable>(_ key: WritableKeyPath<Config, T>) -> Binding<T> {
        Binding(
            get: { store.config[keyPath: key] },
            set: { value in saveError = store.updateConfig { $0[keyPath: key] = value } })
    }

    /// The menu's values, plus the current one when it was hand-written outside the list.
    private func options<T: Equatable>(_ list: [T], current: T) -> [T] {
        list.contains(current) ? list : list + [current]
    }

    private func minutesLabel(_ m: Double) -> String {
        let text = m == m.rounded() ? String(Int(m)) : String(m)
        return m == 1 ? "1 minute" : "\(text) minutes"
    }
}

private struct Banner: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(color)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}
