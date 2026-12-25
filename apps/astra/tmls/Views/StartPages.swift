import SwiftUI

/// A session, or why it cannot be shown now
struct PageOrReason: View {
    let id: SessionID
    @Environment(AppModel.self) private var app

    var body: some View {
        if let session = app.session(id) {
            AstraConversation(session: session)
        } else if let host = app.host(id.host) {
            if let problem = host.problem {
                ContentUnavailableView {
                    Label(problem.title, systemImage: "wifi.exclamationmark")
                } description: {
                    Text("Check the connection in Settings to reopen \(id.name).")
                } actions: {
                    Button("Try again") { host.refresh() }
                }
            } else if host.state == .online {
                ContentUnavailableView("\(id.name) does not run", systemImage: "moon.zzz",
                                       description: Text("The computer has no session with this name now. The chat opens when it is back."))
            } else {
                ProgressView("Connecting to the computer").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ContentUnavailableView("Its host was removed", systemImage: "bubble.left",
                                   description: Text("Choose the main session in Settings under Start and overview."))
        }
    }
}
