import Observation
import SwiftUI

/// What belongs to one window: the open session, chat or terminal, how far it is scrolled, its
/// terminals. The look only decides how this is drawn.
@MainActor @Observable
final class WindowModel {
    enum Pane: String, CaseIterable { case chat, terminal }

    /// Which sessions the list and the board show
    enum Tab: CaseIterable {
        case main, all, waiting

        var title: String {
            switch self {
            case .main: "Main"
            case .all: "All"
            case .waiting: "Waiting"
            }
        }
    }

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
    /// The overview over the cards of the other look; in the first look nothing open is the overview
    private(set) var overviewOnTop = false
    /// The board instead of the two halves; the app starts with the last choice
    var showsBoard = UserDefaults.standard.bool(forKey: "board") {
        didSet { UserDefaults.standard.set(showsBoard, forKey: "board") }
    }
    /// What the user chose over the list or the board, until the app ends
    var chosenTab: Tab?
    /// Swap in the opening transaction so the detail never gets two insets in a narrow window.
    var showsList = false {
        didSet {
            if showsList && showsFiles {
                if fitsBoth { filesFill = false } else { closeFiles() }
            }
        }
    }
    /// The panels stand beside the chat, not over it
    @ObservationIgnored var columns = false
    @ObservationIgnored var fitsBoth = false
    /// Hide Keyboard can leave a compact keyboard inset on the current chat.
    var compactKeyboardFor: SessionID?
    var showsFiles = false {
        didSet { if showsFiles && !fitsBoth && showsList { showsList = false } }
    }
    var filesFill = false
    /// What is open in the files panel, on top of its list
    var stops: [FileStop] = []
    var showsSettings = false
    var showsNew = false
    /// The session the user is asked about before it ends
    var ending: SessionID? {
        didSet { if let ending { endTarget = app.session(ending) } }
    }
    @ObservationIgnored private(set) weak var endTarget: SessionModel?
    /// A link from outside that is not followed yet
    var link: SessionLink?
    /// Why a link led nowhere, and the link if it is worth another try
    var linkNotice: (words: String, again: SessionLink?)?
    var settingsPage = SettingsView.Page.look
    private(set) var look = Look(rawValue: UserDefaults.standard.string(forKey: "look") ?? "") ?? .split
    /// The card in front in the look with one question at a time
    var front: SessionID?
    /// Cards put off, the first of them longest ago
    private var later: [SessionID] = []
    /// What was open before the change to that look, whose first page has nothing open
    @ObservationIgnored private var openBefore: SessionID?
    /// The lowest block in sight, for each chat the user has scrolled up
    var places: [SessionID: String] = [:]
    /// From which block on a chat is laid out, when that is not the last few
    var firstShown: [SessionID: String] = [:]
    /// Chats the user has left further up than their end
    var scrolledUp: Set<SessionID> = []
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

    private func opened() {
        compactKeyboardFor = nil
        app.setFront(open)
        // The files are the session's
        stops = []
        leaveList()
        if open == nil { closeFiles() } else { overviewOnTop = false }
    }

    func showSettings(_ page: SettingsView.Page? = nil) {
        if let page { settingsPage = page }
        showsSettings = true
    }

    // MARK: tabs

    /// The main sessions first, once there are any
    var tab: Tab { chosenTab ?? (app.groups.contains { app.main(of: $0) != nil } ? .main : .all) }

    func sessions(in tab: Tab) -> [SessionModel] {
        switch tab {
        case .main:
            var known = Set<SessionID>()
            return app.groups.compactMap { app.main(of: $0) }.filter { known.insert($0).inserted }.compactMap { app.session($0) }
        case .all: return app.sessions
        case .waiting: return app.waiting
        }
    }

    /// The same by computer. One without sessions has its place too; among what waits only if
    /// something is wrong with it.
    func machines(in tab: Tab) -> [(host: HostModel, sessions: [SessionModel])] {
        app.hosts.map { host in
            (host, tab == .waiting ? host.sessions.filter(\.waits) : host.sessions)
        }
        .filter { host, sessions in tab == .all || !sessions.isEmpty || host.problem != nil }
    }

