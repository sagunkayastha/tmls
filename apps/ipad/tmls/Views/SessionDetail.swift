import SwiftUI

/// The open session, or the overview
struct DetailView: View {
    @Environment(\.theme) private var theme
    /// Given from outside: a page that is going away keeps what it shows
    let open: SessionID?
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        let session = app.session(open)
        Group {
            if let open {
                PageOrReason(id: open).id(open)
            } else {
                OverviewPage()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ground(theme.page)
        .navigationTitle(session?.row.name ?? open?.name ?? "Overview")
        .navigationSubtitle(session?.subtitle ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { DetailBar(session: session, app: app, window: window) }
    }
}

/// One session, as chat or as terminal: the same in every look
struct SessionPage: View {
    let session: SessionModel
    @Environment(WindowModel.self) private var window

    var body: some View {
        switch window.pane(of: session) {
        case .chat: ChatPane(session: session)
        case .terminal: TerminalPane(session: session)
        }
    }
}

/// The bar over a session, or over the overview
struct DetailBar: ToolbarContent {
    let session: SessionModel?
    let app: AppModel
    let window: WindowModel

    var body: some ToolbarContent {
        HomeBar(app: app, window: window)
        if session != nil, let next = app.nextQuestion(after: window.open) {
            ToolbarItem(placement: .topBarTrailing) {
                Button { withAnimation(.smooth) { window.nextQuestion() } } label: {
                    // A Label is only its icon in a bar
                    HStack(spacing: 6) {
                        Image(systemName: "questionmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .orange)
                        Text("Next: \(next.row.name)").lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                }
                .tint(Color.primary)
                .accessibilityIdentifier("nextQuestion")
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
        if let session, session.hasChat {
            ToolbarItem(placement: .topBarTrailing) {
                Picker("Show", selection: Binding(
                    get: { window.pane(of: session) },
                    set: { window.show($0, of: session) }
                )) {
                    Label("Chat", systemImage: "bubble.left").tag(WindowModel.Pane.chat)
                    Label("Terminal", systemImage: "terminal").tag(WindowModel.Pane.terminal)
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .foregroundStyle(Color.primary)
                // By itself it takes the whole bar
                .frame(width: 120)
            }
        }
        if session != nil {
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) {
                Button("Files", systemImage: "folder") {
                    withAnimation(.snappy(duration: 0.3)) {
                        if window.showsFiles { window.closeFiles() } else { window.showsFiles = true }
                    }
                }
                .tint(Color.primary)
                .accessibilityIdentifier("filesButton")
            }
        }
    }
}

/// The looks; the sessions and what is written stay the same
struct LookMenu: View {
    let window: WindowModel

    var body: some View {
        Menu {
            Picker("Look", selection: Binding(get: { window.look }, set: { look in withAnimation(.smooth) { window.show(look) } })) {
                ForEach(WindowModel.Look.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Look", systemImage: "square.on.square").foregroundStyle(Color.primary)
        }
        .tint(Color.primary)
        .accessibilityIdentifier("look")
    }
}

/// On the left of every page: the list, the main session, the overview with how much waits
struct HomeBar: ToolbarContent {
    let app: AppModel
    let window: WindowModel

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Sessions", systemImage: "sidebar.left") { withAnimation(.snappy(duration: 0.3)) { window.showsList.toggle() } }
                .tint(Color.primary)
                .accessibilityIdentifier("listButton")
        }
        ToolbarSpacer(.fixed, placement: .topBarLeading)
        if let main = app.main {
            ToolbarItem(placement: .topBarLeading) {
                let here = window.open == main
                Button { withAnimation(.smooth) { window.showMain() } } label: {
                    Text(main.name).lineLimit(1).fontWeight(here ? .semibold : .regular).padding(.horizontal, 6)
                }
                .tint(here ? app.preferences.theme.accent.ink.colour : .primary)
                .accessibilityAddTraits(here ? .isSelected : [])
                .accessibilityIdentifier("mainButton")
            }
        }
        ToolbarItem(placement: .topBarLeading) { OverviewButton(app: app, window: window) }
        ToolbarSpacer(.fixed, placement: .topBarLeading)
        ToolbarItem(placement: .topBarLeading) {
            Button("Settings", systemImage: "gearshape") { window.showSettings() }
                .tint(Color.primary)
                .accessibilityIdentifier("settingsButton")
        }
    }
}

private struct OverviewButton: View {
    let app: AppModel
    let window: WindowModel

    var body: some View {
        let here = window.overviewIsOpen
        let count = app.waitingCount
        Button { withAnimation(.smooth) { window.showOverview() } } label: {
            HStack(spacing: 6) {
                Text("Overview").fontWeight(here ? .semibold : .regular)
                if count > 0 {
                    Text(count, format: .number)
                        .font(.footnote.weight(.bold).monospacedDigit())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.orange, in: .capsule)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 6)
            .animation(.smooth, value: count)
        }
        .tint(here ? app.preferences.theme.accent.ink.colour : .primary)
        .accessibilityLabel(count == 0 ? "Overview" : "Overview, \(count) wait for you")
        .accessibilityAddTraits(here ? .isSelected : [])
        .accessibilityIdentifier("overviewButton")
    }
}
