import SwiftUI

/// The two pages the app starts with: the main session's chat and, one swipe away, the overview.
/// Without a main session there is the overview only.
struct StartPages: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    private enum Page: Hashable { case main, overview }
    private struct Room: Equatable { let width, inset: CGFloat }

    var body: some View {
        if let main = app.main {
            ScrollViewReader { pages in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        PageOrReason(id: main)
                            .containerRelativeFrame(.horizontal)
                            .id(Page.main)
                        OverviewView()
                            .containerRelativeFrame(.horizontal)
                            .id(Page.overview)
                    }
                    .scrollTargetLayout()
                }
                // Not .paging: it counts in widths and forgets the part that lies under the list
                .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
                .scrollPosition(id: page)
                // The list opens or the iPad turns: the page stays whole, or Approve could be in
                // sight without its command
                .onScrollGeometryChange(for: Room.self) { Room(width: $0.containerSize.width, inset: $0.contentInsets.leading) } action: { _, _ in
                    pages.scrollTo(window.open == nil ? Page.overview : Page.main, anchor: .leading)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: window.open) { _, open in
                    // The keyboard belongs to the chat, and would cover the overview
                    if open == nil {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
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

/// A session, or why it cannot be shown now
struct PageOrReason: View {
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
            ContentUnavailableView("Its host was removed", systemImage: "bubble.left",
                                   description: Text("Choose the main session under Hosts, Start and overview."))
        }
    }
}
