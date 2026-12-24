import SwiftUI

private enum AstraLayout: String, CaseIterable {
    case split = "Split"
    case board = "Board"
    case focus = "Focus"

    var symbol: String {
        switch self {
        case .split: "sidebar.left"
        case .board: "square.grid.2x2"
        case .focus: "scope"
        }
    }
}

struct AstraWorkspace: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focusSelection: SessionID?
    @SceneStorage("astra.layout") private var layout = AstraLayout.split.rawValue

    private var look: AstraLayout { AstraLayout(rawValue: layout) ?? .split }

    var body: some View {
        @Bindable var window = window
        Group {
            if phase == .background {
                Color(.systemBackground)
            } else if look == .split {
                NavigationSplitView(columnVisibility: $window.columns,
                                    preferredCompactColumn: $window.compactColumn) {
                    AstraRail()
                        .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 440)
                } detail: {
                    workspace
                }
            } else {
                workspace
            }
        }
        .onChange(of: window.open) { _, id in
            if let id {
                window.compactColumn = .detail
                if look == .focus { focusSelection = id }
            }
        }
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
    }

    private var workspace: some View {
        NavigationStack {
            Group {
                if let session = app.session(window.open) {
                    AstraConversation(session: session).id(session.id).transition(.opacity)
                } else if look == .split || app.hosts.isEmpty {
                    AstraHome()
                } else {
                    SessionDeck(focus: look == .focus, selected: $focusSelection)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: window.open)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        ForEach(AstraLayout.allCases, id: \.rawValue) { option in
                            Button {
                                if option == .focus { focusSelection = window.open }
                                layout = option.rawValue
                                window.columns = .automatic
                                window.compactColumn = .detail
                            } label: {
                                Label(option.rawValue, systemImage: look == option ? "checkmark" : option.symbol)
                            }
                        }
                        Divider()
                        Button("Hosts", systemImage: "server.rack") { window.showsHosts = true }
                    } label: {
                        Label(look.rawValue, systemImage: look.symbol)
                    }
                    .accessibilityLabel("Layout")
                    .accessibilityIdentifier("astraLayout")
                }
                if app.session(window.open) != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Home", systemImage: "house") { window.showToday() }
                            .accessibilityIdentifier("astraHome")
                    }
                }
            }
        }
    }
}
