import Foundation
import Observation

/// What the first screen asks for, the accepted host keys, this iPad's key and the open terminal.
@MainActor @Observable
final class AppModel {
    var host: String { didSet { save(host, "host") } }
    var port: String { didSet { save(port, "port") } }
    var user: String { didSet { save(user, "user") } }
    var session: String { didSet { save(session, "session") } }
    private(set) var publicKey: String?
    private(set) var keyProblem: String?
    private(set) var hostKeys: [String: String]
    private(set) var terminal: TerminalModel?
    let log = AppLog()

    private var privateKey: String?
    private let defaults = UserDefaults.standard

    init() {
        host = defaults.string(forKey: "host") ?? ""
        port = defaults.string(forKey: "port") ?? "22"
        user = defaults.string(forKey: "user") ?? ""
        session = defaults.string(forKey: "session") ?? ""
        hostKeys = defaults.dictionary(forKey: "hostKeys") as? [String: String] ?? [:]
        loadKey()
    }

    private func save(_ value: String, _ name: String) {
        defaults.set(value, forKey: name)
    }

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
    }

    private var cleanHost: String { host.trimmingCharacters(in: .whitespaces) }
    /// Host keys belong to a host and port, as in known_hosts
    private var hostID: String { "[\(cleanHost.lowercased())]:\(portNumber ?? 0)" }
    private var portNumber: UInt16? { UInt16(port.trimmingCharacters(in: .whitespaces)).flatMap { $0 == 0 ? nil : $0 } }

    var hasAcceptedKey: Bool { hostKeys[hostID] != nil }
    var canAttach: Bool {
        privateKey != nil && portNumber != nil && !cleanHost.isEmpty
            && !user.trimmingCharacters(in: .whitespaces).isEmpty && !session.isEmpty
    }

    func attach() {
        guard let privateKey, let portNumber, canAttach else { return }
        let id = hostID
        let target = Target(host: cleanHost, port: portNumber, user: user.trimmingCharacters(in: .whitespaces),
                            session: session, privateKey: privateKey, hostKey: hostKeys[id])
        terminal = TerminalModel(target: target, log: log) { [weak self] key in
            self?.setHostKey(key, for: id)
        }
    }

    func leave() {
        terminal?.end()
        terminal = nil
    }

    func forgetHostKey() {
        setHostKey(nil, for: hostID)
        log.add("saved host key forgotten")
    }

    private func setHostKey(_ key: String?, for id: String) {
        hostKeys[id] = key
        defaults.set(hostKeys, forKey: "hostKeys")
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