    /// All whose name, or whose computer's, has the words
    func found(_ words: String) -> [(host: HostModel, sessions: [SessionModel])] {
        app.hosts.map { host in
            (host, host.shortName.localizedStandardContains(words) ? host.sessions
                : host.sessions.filter { $0.row.name.localizedStandardContains(words) })
        }
        .filter { !$0.sessions.isEmpty }
    }

    // MARK: files

    /// Opens a file that a text names, beside the session it belongs to
    func openFile(_ path: String, of session: SessionID? = nil) {
        if let session { open = session }
        stops = [.named(path)]
        showsFiles = true
        leaveList()
    }

    /// Over the chat the list goes when something is chosen; beside it, it stays
    func leaveList() { if !columns { showsList = false } }

    func closeFiles() { (showsFiles, filesFill) = (false, false) }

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
            if open == nil, !overviewOnTop { open = openBefore }
            overviewOnTop = false
        }
        look = new
        leaveList()
        UserDefaults.standard.set(new.rawValue, forKey: "look")
    }

    /// Sessions with something for the user: questions, then errors, then what is done; the ones
    /// put off at the end. A question in front stays there until it is answered or put off.
    var pile: [SessionModel] {
        let order: [SessionState] = [.waiting, .error, .done]
        let due = app.sessions.filter { (order.contains($0.row.state) && ($0.row.state != .waiting || $0.waits)) || $0.isAnswering }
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

    func showMain() {
        open = app.main
        leaveList()
    }

    func showOverview() {
        open = nil
        overviewOnTop = look == .questions
        leaveList()
    }

    /// To a session with something to talk about in its message box. What was there stays.
    func talk(to id: SessionID, about text: String) {
        if let session = app.session(id), !session.draft.contains(text) {
            session.draft = session.draft.isEmpty ? text : session.draft + "\n" + text
            panes[id] = nil
        }
        open = id
    }

    /// Opens the chat a link names, and does nothing else there. After a start the lists take a
    /// moment; if the user goes elsewhere meanwhile, that counts.
    func follow(_ link: SessionLink) async {
        let before = open
        let clock = ContinuousClock()
        let start = clock.now
        var sure: ContinuousClock.Instant?
        while open == before {
            switch app.target(of: link) {
            case let .session(id):
                self.link = nil
                panes[id] = nil
                if filesFill { closeFiles() }
                open = id
                leaveList()
                return
            case let .unknown(words):
                return giveUp(words)
            case let .notListed(host):
                // Perhaps it was started a moment ago
                if let sure {
                    if clock.now > sure { return giveUp("There is no session “\(link.name)” on \(host.shortName).") }
                } else {
                    host.refresh()
                    sure = clock.now + .seconds(3)
                }
            case let .notYet(words, first):
                if clock.now > start + .seconds(first ? 60 : 15) { return giveUp(words, again: link) }
            }
            try? await Task.sleep(for: .milliseconds(200))
            // The link stays for the next try
            if Task.isCancelled { return }
        }
        self.link = nil
    }

    private func giveUp(_ words: String, again: SessionLink? = nil) { (link, linkNotice) = (nil, (words, again)) }

    var overviewIsOpen: Bool { open == nil && (look == .split || overviewOnTop) }

    /// What lies over the cards
    enum Page: Hashable { case overview, session(SessionID) }

    var page: Page? {
        get { open.map(Page.session) ?? (overviewOnTop ? .overview : nil) }
        set {
            switch newValue {
            case let .session(id): open = id
            case .overview: showOverview()
            case nil: (open, overviewOnTop) = (nil, false)
            }
        }
    }

    /// To the overview, or from there to the main session
    func turn() { if overviewIsOpen, app.main != nil { showMain() } else { showOverview() } }

    /// To the next session that waits
    func nextQuestion() {
        guard let next = app.nextQuestion(after: open) else { return }
        panes[next.id] = nil
        open = next.id
    }

    func terminal(of session: SessionModel) -> TerminalModel? {
        guard let terminal = terminals[session.id], terminal.target == session.terminalTarget() else { return nil }
        return terminal
    }

    /// Attaches to the session, or takes the terminal that is still attached
    func attach(_ session: SessionModel) {
        recent.removeAll { $0 == session.id }
        recent.append(session.id)
        if terminal(of: session) == nil {
            terminals.removeValue(forKey: session.id)?.end()
            guard let target = session.terminalTarget() else { return }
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
