import SwiftUI

@main
struct TmlsApp: App {
    @State private var model = AppModel()
    /// Of all windows together
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        // The value is the session a new window opens with; the first window has none
        WindowGroup(id: "main", for: SessionID.self) { $session in
            RootView(app: model, start: session)
        }
        .commands {
            SidebarCommands()
            SessionCommands(app: model)
        }
        .onChange(of: phase) { old, new in
            // Under the notification centre the app is only inactive, and goes on
            if new == .background { model.setActive(false) }
            if new == .active, old != .active { model.setActive(true) }
        }
    }
}

extension FocusedValues {
    /// The window the keyboard is in
    @Entry var window: WindowModel?
}

struct SessionCommands: Commands {
    let app: AppModel
    @FocusedValue(\.window) private var window

    var body: some Commands {
        CommandMenu("Session") {
            Button("Main Session or Overview") { withAnimation(.smooth) { window?.turn() } }
                .keyboardShortcut("0")
                .disabled(window == nil || (window?.open == nil && app.main == nil))
            Button("Next Question") { window?.nextQuestion() }
                .keyboardShortcut("j")
                .disabled(window == nil || app.nextQuestion(after: window?.open) == nil)
            Button("Chat or Terminal") {
                guard let window, let session = app.session(window.open) else { return }
                window.show(window.pane(of: session) == .chat ? .terminal : .chat, of: session)
            }
            .keyboardShortcut("t")
            .disabled(app.session(window?.open)?.hasChat != true)
            Divider()
            // 2 is kept for the board
            look(.split, "1")
            look(.questions, "3")
            Divider()
            Button("Refresh") { app.refresh() }
                .keyboardShortcut("r")
        }
    }
}

extension SessionCommands {
    private func look(_ look: WindowModel.Look, _ key: KeyEquivalent) -> some View {
        Button(look.title, systemImage: look.symbol) { withAnimation(.smooth) { window?.show(look) } }
            .keyboardShortcut(key)
            .disabled(window == nil || window?.look == look)
    }
}

struct RootView: View {
    let app: AppModel
    @State private var window: WindowModel
    @State private var toTrust: HostModel?
    @State private var asksTrust = false
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.scenePhase) private var phase

    init(app: AppModel, start: SessionID?) {
        self.app = app
        let window = WindowModel(app: app)
        window.open = start ?? app.main
        // Straight into the chat; the list is one tap away
        if start == nil, app.main != nil {
            window.columns = .detailOnly
            window.compactColumn = .detail
        }
        _window = State(initialValue: window)
    }

    var body: some View {
        @Bindable var window = window
        Group {
            switch window.look {
            case .split: SplitLook().transition(change)
            case .questions: QuestionsLook().transition(change)
            }
        }
            .environment(app)
            .environment(window)
            .focusedSceneValue(\.window, window)
            .sheet(isPresented: $window.showsHosts) { HostsView().environment(app).environment(window) }
            .alert("New host", isPresented: $asksTrust, presenting: toTrust) { host in
                Button("Trust this host") { if let key = host.newKey { host.trust(key.key) } }
                Button("Not now", role: .cancel) { host.distrust() }
            } message: { host in
                Text("The key of \(host.label) was never seen on this iPad. Compare the fingerprint with the one on the host:\n\n\(host.newKey?.fingerprint ?? "")")
            }
            .task(id: nextToTrust) {
                guard nextToTrust != nil else { return }
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let host = app.hostToTrust else { return }
                (toTrust, asksTrust) = (host, true)
            }
            .sensoryFeedback(.warning, trigger: app.waiting.count) { $1 > $0 }
            .onChange(of: phase) { _, phase in
                if phase != .inactive { window.sceneChanged(active: phase == .active) }
            }
            .onDisappear { window.close() }
    }

    private var change: AnyTransition { calm ? .opacity : .opacity.combined(with: .scale(0.96)) }

    /// The host to ask about now. None while the hosts sheet or the question before is up: an
    /// alert that comes at the same moment is lost.
    private var nextToTrust: HostModel.ID? {
        asksTrust || window.showsHosts ? nil : app.hostToTrust?.id
    }
}
