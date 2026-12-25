import SwiftTerm
import SwiftUI

/// The session's terminal. It stays attached while the window shows its chat or another session.
struct TerminalPane: View {
    let session: SessionModel
    @Environment(WindowModel.self) private var window
    @Environment(\.codeType) private var codeType
    /// Files on their way to the host
    @State private var uploading = 0
    @State private var problem: String?

    var body: some View {
        ZStack(alignment: .top) {
            // Not to the sides: under the list it would shine through
            SwiftUI.Color.black.ignoresSafeArea(edges: .vertical)
            if let terminal = window.terminal(of: session) {
                TerminalHost(view: terminal.view)
                    .padding(.horizontal, 4)
                status(of: terminal)
                if uploading > 0 { banner { ProgressView(); Text("Uploading…") } }
            }
        }
        // The question stands on the screen itself: no card over it
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                AttachMenu(take: upload).foregroundStyle(Color.primary).tint(Color.primary)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { again() } label: { BarLabel("Attach again", "arrow.clockwise") }.tint(Color.primary)
            }
        }
        .alert("Not uploaded", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
        .onAppear {
            window.attach(session)
            size()
        }
        .onChange(of: window.terminal(of: session) == nil) { _, missing in
            if missing {
                window.attach(session)
                size()
            }
        }
        .onChange(of: codeType) { size() }
        .onDisappear { _ = window.terminal(of: session)?.view.resignFirstResponder() }
    }

    private func again() {
        window.attachAgain(session)
        size()
    }

    /// Larger than this, too few columns are left
    private func size() { window.terminal(of: session)?.setFont(min(codeType.scaled(14), 30)) }

    /// Types their paths, as if the user had: Enter stays theirs
    private func upload(_ files: [Picked]) {
        uploading += 1
        Task {
            defer { uploading -= 1 }
            var paths: [String] = []
            for file in files {
                do throws(SessionModel.UploadError) { paths.append(try await session.put(file)) } catch {
                    problem = "\(file.name): \(error.words)"
                    break
                }
            }
            guard !paths.isEmpty else { return }
            if window.terminal(of: session)?.enter(paths.joined(separator: " ") + " ") != true {
                problem = "The terminal is not connected. On the host: \(paths.joined(separator: " "))"
            }
        }
    }

    @ViewBuilder private func status(of terminal: TerminalModel) -> some View {
        switch terminal.state {
        case .attached:
            EmptyView()
        case .connecting:
            banner { ProgressView(); Text("Connecting…") }
        case .waiting:
            banner { ProgressView(); Text("Connection lost. Reconnecting…") }
        case let .stopped(title, detail):
            VStack(spacing: 12) {
                Text(title).font(.headline)
                Text(detail).font(.callout).textSelection(.enabled)
                Button("Try again") { again() }.prominent()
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

/// Holds the terminal view, which outlives it: a new holder takes the view from the old one, and
/// the old one going away does not take it back.
private struct TerminalHost: UIViewRepresentable {
    let view: TerminalView

    final class Holder: UIView {
        func hold(_ view: UIView) {
            guard view.superview !== self else { return }
            subviews.forEach { $0.removeFromSuperview() }
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
        }
    }

    func makeUIView(context: Context) -> Holder {
        let holder = Holder()
        holder.clipsToBounds = true
        holder.hold(view)
        return holder
    }

    func updateUIView(_ holder: Holder, context: Context) { holder.hold(view) }
}
