import Foundation
import Observation

/// Everything that is the same in all windows and all looks: this iPad's key, the hosts and their
/// sessions, the log.
@MainActor @Observable
final class AppModel {
    private(set) var hosts: [HostModel] = []
    private(set) var publicKey: String?
    private(set) var keyProblem: String?
    let log = AppLog()
    let preferences = Preferences()
    /// The session whose chat the app opens with
    private(set) var main: SessionID?
    /// The two halves of the overview
    let groups: [GroupModel]

    @ObservationIgnored private var active = true
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var privateKey: String?
    @ObservationIgnored private var hostKeys: [String: String]
    @ObservationIgnored private let defaults = UserDefaults.standard

    init() {
        FileStore.clear()
        hostKeys = defaults.dictionary(forKey: "hostKeys") as? [String: String] ?? [:]
        let start = defaults.data(forKey: "start").flatMap { try? JSONDecoder().decode(Start.self, from: $0) }
        main = start?.main
        // Until the user says otherwise all sessions are in the first half
        let all = GroupSettings(name: "Sessions", sessions: "*")
        groups = [0, 1].map { at in
            let saved = start?.groups ?? [all]
            return GroupModel(id: at, settings: at < saved.count ? saved[at] : GroupSettings())
        }
        loadKey()
        for address in savedAddresses() { add(address) }
        // The first version's host gets its id here: kept, or the start page and the overview,
        // which name hosts by id, lose it at the next start
        if defaults.data(forKey: "hosts") == nil, !hosts.isEmpty { saveAddresses() }
        // Also while a chat is open: its bar shows how much waits
        Task { [weak self] in
            while let self {
                readGroups()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    // MARK: start and overview

    private struct Start: Codable {
        var main: SessionID?
        var groups: [GroupSettings]
    }

    func saveStart(main: SessionID?, groups settings: [GroupSettings]) {
        self.main = main
        for (group, new) in zip(groups, settings) where group.settings != new { group.settings = new }
        defaults.set(try? JSONEncoder().encode(Start(main: main, groups: settings)), forKey: "start")
        // Not with every letter of a name
        reading?.cancel()
        reading = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { self?.readGroups() }
        }
    }

    func readGroups() {
        guard active else { return }
        for group in groups { Task { await group.read(self) } }
    }

    /// The session that speaks for a half. The first half's is else the app's main one.
    func main(of group: GroupModel) -> SessionID? {
        group.settings.main
            ?? sessions.first { $0.row.name.lowercased() == group.name.lowercased() }?.id
            ?? (group.id == 0 ? main : nil)
    }

    /// A main session, or one named after it such as "shop-build" after "shop"
    func isImportant(_ id: SessionID) -> Bool {
        let name = id.name.lowercased()
        return ([main] + groups.map { main(of: $0) }).compactMap { $0?.name.lowercased() }
            .contains { name == $0 || name.hasPrefix($0 + "-") }
    }

    /// The first half that names the session
    func group(of session: SessionModel) -> GroupModel? { groups.first { $0.has(session.row.name) } }

    /// Waiting sessions that are in neither half
    var waitingElsewhere: [SessionModel] { waiting.filter { group(of: $0) == nil } }

    // MARK: key

    /// The key is made once and stays in the Keychain. A Keychain error is shown, never answered
    /// with a new key: that would lock the user out of their hosts without a word.
    func loadKey() {
        keyProblem = nil
        do {
            if let stored = try KeyStore.load() {
                (privateKey, publicKey) = (stored.privateKey, stored.publicKey)
                log.add("key loaded from the Keychain")
            } else {
                let made = try generateKey(comment: "tmls-ipad")
                try KeyStore.save(StoredKey(privateKey: made.privateKey, publicKey: made.publicKey))
                (privateKey, publicKey) = (made.privateKey, made.publicKey)
                log.add("new key made and kept in the Keychain")
            }
        } catch {
            keyProblem = error.localizedDescription
            log.add("key problem: \(error.localizedDescription)")
        }
        for host in hosts { host.connect() }
    }

    // MARK: hosts

    private func savedAddresses() -> [HostAddress] {
        if let data = defaults.data(forKey: "hosts"), let saved = try? JSONDecoder().decode([HostAddress].self, from: data) {
            return saved
        }
        // The first version knew one host
        guard let host = defaults.string(forKey: "host"), let user = defaults.string(forKey: "user"),
              !host.isEmpty, !user.isEmpty else { return [] }
        return [HostAddress(name: "", host: host, port: UInt16(defaults.string(forKey: "port") ?? "") ?? 22, user: user)]
    }

    private func saveAddresses() {
        defaults.set(try? JSONEncoder().encode(hosts.map(\.address)), forKey: "hosts")
    }

    private func add(_ address: HostAddress) {
        let host = HostModel(address: address, app: self)
        hosts.append(host)
        host.connect()
    }

    /// Adds a host, or changes the one with the same id
    func save(_ address: HostAddress) {
        if let host = hosts.first(where: { $0.id == address.id }) {
            host.change(to: address)
        } else {
            add(address)
        }
        saveAddresses()
    }

    func remove(_ host: HostModel) {
        host.removed()
        hosts.removeAll { $0 === host }
        saveAddresses()
        wayChanged(through: host.id)
    }

    /// What is not connected and goes through this host tries again with what is known of it now
    func wayChanged(through id: UUID) {
        for host in hosts where host.address.through == id && host.state != .online { host.connect() }
    }

    func login(for address: HostAddress) -> Login? {
        guard let privateKey else { return nil }
        let jump = hosts.first { $0.id == address.through && $0.id != address.id }?.address
        return Login(host: address.host, second: address.second, port: address.port, user: address.user,
                     privateKey: privateKey, hostKey: hostKeys[address.keyID],
                     through: jump.map {
                         Jump(host: $0.host, second: $0.second, port: $0.port, user: $0.user, hostKey: hostKeys[$0.keyID])
                     })
    }

    func hasHostKey(for address: HostAddress) -> Bool { hostKeys[address.keyID] != nil }

    func setHostKey(_ key: String?, for address: HostAddress) {
        hostKeys[address.keyID] = key
        defaults.set(hostKeys, forKey: "hostKeys")
        log.add(key == nil ? "saved host key forgotten" : "host key accepted by the user")
    }

    func host(_ id: UUID) -> HostModel? { hosts.first { $0.id == id } }

    // MARK: sessions

    var sessions: [SessionModel] { hosts.flatMap(\.sessions) }

    func session(_ id: SessionID?) -> SessionModel? {
        guard let id else { return nil }
        return hosts.first { $0.id == id.host }?.sessions.first { $0.id == id }
    }

    /// By its name alone, first on `host`
    func session(named name: String, near host: UUID?) -> SessionModel? {
        let found = sessions.filter { $0.row.name == name }
        return found.first { $0.id.host == host } ?? found.first
    }

    enum LinkTarget {
        case session(SessionID)
        /// Connected, and not in its list
        case notListed(HostModel)
        /// Not known yet; the words are for when it stays so. A first connection can take a while,
        /// one that has already failed gets less time.
        case notYet(String, first: Bool)
        case unknown(String)
    }

    /// The session a link means. Its computer goes by the name the user gave it, else by its own.
    func target(of link: SessionLink) -> LinkTarget {
        let same = { (name: String) in name.compare(link.host, options: .caseInsensitive) == .orderedSame }
        var named = hosts.filter { same($0.address.name) }
        if named.isEmpty { named = hosts.filter { $0.ownName.map(same) ?? false } }
        let found = named.flatMap(\.sessions).filter { $0.row.name == link.name }
        if let only = found.first, found.count == 1 { return .session(only.id) }
        if found.count > 1 { return .unknown("More than one computer is called “\(link.host)”.") }
        guard !named.isEmpty else {
            let words = "There is no computer “\(link.host)” in this app."
            // One that has not said its own name yet
            return hosts.contains { $0.ownName == nil && !$0.isOff } ? .notYet(words, first: true) : .unknown(words)
        }
        if let away = named.first(where: { $0.state != .online }) {
            return .notYet("\(away.shortName) is not connected, and “\(link.name)” is not among its last known sessions.", first: !away.isOff)
        }
        return .notListed(named[0])
    }

    /// The sessions that wait for the user, in the order of the list
    var waiting: [SessionModel] { sessions.filter(\.waits) }

    /// The next one after `id` that waits, round and round
    func nextQuestion(after id: SessionID?) -> SessionModel? {
        let all = sessions
        let start = all.firstIndex { $0.id == id }.map { $0 + 1 } ?? 0
        return (all[start...] + all[..<start]).first { $0.waits && $0.id != id }
    }

    /// The host with a key the user has to look at
    var hostToTrust: HostModel? { hosts.first { $0.newKey != nil } }

    func setFront(_ id: SessionID?) {
        for host in hosts { host.setFront(id?.host == host.id ? id?.name : nil) }
    }

    func setActive(_ active: Bool) {
        self.active = active
        log.add(active ? "app in front" : "app left")
        for host in hosts { host.setActive(active) }
        readGroups()
    }

    func refresh() {
        readGroups()
        for host in hosts { host.refresh() }
    }
}

/// Steps and errors, on this iPad only and gone when the app ends. No host, user, session name,
/// key or terminal text goes in here.
@MainActor @Observable
final class AppLog {
    struct Line: Identifiable {
        let id: Int
        let time: Date
        let text: String
    }

    private(set) var lines: [Line] = []
    private var count = 0

    func add(_ text: String) {
        count += 1
        lines.append(Line(id: count, time: .now, text: text))
        if lines.count > 500 { lines.removeFirst(100) }
    }

    var text: String {
        lines.map { "\($0.time.formatted(date: .omitted, time: .standard)) \($0.text)" }.joined(separator: "\n")
    }
}
