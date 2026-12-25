import Observation
import SwiftUI

/// What belongs to one window: the open session, chat or terminal, how far it is scrolled, its
/// terminals. The look only decides how this is drawn.
@MainActor @Observable
final class WindowModel {
    enum Pane: String, CaseIterable { case chat, terminal }

    /// How the same sessions are shown
    enum Look: String, CaseIterable {
        case split, questions

        var title: String {
            switch self {
            case .split: "List and chat"
            case .questions: "One question at a time"
            }
        }

        var symbol: String {
            switch self {
            case .split: "sidebar.left"
            case .questions: "rectangle.stack"
            }
        }
    }

    /// The open session; nil is the overview
    var open: SessionID? { didSet { if open != oldValue { opened() } } }
    var columns = NavigationSplitViewVisibility.automatic
    /// Where there is room for one column only
    var compactColumn = NavigationSplitViewColumn.sidebar
    var showsHosts = false
    private(set) var look = Look(rawValue: UserDefaults.standard.string(forKey: "look") ?? "") ?? .split
    /// The card in front in the look with one question at a time
    var front: SessionID?
    /// Cards put off, the first of them longest ago
    private var later: [SessionID] = []
    /// What was open before the change to that look, whose first page has nothing open
    @ObservationIgnored private var openBefore: SessionID?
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

    // MARK: look

    /// The app starts with the last one chosen. The way back leads to the session that was open;
    /// drafts, places and terminals are not the look's, so they stay.
    func show(_ new: Look) {
        guard new != look else { return }
        switch new {
        case .questions:
            openBefore = open
            // Its card comes first if it has one
            if let open { front = open }
            open = nil
        case .split:
            if open == nil { open = openBefore }
            compactColumn = .detail
        }
        look = new
        UserDefaults.standard.set(new.rawValue, forKey: "look")
    }

    /// Sessions with something for the user: questions, then errors, then what is done; the ones
    /// put off at the end. A question in front stays there until it is answered or put off.
    var pile: [SessionModel] {
        let order: [SessionState] = [.waiting, .error, .done]
        let due = app.sessions.filter { order.contains($0.row.state) || $0.isAnswering }
        let rank = { (session: SessionModel) in
            self.later.firstIndex(of: session.id).map { 10 + $0 } ?? order.firstIndex(of: session.row.state) ?? 0
        }
        var pile = due.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        if let at = pile.firstIndex(where: { $0.id == front }), at > 0, pile[at].row.state == .waiting || pile[at].isAnswering {
            pile.insert(pile.remove(at: at), at: 0)
        }
        return pile
    }

    func putOff(_ id: SessionID) {
        later.removeAll { $0 == id }
        later.append(id)
        if front == id { front = nil }
    }

    /// A session that has gone on is new when it asks again
    func forgetLater() {
        let due = Set(pile.map(\.id))
        if !later.allSatisfy(due.contains) { later.removeAll { !due.contains($0) } }
    }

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
