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
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session…") { window?.showsNew = true }
                .keyboardShortcut("n")
                .disabled(window == nil || app.hosts.isEmpty)
            Button("New Window") { openWindow(id: "main") }
                .keyboardShortcut("n", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { window?.showSettings() }
                .keyboardShortcut(",")
                .disabled(window == nil)
        }
        CommandMenu("Session") {
            Button(app.main?.name ?? "Main Session") { withAnimation(.smooth) { window?.showMain() } }
                .keyboardShortcut("1")
                .disabled(window == nil || app.main == nil)
            Button("Overview") { withAnimation(.smooth) { window?.showOverview() } }
                .keyboardShortcut("2")
                .disabled(window == nil)
            Button("Session List") { withAnimation(.snappy(duration: 0.3)) { window?.showsList.toggle() } }
                .keyboardShortcut("[")
                .disabled(window == nil)
            Button("Files") {
                withAnimation(.snappy(duration: 0.3)) {
                    if window?.showsFiles == true { window?.closeFiles() } else { window?.showsFiles = true }
                }
            }
            .keyboardShortcut("]")
            .disabled(app.session(window?.open) == nil)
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
            look(.split)
            look(.questions)
            Divider()
            Button("Refresh") { app.refresh() }
                .keyboardShortcut("r")
            Button("End Session…", role: .destructive) { window?.ending = window?.open }
                .disabled(app.session(window?.open)?.canEnd != true)
        }
    }
}

extension SessionCommands {
    private func look(_ look: WindowModel.Look) -> some View {
        Button(look.title, systemImage: look.symbol) { withAnimation(.smooth) { window?.show(look) } }
            .disabled(window == nil || window?.look == look)
    }
}

/// The user's colours and text sizes. A sheet does not have them from the page under it.
private struct Styled: ViewModifier {
    let preferences: Preferences
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        content
            // The standard text is exactly the system's own, which also bars and glass know
            .foregroundStyle(preferences.colours == .standard ? Color.primary : preferences.theme.text.colour, preferences.theme.dim.colour)
            .tint(preferences.theme.accent.ink.colour)
            .environment(\.theme, preferences.theme)
            .environment(\.chatType, size.larger(by: preferences.chatSize))
            .environment(\.codeType, size.larger(by: preferences.codeSize))
            .environment(\.roomy, preferences.roomy)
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
        _window = State(initialValue: window)
    }

    var body: some View {
        @Bindable var window = window
        SidePanels {
            switch window.look {
            case .split: SplitLook().transition(change)
            case .questions: QuestionsLook().transition(change)
            }
        }
            .environment(\.openURL, OpenURLAction { url in
                guard let path = FileLink.path(of: url) else { return .systemAction }
                withAnimation(.snappy(duration: 0.3)) { window.openFile(path) }
                return .handled
            })
            .environment(app)
            .environment(window)
            .focusedSceneValue(\.window, window)
            .sheet(isPresented: $window.showsSettings) {
                SettingsView()
                    .environment(app)
                    .environment(window)
                    .modifier(Styled(preferences: app.preferences))
            }
            .sheet(isPresented: $window.showsNew) {
                NewSessionView()
                    .environment(app)
                    .environment(window)
                    .modifier(Styled(preferences: app.preferences))
            }
            .modifier(EndQuestion(app: app, window: window))
            .background { WindowStyle(style: app.preferences.style) }
            .modifier(Styled(preferences: app.preferences))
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
            .sensoryFeedback(.warning, trigger: app.sessions.count { $0.row.state == .waiting }) { $1 > $0 }
            .onChange(of: phase) { _, phase in
                if phase != .inactive { window.sceneChanged(active: phase == .active) }
            }
            .onDisappear { window.close() }
    }

    private var change: AnyTransition { calm ? .opacity : .opacity.combined(with: .scale(scale: 0.96)) }

    /// The host to ask about now. None while the settings or the question before is up: an
    /// alert that comes at the same moment is lost.
    private var nextToTrust: HostModel.ID? {
        asksTrust || window.showsSettings || window.showsNew ? nil : app.hostToTrust?.id
    }
}
