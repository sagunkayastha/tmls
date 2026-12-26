import SwiftTerm
import SwiftUI

extension EnvironmentValues {
    /// The grid follows the chosen columns, while the holder follows the moving edge.
    @Entry var terminalColumnWidth: CGFloat? = nil
}

/// The session's terminal. It stays attached while the window shows its chat or another session.
struct TerminalPane: View {
    let session: SessionModel
    @Environment(WindowModel.self) private var window
    @Environment(\.codeType) private var codeType
    @Environment(\.terminalColumnWidth) private var columnWidth
    /// Files on their way to the host
    @State private var uploading = 0
    @State private var problem: String?

    var body: some View {
        ZStack(alignment: .top) {
            // Not to the sides: under the list it would shine through
            SwiftUI.Color.black.ignoresSafeArea(edges: .vertical)
            if let terminal = window.terminal(of: session) {
                TerminalHost(view: terminal.view, gridWidth: columnWidth.map { max(1, $0 - 8) })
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
    let gridWidth: CGFloat?

    final class Holder: UIView {
        // Transform a plain wrapper. SwiftTerm must see only the final width in its frame.
        private let grid = UIView()
        private var width: CGFloat?
        private weak var preview: UIView?

        func hold(_ view: UIView, width: CGFloat?) {
            if grid.superview == nil { addSubview(grid) }
            if view.superview !== grid {
                preview?.removeFromSuperview()
                grid.subviews.forEach { $0.removeFromSuperview() }
                view.autoresizingMask = []
                grid.addSubview(view)
            }
            self.width = width
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let terminal = grid.subviews.first, bounds.width > 0, bounds.height > 0 else { return }
            let target = width ?? bounds.width
            // Keep the complete previous screen across the host round trip, including
            // when widening. A quiet shell may send no output, so never wait indefinitely.
            if width != nil, preview == nil, terminal.bounds.width > 0, terminal.bounds.width != target,
               !UIAccessibility.isReduceMotionEnabled, let image = terminal.snapshotView(afterScreenUpdates: false) {
                image.isUserInteractionEnabled = false
                image.accessibilityElementsHidden = true
                image.frame = bounds
                image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                addSubview(image)
                preview = image
                UIView.animate(withDuration: 0.1, delay: 0.15, options: [.allowUserInteraction]) {
                    image.alpha = 0
                } completion: { _ in image.removeFromSuperview() }
            }
            grid.bounds = CGRect(x: 0, y: 0, width: target, height: bounds.height)
            grid.center = CGPoint(x: bounds.midX, y: bounds.midY)
            grid.transform = CGAffineTransform(scaleX: bounds.width / target, y: 1)
            if terminal.frame != grid.bounds { terminal.frame = grid.bounds }
        }
    }

    func makeUIView(context: Context) -> Holder {
        let holder = Holder()
        holder.clipsToBounds = true
        holder.hold(view, width: gridWidth)
        return holder
    }

    func updateUIView(_ holder: Holder, context: Context) { holder.hold(view, width: gridWidth) }
}
