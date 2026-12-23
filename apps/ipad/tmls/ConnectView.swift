import SwiftUI

struct ConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var showsLog = false
    @State private var asksForget = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section("tmux session") {
                field("Host", "name or address", $model.host).keyboardType(.URL)
                field("Port", "22", $model.port).keyboardType(.numberPad)
                field("User", "user name", $model.user)
                field("Session", "tmux session name", $model.session)
            }
            Section {
                Button("Attach") { model.attach() }
                    .disabled(!model.canAttach)
                if model.hasAcceptedKey {
                    Button("Forget host key", role: .destructive) { asksForget = true }
                }
            }
            Section {
                if let key = model.publicKey {
                    Text(key)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("publicKey")
                    Button("Copy public key", systemImage: "doc.on.doc") { UIPasteboard.general.string = key }
                    ShareLink("Share public key", item: key)
                }
                if let problem = model.keyProblem {
                    Text(problem).foregroundStyle(.red)
                    Button("Try again") { model.loadKey() }
                }
            } header: {
                Text("This iPad's key")
            } footer: {
                Text("Add this line to ~/.ssh/authorized_keys on the host. The private key stays in this iPad's Keychain.")
            }
        }
        .navigationTitle("tmls")
        .toolbar {
            Button("Log", systemImage: "list.bullet.rectangle") { showsLog = true }
        }
        .sheet(isPresented: $showsLog) { LogView(log: model.log) }
        .confirmationDialog("Forget the saved key of this host?", isPresented: $asksForget, titleVisibility: .visible) {
            Button("Forget host key", role: .destructive) { model.forgetHostKey() }
        } message: {
            Text("The next connection asks about the host's key again. Do this only if you know why it changed.")
        }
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
