import Foundation

/// The messages that are not out yet, in a file, so that they are still there when the app comes
/// back. What was going out when the app ended is never sent again by itself.
@MainActor
enum Outbox {
    private struct Saved: Codable {
        let text: String
        let chat: String?
        /// Nil while it waits
        var problem: String?
    }

    private static let file = URL.applicationSupportDirectory.appending(path: "outbox.json")
    private static var all: [String: [Saved]] = {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: [Saved]].self, from: data)) ?? [:]
    }()

    private static func key(_ id: SessionID) -> String { "\(id.host)/\(id.name)" }

    static func messages(of id: SessionID) -> [Outgoing] {
        (all[key(id)] ?? []).map {
            Outgoing(text: $0.text, chat: $0.chat, state: $0.problem.map { .failed($0) } ?? .queued)
        }
    }

    /// Whether they are in the file now
    static func save(_ messages: [Outgoing], of id: SessionID) -> Bool {
        let saved = messages.compactMap { message -> Saved? in
            switch message.state {
            case .queued: Saved(text: message.text, chat: message.chat)
            case .sending:
                Saved(text: message.text, chat: message.chat,
                      problem: "The app ended while this went out. Look in the chat whether it arrived.")
            case let .failed(why): Saved(text: message.text, chat: message.chat, problem: why)
            case .sent: nil
            }
        }
        if saved.isEmpty, all[key(id)] == nil { return true }
        var updated = all
        updated[key(id)] = saved.isEmpty ? nil : saved
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: file, options: .atomic)
            all = updated
            return true
        } catch {
            return false
        }
    }
}
