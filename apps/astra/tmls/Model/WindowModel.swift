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

    /// The open session; nil is the overview
    var open: SessionID? { didSet { if open != oldValue { opened() } } }
    enum Page { case overview, inbox, focus }
    var page = Page.overview
    /// The board instead of the two halves; the app starts with the last choice
    var showsBoard = UserDefaults.standard.bool(forKey: "board") {
        didSet { UserDefaults.standard.set(showsBoard, forKey: "board") }
    }
    var tab = Tab.main
    /// The panels at the sides
    var showsList = false
    var showsFiles = false
    var filesFill = false
    /// What is open in the files panel, on top of its list
    var stops: [FileStop] = []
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

    private func opened() {
        app.setFront(open)
        showsList = false
        closeFiles()
    }

    func showChat(_ id: SessionID) {
        showsList = false
        closeFiles()
        panes[id] = nil
        open = id
    }

    func showPage(_ page: Page) {
        showsList = false
        closeFiles()
        open = nil
        self.page = page
    }

    func toggleList() {
        closeFiles()
        showsList.toggle()
    }

    func toggleFiles() {
        guard app.session(open) != nil else { return }
        showsList = false
        if showsFiles { closeFiles() } else { showsFiles = true }
    }

    // MARK: files

    /// Opens a file that a text names, beside the session it belongs to
    func openFile(_ path: String, of session: SessionID? = nil) {
        if let session { open = session }
        stops = [.named(path)]
        (showsFiles, showsList) = (true, false)
    }

    func closeFiles() {
        showsFiles = false
        filesFill = false
        stops = []
    }

    func showMain() {
        if let id = app.main { showChat(id) } else { showsHosts = true }
    }

    /// Preserve any draft. Nothing leaves the message box until Send.
    func talk(to id: SessionID, about text: String) {
        guard let session = app.session(id) else { return }
        if session.draft != text && !session.draft.hasSuffix("\n" + text) {
            session.draft = session.draft.isEmpty ? text : session.draft + "\n" + text
        }
        showChat(id)
    }

    /// To the next session that waits
    func nextQuestion() {
        guard let next = app.nextQuestion(after: open) else { return }
        showChat(next.id)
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
