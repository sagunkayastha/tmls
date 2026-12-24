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
    /// The folder with the files of the user's day, if this host has one. Optional: hosts saved
    /// before it existed must still load
    var dayFolder: String?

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
    /// The user's day as last read; it stays when the connection is gone
    private(set) var day: Home?
    private(set) var dayProblem: String?

    @ObservationIgnored private(set) var link: HostLink?
    @ObservationIgnored private unowned let app: AppModel
    /// Calls from an older link are ignored
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var front: String?

    init(address: HostAddress, app: AppModel) {
        id = address.id
        self.address = address
        self.app = app
    }

    var label: String { address.label }

    /// A host key nobody has accepted yet
    var newKey: (key: String, fingerprint: String)? {
        if case let .stopped(reason) = state, case let .hostKeyUnknown(key, fingerprint) = reason { (key, fingerprint) } else { nil }
    }

    /// What is wrong, in words for the user; nil when the list is good
    var problem: (title: String, detail: String)? {
        switch state {
        case .online, .connecting: nil
        case let .noList(detail): ("No list", detail.isEmpty ? "The host does not say what runs on it." : detail)
        case let .offline(detail): ("Offline, trying again", detail)
        case let .stopped(reason): reason.words
        }
    }

    func connect() {
        close()
        guard let login = app.login(for: address) else { return }
        state = .connecting
        let link = HostLink.start(login: login, listener: HostEvents(model: self, generation: generation))
        link.setFront(name: front)
        self.link = link
    }

    func close() {
        generation += 1
        link?.close()
        link = nil
    }

    func change(to address: HostAddress) {
        guard address != self.address else { return }
        let sameHost = (address.host, address.port, address.user, address.second)
            == (self.address.host, self.address.port, self.address.user, self.address.second)
        if address.dayFolder != self.address.dayFolder { (day, dayProblem) = (nil, nil) }
        self.address = address
        if !sameHost {
            sessions = []
            connect()
        }
    }

    func trust(_ key: String) {
        app.setHostKey(key, for: address)
        connect()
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

    func readDay() async {
        guard state == .online, let link, let folder = address.dayFolder else { return }
        do {
            let read = try await link.home(folder: folder)
            // Not when the folder was changed meanwhile
            if folder == address.dayFolder { (day, dayProblem) = (read, nil) }
        } catch ActError.BadInput {
            dayProblem = "the day folder is not a path. Use one like /srv/day or ~/day."
        } catch {
            dayProblem = (error as? ActError)?.words ?? error.localizedDescription
        }
    }

    func setActive(_ active: Bool) { link?.setActive(active: active) }

    func setFront(_ name: String?) {
        guard name != front else { return }
        front = name
        link?.setFront(name: name)
    }

    // MARK: from the link

    fileprivate func logged(_ line: String) { app.log.add(line) }

    fileprivate func changed(_ generation: Int, to state: HostState) {
        guard generation == self.generation else { return }
        self.state = state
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
