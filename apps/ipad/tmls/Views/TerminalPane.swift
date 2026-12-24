import SwiftTerm
import SwiftUI

/// The session's terminal. It stays attached while the window shows its chat or another session.
struct TerminalPane: View {
    let session: SessionModel
    @Environment(WindowModel.self) private var window

    var body: some View {
        ZStack(alignment: .top) {
            // Not to the sides: under the list it would shine through
            SwiftUI.Color.black.ignoresSafeArea(edges: .vertical)
            if let terminal = window.terminal(of: session) {
                TerminalHost(view: terminal.view)
                    .padding(.horizontal, 4)
                status(of: terminal)
            }
        }
        // The question stands on the screen itself: no card over it
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Attach again", systemImage: "arrow.clockwise") { window.attachAgain(session) }
            }
        }
        .onAppear { window.attach(session) }
        .onDisappear { _ = window.terminal(of: session)?.view.resignFirstResponder() }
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
                Button("Try again") { window.attachAgain(session) }.buttonStyle(.borderedProminent)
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
