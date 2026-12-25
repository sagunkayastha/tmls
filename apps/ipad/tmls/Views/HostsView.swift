import SwiftUI

/// The hosts, this iPad's key and the log
struct HostsView: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.dismiss) private var dismiss
    @State private var path: [HostAddress.ID] = []

    /// "0.2.0, build 12"
    private static let version: String = {
        let info = Bundle.main.infoDictionary
        let text = { (key: String) in info?[key] as? String ?? "?" }
        return "\(text("CFBundleShortVersionString")), build \(text("CFBundleVersion"))"
    }()

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("Hosts") {
                    ForEach(app.hosts) { host in
                        NavigationLink(value: host.id) {
                            LabeledContent(host.label, value: host.problem?.title ?? "\(host.sessions.count) sessions")
                        }
                    }
                    Button("Add a host", systemImage: "plus") { path.append(UUID()) }
                        .accessibilityIdentifier("addHost")
                }
                Section {
                    Picker("Look", selection: Binding(get: { window.look }, set: { window.show($0) })) {
                        ForEach(WindowModel.Look.allCases, id: \.self) { Text($0.title) }
                    }
                    NavigationLink("Start and overview") { StartSettings() }
                } footer: {
                    Text("The session the app opens with, and the two halves of the overview.")
                }
                Section {
                    if let key = app.publicKey {
                        Text(key)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                            .accessibilityIdentifier("publicKey")
                        Button("Copy public key", systemImage: "doc.on.doc") { UIPasteboard.general.string = key }
                        ShareLink("Share public key", item: key)
                    }
                    if let problem = app.keyProblem {
                        Text(problem).foregroundStyle(.red)
                        Button("Try again") { app.loadKey() }
                    }
                } header: {
                    Text("This iPad's key")
                } footer: {
                    Text("Add this line to ~/.ssh/authorized_keys on each host. The private key stays in this iPad's Keychain.")
                }
                Section {
                    NavigationLink("Log") { LogView(log: app.log) }
                    LabeledContent("Version", value: Self.version)
                }
            }
            .navigationTitle("Hosts")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: HostAddress.ID.self) { id in
                HostEditor(id: id, host: app.hosts.first { $0.id == id }) { path = [] }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct HostEditor: View {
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
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = log.text }
            }
        }
    }
}
