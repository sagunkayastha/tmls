import SwiftUI

/// Beside the list: the two start pages, or another session
struct DetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        let session = app.session(window.open)
        let onMain = window.open != nil && window.open == app.main
        Group {
            if let session, !onMain {
                SessionPage(session: session).id(session.id)
            } else {
                StartPages()
            }
        }
        .navigationTitle(session?.row.name ?? (onMain ? app.main?.name : nil) ?? "Overview")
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
        ToolbarItem(placement: .topBarLeading) { LookMenu(window: window) }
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
                .tint(.primary)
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
                // By itself it takes the whole bar
                .frame(width: 120)
            }
        }
        // Always the last one, so the way there and the way back are in the same place. The other
        // look has the way back on the left.
        if window.look == .split, window.open != nil || app.main != nil {
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) { TurnButton(app: app, window: window) }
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
            Label("Look", systemImage: "square.on.square")
        }
        .tint(.primary)
        .accessibilityIdentifier("look")
    }
}

/// To the overview, with how much waits there, or back to the main session
private struct TurnButton: View {
    let app: AppModel
    let window: WindowModel

    var body: some View {
        let toMain = window.open == nil
        let count = toMain ? 0 : app.waitingCount(besides: window.open)
        Button { withAnimation(.smooth) { window.turn() } } label: {
            HStack(spacing: 6) {
                Image(systemName: toMain ? "bubble.left" : "rectangle.split.2x1")
                if toMain, let main = app.main { Text(main.name).lineLimit(1) }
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
            .padding(.horizontal, 4)
            .animation(.smooth, value: count)
        }
        .tint(.primary)
        .accessibilityLabel(toMain ? "Back to \(app.main?.name ?? "")" : count == 0 ? "Overview" : "Overview, \(count) wait for you")
        .accessibilityIdentifier("turn")
    }
}
