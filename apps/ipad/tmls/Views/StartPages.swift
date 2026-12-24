import SwiftUI

/// The two pages the app starts with: the main session's chat and, one swipe away, the overview.
/// Without a main session there is the overview only.
struct StartPages: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    private enum Page: Hashable { case main, overview }

    var body: some View {
        if let main = app.main {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    MainPage(id: main)
                        .containerRelativeFrame(.horizontal)
                        .id(Page.main)
                    OverviewView()
                        .containerRelativeFrame(.horizontal)
                        .id(Page.overview)
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: page)
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: window.open) { _, open in
                // The keyboard belongs to the chat, and would cover the overview
                if open == nil {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        } else {
            OverviewView()
        }
    }

    /// The window's open session says which page it is, so a swipe, the button, the list and the
    /// keyboard all do the same
    private var page: Binding<Page?> {
        Binding {
            window.open == nil ? .overview : .main
        } set: { page in
            switch page {
            case .main: if window.open == nil { window.showMain() }
            case .overview: if window.open != nil { window.showOverview() }
            case nil: break
            }
        }
    }
}

private struct MainPage: View {
    let id: SessionID
    @Environment(AppModel.self) private var app

    var body: some View {
        if let session = app.session(id) {
            SessionPage(session: session).environment(\.startsWriting, true)
        } else if let host = app.host(id.host) {
            if let problem = host.problem {
                ContentUnavailableView {
                    Label(problem.title, systemImage: "wifi.exclamationmark")
                } description: {
                    Text("\(id.name) is on \(host.label). \(problem.detail)")
                } actions: {
                    Button("Try again") { host.refresh() }
                }
            } else if host.state == .online {
                ContentUnavailableView("\(id.name) does not run", systemImage: "moon.zzz",
                                       description: Text("\(host.label) has no session with this name now. The chat opens when it is back."))
            } else {
                ProgressView("Connecting to \(host.label)").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ContentUnavailableView("No main session", systemImage: "bubble.left",
                                   description: Text("Its host was removed. Choose another under Hosts, Start and overview."))
        }
    }
}
