import SwiftUI

/// The computers, how they are reached, and this iPad's key
struct MachineSettings: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var app
    @State private var path: [HostAddress.ID] = []

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("Computers") {
                    ForEach(app.hosts) { host in
                        NavigationLink(value: host.id) {
                            LabeledContent {
                                Text(host.status)
                            } label: {
                                Text(host.label)
                                if let through = app.host(host.address.through ?? host.id), through !== host {
                                    Text("Through \(through.shortName)")
                                }
                            }
                        }
                    }
                    Button("Add a host", systemImage: "plus") { path.append(UUID()) }
                        .accessibilityIdentifier("addHost")
                }
                let elsewhere = app.sessions.filter { $0.row.attach != nil }
                if !elsewhere.isEmpty {
                    Section {
                        ForEach(elsewhere) { session in
                            LabeledContent(session.row.name, value: session.hostState != .online ? "Not reached" : session.row.state.words)
                        }
                    } header: {
                        Text("Sessions elsewhere")
                    } footer: {
                        Text("They run where only one of your computers reaches them. That computer's file ~/.config/tmls/chat-hosts.json says how.")
                    }
                }
                Section {
                    if let key = app.publicKey {
                        LabeledContent("Public key") {
                            Text(key)
                                .font(.footnote.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 260)
                                .accessibilityValue(key)
                                .accessibilityIdentifier("publicKey")
                        }
                        Button("Copy public key", systemImage: "doc.on.doc") { UIPasteboard.general.string = key }
                        ShareLink("Share public key", item: key)
                    }
                    if let problem = app.keyProblem {
                        Text(problem).foregroundStyle(theme.failed.colour)
                        Button("Try again") { app.loadKey() }
                    }
                } header: {
                    Text("This iPad's key")
                } footer: {
                    Text("Add this line to ~/.ssh/authorized_keys on each host. The private key stays in this iPad's Keychain and is never shown.")
                }
            }
            .navigationTitle("Machines")
            .settingsBar()
            .navigationDestination(for: HostAddress.ID.self) { id in
                HostEditor(id: id, host: app.host(id)) { path = [] }
            }
        }
    }
}

private struct HostEditor: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var app
    let host: HostModel?
    let finished: () -> Void
    @State private var address: HostAddress
    @State private var port: String
    @State private var asksForget = false
    @State private var asksRemove = false

    init(id: UUID, host: HostModel?, finished: @escaping () -> Void) {
        self.host = host
        self.finished = finished
        var address = host?.address ?? HostAddress()
        address.id = id
        _address = State(initialValue: address)
        _port = State(initialValue: String(address.port))
    }

    var body: some View {
        Form {
            Section {
                field("Name", host?.ownName ?? "optional", $address.name)
                field("Host", "name or address", $address.host).keyboardType(.URL)
                field("Second address", "optional", Binding(get: { address.second ?? "" }, set: { address.second = $0 }))
                    .keyboardType(.URL)
                field("Port", "22", $port).keyboardType(.numberPad)
                field("User", "user name", $address.user)
                let others = app.hosts.filter { $0.id != address.id }
                if !others.isEmpty {
                    Picker("Through", selection: $address.through) {
                        Text("None").tag(UUID?.none)
                        ForEach(others) { Text($0.label).tag(Optional($0.id)) }
                    }
                    .accessibilityIdentifier("Through")
                }
            } footer: {
                Text("The name stands beside sessions when they are on more than one computer. The second address is the same computer in your private network, for when it does not answer at the first. \"Through\" is another host here that passes the connection on when this iPad does not reach the computer itself; this iPad's key must be on both.")
            }
            if let host {
                Section("Connection") {
                    LabeledContent("Status", value: host.status).accessibilityIdentifier("hostStatus")
                    if host.state != .online, let last = host.lastOnline {
                        LabeledContent("Last connected", value: last.formatted(date: .abbreviated, time: .shortened))
                    }
                    Button("Test the connection") { host.connect() }.disabled(host.state == .connecting)
                }
                Section {
                    if host.hasKey {
                        Button("Forget host key", role: .destructive) { asksForget = true }
                    }
                    Button("Remove host", role: .destructive) { asksRemove = true }
                } footer: {
                    if let problem = host.problem { Text("\(problem.title). \(problem.detail)") }
                }
                .confirmationDialog("Forget the saved key of this host?", isPresented: $asksForget, titleVisibility: .visible) {
                    Button("Forget host key", role: .destructive) { host.forgetKey() }
                } message: {
                    Text("The next connection asks about the host's key again. Do this only if you know why it changed.")
                }
                .confirmationDialog("Remove \(host.label) from this iPad?", isPresented: $asksRemove, titleVisibility: .visible) {
                    Button("Remove host", role: .destructive) {
                        app.remove(host)
                        finished()
                    }
                } message: {
                    Text("Its sessions go on running.")
                }
            }
        }
        .ground(theme.desk)
        .navigationTitle(host?.label ?? "New host")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if let clean {
                        app.save(clean)
                        finished()
                    }
                }
                .disabled(clean == nil)
            }
        }
    }

    /// What was entered, if it is usable
    private var clean: HostAddress? {
        var clean = address
        clean.name = address.name.trimmingCharacters(in: .whitespaces)
        clean.host = address.host.trimmingCharacters(in: .whitespaces)
        clean.user = address.user.trimmingCharacters(in: .whitespaces)
        let second = address.second?.trimmingCharacters(in: .whitespaces) ?? ""
        clean.second = second.isEmpty || second == clean.host ? nil : second
        guard let number = UInt16(port.trimmingCharacters(in: .whitespaces)), number > 0,
              !clean.host.isEmpty, !clean.user.isEmpty else { return nil }
        clean.port = number
        return clean
    }

    private func field(_ name: String, _ hint: String, _ text: Binding<String>) -> some View {
        LabeledContent(name) {
            TextField(name, text: text, prompt: Text(hint))
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier(name)
        }
    }
}

struct LogView: View {
    @Environment(\.theme) private var theme
    let log: AppLog

    var body: some View {
        ScrollView {
            Text(log.text)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .accessibilityIdentifier("logText")
        }
        .defaultScrollAnchor(.bottom)
        .ground(theme.desk)
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = log.text }
            }
        }
    }
}
