import SwiftUI

/// A new session: on which computer, in which folder, with which agent. It opens once it runs.
struct NewSessionView: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.theme) private var theme
    @State private var hostID: UUID?
    @State private var places: Places?
    @State private var placesLink: HostLink?
    @State private var folder: Place?
    @State private var starter: Starter?
    @State private var name = ""
    @State private var message = ""
    @State private var problem: String?
    @State private var starting = false
    @State private var allFolders = false
    /// The folders gone into, from home on
    @State private var path: [String] = []

    private static let few = 6

    private var hosts: [HostModel] { app.hosts.filter { $0.state == .online } }
    private var host: HostModel? { hosts.first { $0.id == hostID } }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                if let problem {
                    Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(theme.failed.colour) }
                }
                Section {
                    Picker("Computer", selection: $hostID) {
                        ForEach(hosts) { Text($0.shortName).tag(Optional($0.id)) }
                    }
                    .accessibilityIdentifier("newHost")
                } footer: {
                    if hosts.count < app.hosts.count { Text("Only those that are connected now.") }
                }
                if let places {
                    folders(places)
                    agent(places)
                } else if host != nil, problem == nil {
                    Section { ProgressView().frame(maxWidth: .infinity) }
                }
            }
            .disabled(starting)
            .ground(theme.desk)
            .navigationDestination(for: String.self) { inside in
                if let host, let places {
                    FolderPage(host: host, path: inside) {
                        choose($0, places)
                        path = []
                    }
                }
            }
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { window.showsNew = false } }
                ToolbarItem(placement: .confirmationAction) {
                    if starting {
                        ProgressView()
                    } else {
                        Button("Start") { start() }
                            .disabled(host == nil || placesLink !== host?.link || folder == nil || starter == nil)
                            .accessibilityIdentifier("startSession")
                    }
                }
            }
        }
        .presentationSizing(.page)
        .interactiveDismissDisabled(starting)
        .onAppear {
            guard hostID == nil else { return }
            hostID = (hosts.first { $0.id == window.open?.host } ?? hosts.first)?.id
            if hostID == nil { problem = "No computer is connected." }
        }
        // Not with every loss of the connection, which would wipe what was chosen: only for another one
        .task(id: (hostID.flatMap { app.host($0) }?.link).map { ObjectIdentifier($0) }) { await load() }
    }

    // MARK: folder

    private func folders(_ places: Places) -> some View {
        Section {
            let shown = allFolders ? places.folders : Array(places.folders.prefix(Self.few))
            ForEach(shown, id: \.path) { row($0) }
            // One from the list of all folders
            if let folder, !shown.contains(folder) { row(folder) }
            if !allFolders, places.folders.count > Self.few {
                Button("More folders") { withAnimation(.smooth) { allFolders = true } }
            }
            NavigationLink("Another folder", value: "~").accessibilityIdentifier("anotherFolder")
        } header: {
            Text("Folder")
        } footer: {
            if isClaude, folder?.trusted == false {
                Text("Claude was never told to trust this folder. It asks about that first; the question comes up in the terminal, and the answer is yours.")
            }
        }
    }

    private func row(_ place: Place) -> some View {
        Button { folder = place } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(place.path == "~" ? "Home" : (place.path as NSString).lastPathComponent)
                    Text(place.path).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                Spacer()
                if place.trusted == true { Text("Trusted").font(.footnote).foregroundStyle(.secondary) }
                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint).opacity(folder == place ? 1 : 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(folder == place ? .isSelected : [])
        .accessibilityIdentifier("folder \(place.path)")
    }

    private func choose(_ path: String, _ places: Places) {
        // Trust reaches down to the folders inside
        let known = places.folders.compactMap { $0.trusted == nil ? nil : $0 }
        let trusted = known.contains { $0.trusted == true && (path == $0.path || path.hasPrefix($0.path + "/")) }
        folder = places.folders.first { $0.path == path } ?? Place(path: path, trusted: known.isEmpty ? nil : trusted)
    }

    // MARK: agent

    private var isClaude: Bool { starter?.command.first.map { ($0 as NSString).lastPathComponent == "claude" } ?? false }

    @ViewBuilder private func agent(_ places: Places) -> some View {
        Section {
            Picker("Agent", selection: $starter) {
                ForEach(places.starters, id: \.name) { Text($0.name).tag(Optional($0)) }
            }
            .accessibilityIdentifier("agent")
        } footer: {
            // What it means, such as that it asks for no permission, stands only in the command
            if let command = starter?.command, !command.isEmpty { Text(command.joined(separator: " ")).monospaced() }
        }
        Section {
            TextField("Name", text: $name, prompt: Text("Name, or that of the folder"))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("newName")
            if isClaude {
                TextField("First message", text: $message, prompt: Text("First message"), axis: .vertical)
                    .lineLimit(2...8)
                    .accessibilityIdentifier("firstMessage")
            }
        } header: {
            Text("Optional")
        }
    }

    // MARK: work

    private func load() async {
        (places, folder, starter, allFolders) = (nil, nil, nil, false)
        placesLink = nil
        guard let host, let link = host.link else { return }
        problem = nil
        do {
            let found = try await host.places()
            guard !Task.isCancelled, host.id == hostID, host.link === link else { return }
            placesLink = link
            places = found
            // The one used last here, else the first, as tmls has it
            let last = UserDefaults.standard.dictionary(forKey: "lastAgent")?["\(host.id)"] as? String
            starter = found.starters.first { $0.name == last } ?? found.starters.first
        } catch {
            guard !Task.isCancelled, host.id == hostID else { return }
            problem = SessionModel.words(for: error)
        }
    }

    private func start() {
        guard !starting, let host, let link = placesLink, host.link === link, let folder, let starter else { return }
        let first = isClaude ? message : ""
        (starting, problem) = (true, nil)
        Task {
            defer { starting = false }
            do {
                guard host.link === link, host.state == .online else { throw ActError.NotConnected }
                let id = try await host.start(in: folder.path, name: name, command: starter.command, message: first)
                var last = UserDefaults.standard.dictionary(forKey: "lastAgent") ?? [:]
                last["\(host.id)"] = starter.name
                UserDefaults.standard.set(last, forKey: "lastAgent")
                window.showsNew = false
                withAnimation(.smooth) { window.open = id }
                window.leaveList()
            } catch {
                problem = SessionModel.words(for: error)
            }
        }
    }
}

