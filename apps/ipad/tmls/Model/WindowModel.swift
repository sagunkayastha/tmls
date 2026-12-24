import Observation
import SwiftUI

/// What belongs to one window: the open session, chat or terminal, how far it is scrolled, its
/// terminals. The look only decides how this is drawn.
@MainActor @Observable
final class WindowModel {
    enum Pane: String, CaseIterable { case chat, terminal }

    /// The open session; nil is the overview
    var open: SessionID? { didSet { if open != oldValue { opened() } } }
    var columns = NavigationSplitViewVisibility.automatic
    /// Where there is room for one column only
    var compactColumn = NavigationSplitViewColumn.sidebar
    var showsHosts = false
    /// The lowest block in sight, for each chat
    var places: [SessionID: String] = [:]
    private var panes: [SessionID: Pane] = [:]
    private var terminals: [SessionID: TerminalModel] = [:]
    @ObservationIgnored private var recent: [SessionID] = []
    @ObservationIgnored let app: AppModel

    init(app: AppModel) { self.app = app }

    /// A window shows this many sessions' terminals without attaching anew
    private static let keptTerminals = 3

    func pane(of session: SessionModel) -> Pane {
        session.hasChat ? panes[session.id] ?? .chat : .terminal
    }

    func show(_ pane: Pane, of session: SessionModel) { panes[session.id] = pane }

    private func opened() { app.setFront(open) }

    /// The first page
    func showMain() {
        open = app.main
        compactColumn = .detail
    }

    /// The second page
    func showOverview() {
        open = nil
        compactColumn = .detail
    }

    /// To the other page; from any other session to the overview
    func turn() { if open == nil { showMain() } else { showOverview() } }

    /// To the next session that waits
    func nextQuestion() {
        guard let next = app.nextQuestion(after: open) else { return }
        panes[next.id] = nil
        open = next.id
    }

    func terminal(of session: SessionModel) -> TerminalModel? { terminals[session.id] }

    /// Attaches to the session, or takes the terminal that is still attached
    func attach(_ session: SessionModel) {
        recent.removeAll { $0 == session.id }
        recent.append(session.id)
        if terminals[session.id] == nil, let target = session.terminalTarget() {
            terminals[session.id] = TerminalModel(target: target, log: app.log)
        }
        while recent.count > Self.keptTerminals {
            terminals.removeValue(forKey: recent.removeFirst())?.end()
        }
    }

    /// Attaches anew, with the host's address and key as they are now
    func attachAgain(_ session: SessionModel) {
        terminals.removeValue(forKey: session.id)?.end()
        attach(session)
    }

    func sceneChanged(active: Bool) {
        for terminal in terminals.values { terminal.sceneChanged(active: active) }
        if active { app.setFront(open) }
    }

    func close() {
        for terminal in terminals.values { terminal.end() }
        terminals = [:]
        recent = []
    }
}
