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

    @ObservationIgnored private var privateKey: String?
    @ObservationIgnored private var hostKeys: [String: String]
    @ObservationIgnored private let defaults = UserDefaults.standard

    init() {
        hostKeys = defaults.dictionary(forKey: "hostKeys") as? [String: String] ?? [:]
        loadKey()
        for address in savedAddresses() { add(address) }
    }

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
        host.close()
        hosts.removeAll { $0 === host }
        saveAddresses()
    }

    func login(for address: HostAddress) -> Login? {
        guard let privateKey else { return nil }
        return Login(host: address.host, second: address.second, port: address.port, user: address.user,
                     privateKey: privateKey, hostKey: hostKeys[address.keyID])
    }

    func hasHostKey(for address: HostAddress) -> Bool { hostKeys[address.keyID] != nil }

    func setHostKey(_ key: String?, for address: HostAddress) {
        hostKeys[address.keyID] = key
        defaults.set(hostKeys, forKey: "hostKeys")
        log.add(key == nil ? "saved host key forgotten" : "host key accepted by the user")
    }

    // MARK: sessions

    var sessions: [SessionModel] { hosts.flatMap(\.sessions) }

    func session(_ id: SessionID?) -> SessionModel? {
        guard let id else { return nil }
        return hosts.first { $0.id == id.host }?.sessions.first { $0.id == id }
    }

    /// The sessions that wait for the user, in the order of the list
    var waiting: [SessionModel] { sessions.filter { $0.row.state == .waiting } }

    /// The next one after `id` that waits, round and round
    func nextQuestion(after id: SessionID?) -> SessionModel? {
        let all = sessions
        let start = all.firstIndex { $0.id == id }.map { $0 + 1 } ?? 0
        return (all[start...] + all[..<start]).first { $0.row.state == .waiting && $0.id != id }
    }

    /// The host with a key the user has to look at
    var hostToTrust: HostModel? { hosts.first { $0.newKey != nil } }

    func setFront(_ id: SessionID?) {
        for host in hosts { host.setFront(id?.host == host.id ? id?.name : nil) }
    }

    func setActive(_ active: Bool) {
        log.add(active ? "app in front" : "app left")
        for host in hosts { host.setActive(active) }
    }

    func refresh() {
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
