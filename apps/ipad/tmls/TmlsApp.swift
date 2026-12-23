import SwiftUI

@main
struct TmlsApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView().environment(model)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            ConnectView()
                .navigationDestination(isPresented: Binding(
                    get: { model.terminal != nil },
                    set: { if !$0 { model.leave() } }
                )) {
                    if let terminal = model.terminal {
                        TerminalScreen(terminal: terminal)
                    }
                }
        }
        .onChange(of: phase) { _, phase in
            model.terminal?.sceneChanged(active: phase == .active)
        }
    }
}
