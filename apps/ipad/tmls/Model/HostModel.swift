import Foundation
import Observation

struct HostAddress: Codable, Equatable, Identifiable {
    var id = UUID()
    /// What the app calls it; empty means its address
    var name = ""
    var host = ""
    /// Another address of the same computer, for away from home. Same port, same host key
    var second: String?
    var port: UInt16 = 22
    var user = ""
    /// The host that passes the connection on when neither address answers
    var through: UUID?

    var label: String { name.isEmpty ? host : name }
    /// Host keys belong to a host and port, as in known_hosts
    var keyID: String { "[\(host.lowercased())]:\(port)" }
}

/// One host: its connection's state and its sessions, which keep their identity from one list to
/// the next.
@MainActor @Observable
final class HostModel: Identifiable {
    nonisolated let id: UUID
    private(set) var address: HostAddress
    private(set) var state = HostState.connecting
    private(set) var sessions: [SessionModel] = []
    @ObservationIgnored private(set) var link: HostLink?
    @ObservationIgnored private unowned let app: AppModel
    /// Calls from an older link are ignored
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var front: String?
    /// The sessions whose replies are read as Claude writes them, and by how many views
    @ObservationIgnored private var along: [String: Int] = [:]

    init(address: HostAddress, app: AppModel) {
        id = address.id
        self.address = address
        self.app = app
        ownName = UserDefaults.standard.dictionary(forKey: "hostNames")?["\(id)"] as? String
    }

    private func askName() {
        guard let link else { return }
        Task {
            guard let name = try? await link.hostName(), !name.isEmpty, name != ownName, self.link === link else { return }
            ownName = name
            var names = UserDefaults.standard.dictionary(forKey: "hostNames") ?? [:]
            names["\(id)"] = name
            UserDefaults.standard.set(names, forKey: "hostNames")
        }
    }

    /// For the settings only: it may be the address
    var label: String { address.label }
    /// Everywhere else: the name the user gave it, or the one it gives itself. Never its address.
    var shortName: String {
        if !address.name.isEmpty { address.name } else if let ownName { ownName } else { "the computer" }
    }
    /// What it calls itself, as last heard
    private(set) var ownName: String?
    /// Beside a session: nothing while all sessions are on one computer
    var nameInLists: String? { app.hosts.count { !$0.sessions.isEmpty } > 1 ? shortName : nil }

    /// A host key nobody has accepted yet
    var newKey: (key: String, fingerprint: String)? {
        if case let .stopped(reason) = state, case let .hostKeyUnknown(key, fingerprint) = reason { (key, fingerprint) } else { nil }
    }

    /// Why it was offline, until it is online again
    private var lost: String?
    /// Its sessions are only what was last heard
    var isOff: Bool { problem != nil }

    /// What is wrong, in words for the user; nil when the list is good
    var problem: (title: String, detail: String)? {
        switch state {
        case .online: nil
        // Still off while it tries again
        case .connecting: lost.map { ("Offline, trying again", $0) }
        case let .noList(detail): ("No list", detail.isEmpty ? "The host does not say what runs on it." : detail)
        case let .offline(detail): ("Offline, trying again", detail)
        case let .stopped(reason): reason.words
        }
    }

    /// In a few words, for the settings
    var status: String {
        if let problem { return problem.title }
        return state == .online ? "Connected, \(sessions.count) \(sessions.count == 1 ? "session" : "sessions")" : "Connecting"
    }

    /// When its list was last there
    private(set) var lastOnline: Date? {
        get {
            access(keyPath: \.lastOnline)
            return (UserDefaults.standard.dictionary(forKey: "lastOnline")?["\(id)"] as? Date)
        }
        set {
            withMutation(keyPath: \.lastOnline) {
                var all = UserDefaults.standard.dictionary(forKey: "lastOnline") ?? [:]
                all["\(id)"] = newValue
                UserDefaults.standard.set(all, forKey: "lastOnline")
            }
        }
    }

    func connect() {
        close()
        guard let login = app.login(for: address) else { return }
        (state, lost) = (.connecting, nil)
        let link = HostLink.start(login: login, listener: HostEvents(model: self, generation: generation))
        link.setFront(name: front)
        link.readAlong(names: Array(along.keys))
        self.link = link
    }

    func close() {
        generation += 1
        link?.close()
        link = nil
    }

    /// A view or an upload can outlive removal. Release our sessions and leave them offline.
    func removed() {
        close()
        state = .stopped(reason: .closed)
        sessions = []
    }

    func change(to address: HostAddress) {
        guard address != self.address else { return }
        let sameHost = (address.host, address.port, address.user, address.second, address.through)
            == (self.address.host, self.address.port, self.address.user, self.address.second, self.address.through)
        self.address = address
        if !sameHost {
            sessions = []
            connect()
            app.wayChanged(through: id)
        }
    }

    func trust(_ key: String) {
        app.setHostKey(key, for: address)
        connect()
        app.wayChanged(through: id)
    }

    /// Not now: the question comes again when the user connects again
    func distrust() {
        state = .stopped(reason: .badInput(detail: "its key is not accepted"))
    }

    func forgetKey() {
        app.setHostKey(nil, for: address)
        connect()
    }

