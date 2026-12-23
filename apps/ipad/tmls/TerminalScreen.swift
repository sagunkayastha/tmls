import SwiftTerm
import SwiftUI

struct TerminalScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let terminal: TerminalModel
    @State private var showsLog = false

    var body: some View {
        TerminalHost(view: terminal.view)
            .padding(.horizontal, 4)
            .background(Color.black)
            .overlay(alignment: .top) { status }
            .navigationTitle(terminal.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Reconnect", systemImage: "arrow.clockwise") { terminal.connect() }
                    Button("Log", systemImage: "list.bullet.rectangle") { showsLog = true }
                }
            }
            .sheet(isPresented: $showsLog) { LogView(log: app.log) }
            .alert("New host", isPresented: .constant(question != nil), presenting: question) { asked in
                Button("Trust this host") { terminal.trust(asked.key) }
                Button("Cancel", role: .cancel) { dismiss() }
            } message: { asked in
                Text("Its key was never seen on this iPad. Compare the fingerprint with the one on the host:\n\n\(asked.fingerprint)")
            }
    }

    private var question: (key: String, fingerprint: String)? {
        if case let .askHostKey(key, fingerprint) = terminal.state { (key, fingerprint) } else { nil }
    }

    @ViewBuilder private var status: some View {
        switch terminal.state {
        case .attached, .askHostKey:
            EmptyView()
        case .connecting:
            banner { ProgressView(); Text("Connecting…") }
        case .waiting:
            banner { ProgressView(); Text("Connection lost. Reconnecting…") }
        case let .stopped(title, detail):
            VStack(spacing: 12) {
                Text(title).font(.headline)
                Text(detail).font(.callout).textSelection(.enabled)
                HStack {
                    Button("Back") { dismiss() }.buttonStyle(.bordered)
                    Button("Try again") { terminal.connect() }.buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
            .frame(maxWidth: 520)
            .background(.regularMaterial, in: .rect(cornerRadius: 16))
            .padding(.top, 40)
        }
    }

    private func banner(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 10, content: content)
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: .capsule)
            .padding(.top, 8)
    }
}

private struct TerminalHost: UIViewRepresentable {
    let view: TerminalView

    func makeUIView(context: Context) -> TerminalView { view }
    func updateUIView(_ view: TerminalView, context: Context) {}
}

struct LogView: View {
    let log: AppLog
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(log.text)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .defaultScrollAnchor(.bottom)
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = log.text }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
    }
}