/// The folders in a folder. Each goes one deeper; the button takes the one that is open.
private struct FolderPage: View {
    let host: HostModel
    let path: String
    let choose: (String) -> Void
    @Environment(\.theme) private var theme
    @State private var names: [String]?
    @State private var problem: String?
    @State private var search = ""

    private var found: [String] {
        let words = search.trimmingCharacters(in: .whitespaces)
        return (names ?? []).filter { words.isEmpty || $0.localizedStandardContains(words) }
    }

    var body: some View {
        List {
            if let problem { Text(problem) }
            if path == "~", search.isEmpty {
                NavigationLink(value: "/") { Label("The whole computer", systemImage: "internaldrive") }
            }
            ForEach(found, id: \.self) { name in
                NavigationLink(value: (path as NSString).appendingPathComponent(name)) { Label(name, systemImage: "folder") }
                    .accessibilityIdentifier("inside \(name)")
            }
        }
        .overlay {
            if names == nil, problem == nil { ProgressView() }
            if names?.isEmpty == true, path != "~" { ContentUnavailableView("No folders in it", systemImage: "folder") }
            if names?.isEmpty == false, found.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Folder in here")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .ground(theme.desk)
        .navigationTitle(path == "~" ? "Home" : path == "/" ? "The whole computer" : (path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Use This Folder") { choose(path) }.accessibilityIdentifier("useFolder")
            }
        }
        .task {
            guard names == nil else { return }
            do { names = try await host.folders(in: path) } catch { problem = SessionModel.words(for: error) }
        }
    }
}

/// The question before a session ends. One that others hang on wants its name typed.
struct EndQuestion: ViewModifier {
    // Given, not from the environment: it stands around the view that sets that
    let app: AppModel
    let window: WindowModel
    @State private var typed = ""
    @State private var failed: String?

    func body(content: Content) -> some View {
        let id = window.ending
        let careful = id.map { app.isImportant($0) } ?? false
        content
            .alert("End \(id?.name ?? "")?", isPresented: Binding(get: { window.ending != nil }, set: { if !$0 { window.ending = nil } }), presenting: id) { id in
                if careful {
                    TextField("Its name", text: $typed).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Button("End Session", role: .destructive) { end(id, careful: careful) }
                    .disabled(careful && typed != id.name)
                Button("Cancel", role: .cancel) {}
            } message: { id in
                let place = "Everything that runs in it on \(app.host(id.host)?.shortName ?? "its computer") stops."
                Text(careful ? "\(place) This is a main session or one of its workers: type \(id.name) to end it." : place)
            }
            .onChange(of: window.ending) { typed = "" }
            .alert("Not ended", isPresented: Binding(get: { failed != nil }, set: { if !$0 { failed = nil } })) {
                Button("OK") {}
            } message: {
                Text(failed ?? "")
            }
    }

    private func end(_ id: SessionID, careful: Bool) {
        // Not only the button's word for it
        guard !(careful || app.isImportant(id)) || typed == id.name else { return }
        guard let confirmed = window.endTarget, confirmed.id == id else {
            failed = "The session is gone. Check the session list."
            return
        }
        Task {
            do {
                guard app.session(id) === confirmed, confirmed.canEnd, let host = app.host(id.host) else {
                    failed = "The session changed or is offline. Check the session list."
                    return
                }
                try await host.end(id.name)
                if window.open == id { withAnimation(.smooth) { window.open = nil } }
            } catch { failed = SessionModel.words(for: error) }
        }
    }
}
