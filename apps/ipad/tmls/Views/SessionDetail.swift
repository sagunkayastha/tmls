import SwiftUI

/// One open session, as chat or as terminal: the same in every look
struct SessionDetail: View {
    let session: SessionModel
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        let pane = window.pane(of: session)
        Group {
            switch pane {
            case .chat: ChatPane(session: session)
            case .terminal: TerminalPane(session: session)
            }
        }
        .navigationTitle(session.row.name)
        .navigationSubtitle(session.subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let next = app.nextQuestion(after: session.id) {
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
            if session.hasChat {
                ToolbarItem(placement: .topBarTrailing) {
                    Picker("Show", selection: Binding(
                        get: { pane },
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
        }
    }
}
