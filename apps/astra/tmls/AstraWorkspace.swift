import SwiftUI

struct AstraWorkspace: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focusSelection: SessionID?

    var body: some View {
        VStack(spacing: 0) {
            if phase == .background {
                Color(.systemBackground)
            } else {
                controls
                SidePanels {
                    NavigationStack {
                        page
                            .navigationBarTitleDisplayMode(.inline)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: window.open)
                    }
                }
                .clipped()
            }
        }
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button("Agents", systemImage: "sidebar.left") { window.toggleList() }
                .labelStyle(.iconOnly).accessibilityIdentifier("agents")
            Spacer(minLength: 0)
            Button(app.main?.name ?? "Main") { window.showMain() }
                .accessibilityIdentifier("mainChat")
            Button { window.showPage(.overview) } label: {
                HStack(spacing: 5) {
                    Text("Overview")
                    if app.waitingCount > 0 {
                        Text("\(app.waitingCount)").font(.caption.bold()).monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Color.orange.opacity(0.24), in: .capsule)
                    }
                }
            }
            .accessibilityIdentifier("astraHome")
            Spacer(minLength: 0)
            Menu {
                Button("Inbox", systemImage: "tray.full") { window.showPage(.inbox) }
                Button("Focus", systemImage: "scope") {
                    focusSelection = window.open
                    window.showPage(.focus)
                }
                Button("Settings", systemImage: "gear") { window.showsHosts = true }
            } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("More")
            Button("Chat files", systemImage: "sidebar.right") { window.toggleFiles() }
                .labelStyle(.iconOnly).disabled(app.session(window.open) == nil)
        }
        .buttonStyle(.glass).lineLimit(1)
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    @ViewBuilder private var page: some View {
        @Bindable var window = window
        if let id = window.open {
            PageOrReason(id: id).id(id)
        } else if app.hosts.isEmpty || window.page == .inbox {
            AstraHome()
        } else if window.page == .focus {
            SessionDeck(focus: true, selected: $focusSelection)
        } else {
            VStack(spacing: 8) {
                Picker("View", selection: $window.showsBoard) {
                    Text("Overview").tag(false)
                    Text("Board").tag(true)
                }
                .pickerStyle(.segmented).frame(maxWidth: 420).padding(.horizontal)
                if window.showsBoard {
                    SessionDeck(focus: false, selected: $focusSelection)
                } else {
                    OverviewView()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}