    var hasKey: Bool { app.hasHostKey(for: address) }

    func login() -> Login? { app.login(for: address) }

    func refresh() {
        if case .stopped = state { connect() } else { link?.refresh() }
    }

    func setActive(_ active: Bool) { link?.setActive(active: active) }

    func setFront(_ name: String?) {
        guard name != front else { return }
        front = name
        link?.setFront(name: name)
    }

    func readAlong(_ name: String, _ on: Bool) {
        let count = along[name, default: 0] + (on ? 1 : -1)
        along[name] = count > 0 ? count : nil
        link?.readAlong(names: Array(along.keys))
    }

    // MARK: new sessions

    func places() async throws -> Places {
        guard let link else { throw ActError.NotConnected }
        return try await link.places()
    }

    func folders(in path: String) async throws -> [String] {
        guard let link else { throw ActError.NotConnected }
        return try await link.foldersIn(folder: path)
    }

    /// Ends when the list has it, or after a while without. `message` goes out once Claude has its
    /// message box on the screen.
    func start(in folder: String, name: String, command: [String], message: String) async throws -> SessionID {
        guard let link else { throw ActError.NotConnected }
        let id = SessionID(host: self.id, name: try await link.startSession(folder: folder, name: name, command: command))
        for _ in 0..<50 where app.session(id) == nil { try? await Task.sleep(for: .milliseconds(200)) }
        guard self.link === link else {
            throw ActError.Refused(why: "The connection changed during startup. Check the original computer for \(id.name). No first message was sent.")
        }
        if let session = app.session(id) { session.sendFirst(message) } else if !message.isEmpty { throw ActError.Refused(why: "\(id.name) was started, but it is not in the list yet. The first message was not sent.") }
        return id
    }

    func end(_ name: String) async throws {
        guard let link else { throw ActError.NotConnected }
        try await link.endSession(name: name)
    }

    // MARK: from the link

    fileprivate func logged(_ line: String) { app.log.add(line) }

    fileprivate func changed(_ generation: Int, to state: HostState) {
        guard generation == self.generation else { return }
        let cameUp = state == .online && self.state != .online
        if state == .online || self.state == .online { lastOnline = .now }
        self.state = state
        switch state {
        case let .offline(detail): lost = detail
        case .connecting: break
        default: lost = nil
        }
        if cameUp {
            app.readGroups()
            askName()
        }
    }

    fileprivate func writes(_ generation: Int, _ name: String, _ text: String) {
        guard generation == self.generation else { return }
        sessions.first { $0.row.name == name }?.writes(text)
    }

    fileprivate func listed(_ generation: Int, _ rows: [SessionRow]) {
        guard generation == self.generation else { return }
        let known = Dictionary(sessions.map { ($0.row.name, $0) }, uniquingKeysWith: { first, _ in first })
        let now = rows.map { row in
            if let session = known[row.name] {
                session.update(row)
                return session
            }
            return SessionModel(row: row, host: self)
        }
        if now.map(\.id) != sessions.map(\.id) { sessions = now }
    }
}

/// Background thread to main thread
private final class HostEvents: HostListener, @unchecked Sendable {
    private weak var model: HostModel?
    private let generation: Int

    @MainActor init(model: HostModel, generation: Int) {
        (self.model, self.generation) = (model, generation)
    }

    private func onMain(_ body: @escaping @MainActor (HostModel) -> Void) {
        DispatchQueue.main.async { [weak model] in
            MainActor.assumeIsolated { if let model { body(model) } }
        }
    }

    func log(line: String) { onMain { $0.logged(line) } }
    func state(state: HostState) { onMain { [generation] in $0.changed(generation, to: state) } }
    func sessions(rows: [SessionRow]) { onMain { [generation] in $0.listed(generation, rows) } }
    func writing(name: String, text: String) { onMain { [generation] in $0.writes(generation, name, text) } }
}

extension CloseReason {
    /// Title and explanation for the user
    var words: (title: String, detail: String) {
        switch self {
        case let .hostKeyUnknown(_, fingerprint):
            ("New host", "Its key was never seen on this iPad: \(fingerprint)")
        case let .hostKeyChanged(fingerprint, accepted):
            ("Host key changed", """
                This host shows another key than the one you accepted. Nothing was sent to it. \
                Someone may be in between, or the host was set up again.

                Accepted: \(accepted)
                Now: \(fingerprint)

                If you know why it changed, use Forget host key in the host's settings.
                """)
        case .keyRefused:
            ("Key not accepted", "Add this iPad's public key to ~/.ssh/authorized_keys of that user, then try again.")
        case let .ended(status):
            switch status {
            case 0: ("Detached", "The tmux session was detached or has ended.")
            case 127: ("No tmux", "The host does not find the tmux command.")
            default: ("Not attached", "tmux ended with an error. The session may be gone.")
            }
        case let .badInput(detail): ("Not connected", "Not usable: \(detail).")
        case let .unreachable(detail):
            ("No connection", """
                \(detail)

                If iPadOS asked to find devices on your local network, allow it and try again. \
                The switch is in Settings > Privacy & Security > Local Network.
                """)
        case let .lost(detail): ("Connection lost", detail)
        case .closed: ("Closed", "")
        }
    }
}
