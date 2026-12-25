import SwiftUI

/// The main session, and what belongs to each half of the overview
struct StartSettings: View {
    @Environment(AppModel.self) private var app
    @State private var main: SessionID?
    @State private var groups: [GroupSettings] = []

    var body: some View {
        Form {
            Section {
                Picker("Main session", selection: $main) {
                    Text("None").tag(SessionID?.none)
                    ForEach(choices, id: \.self) { id in
                        Text("\(id.name) on \(app.host(id.host)?.shortName ?? "a removed host")").tag(SessionID?.some(id))
                    }
                }
                .accessibilityIdentifier("mainSession")
            } footer: {
                Text("The app opens in its chat, and a button with its name leads there from every page.")
            }
            ForEach(groups.indices, id: \.self) { at in
                Section {
                    field("Name", "optional", $groups[at].name, at)
                    Picker("Main session", selection: $groups[at].main) {
                        Text("By its name").tag(SessionID?.none)
                        ForEach(choices, id: \.self) { id in
                            Text("\(id.name) on \(app.host(id.host)?.shortName ?? "a removed host")").tag(SessionID?.some(id))
                        }
                    }
                    .accessibilityIdentifier("Main \(at + 1)")
                    field("Sessions", "names, * for anything", $groups[at].sessions, at)
                    Picker("Host of the folder", selection: $groups[at].host) {
                        Text("None").tag(UUID?.none)
                        ForEach(app.hosts) { Text($0.shortName).tag(UUID?.some($0.id)) }
                    }
                    .accessibilityIdentifier("Folder host \(at + 1)")
                    field("Folder", "optional", $groups[at].folder, at)
                } header: {
                    Text(at == 0 ? "First half of the overview" : "Second half of the overview")
                } footer: {
                    Text(at == 0
                        ? "Session names with commas between them, such as: shop, shop-*. A session in both halves is shown in the first."
                        : "The folder may hold waiting.json, running.json, failed.json and results.json. The app only reads them.")
                }
            }
        }
        .navigationTitle("Start and overview")
        .settingsBar()
        .onAppear {
            guard groups.isEmpty else { return }
            (main, groups) = (app.main, app.groups.map(\.settings))
        }
        // At once: a sheet that is closed may not say so to the page in it
        .onChange(of: main) { save() }
        .onChange(of: groups) { save() }
    }

    private func save() {
        guard !groups.isEmpty else { return }
        let clean = groups.map { group in
            var clean = group
            clean.name = group.name.trimmingCharacters(in: .whitespaces)
            clean.folder = group.folder.trimmingCharacters(in: .whitespaces)
            return clean
        }
        app.saveStart(main: main, groups: clean)
    }

    /// Those that run now, and the chosen one even if it does not
    private var choices: [SessionID] {
        let running = app.sessions.map(\.id)
        return running + Set([app.main] + app.groups.map(\.settings.main)).compactMap(\.self).filter { !running.contains($0) }
    }

    private func field(_ name: String, _ hint: String, _ text: Binding<String>, _ at: Int) -> some View {
        LabeledContent(name) {
            TextField(name, text: text, prompt: Text(hint))
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("\(name) \(at + 1)")
        }
    }
}
