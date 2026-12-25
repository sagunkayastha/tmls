import Foundation
import Observation

/// One half of the overview, as the user set it up
struct GroupSettings: Codable, Equatable {
    var name = ""
    /// Session names with commas between them; * stands for anything
    var sessions = ""
    /// The host with the folder
    var host: UUID?
    var folder = ""
    /// Who speaks for them. Without one it is the session with the half's name
    var main: SessionID?

    var isEmpty: Bool { sessions.allSatisfy(\.isWhitespace) && folder.allSatisfy(\.isWhitespace) }
}

/// The parts of a half, in their order
enum GroupPart: CaseIterable {
    case waiting, running, failed, results

    var title: String {
        switch self {
        case .waiting: "Waits for you"
        case .running: "Running"
        case .failed: "Failed"
        case .results: "New results"
        }
    }

    var state: SessionState {
        switch self {
        case .waiting: .waiting
        case .running: .running
        case .failed: .error
        case .results: .done
        }
    }

    func block(in files: GroupFiles) -> FileBlock {
        switch self {
        case .waiting: files.waiting
        case .running: files.running
        case .failed: files.failed
        case .results: files.results
        }
    }
}

struct GroupLine: Identifiable {
    let id: String
    let title: String
    let detail: String?
    let since: Date?
    /// The session it is about, while there is one
    let session: SessionID?
    let group: Int
}

/// Sessions that belong together, and the files that say more about them
@MainActor @Observable
final class GroupModel: Identifiable {
    /// 0 is the first half, 1 the second
    nonisolated let id: Int
    var settings: GroupSettings {
        didSet { if (settings.host, settings.folder) != (oldValue.host, oldValue.folder) { (files, problem) = (nil, nil) } }
    }
    /// As last read; they stay when the connection is gone
    private(set) var files: GroupFiles?
    private(set) var problem: String?

    init(id: Int, settings: GroupSettings) {
        self.id = id
        self.settings = settings
    }

    var name: String { settings.name.isEmpty ? (id == 0 ? "First group" : "Second group") : settings.name }

    func has(_ session: String) -> Bool {
        settings.sessions.split(separator: ",").contains { pattern in
            let pattern = pattern.trimmingCharacters(in: .whitespaces).lowercased()
            return !pattern.isEmpty && Self.matches(session.lowercased()[...], pattern[...])
        }
    }

    private static func matches(_ name: Substring, _ pattern: Substring) -> Bool {
        guard let first = pattern.first else { return name.isEmpty }
        let rest = pattern.dropFirst()
        if first == "*" { return matches(name, rest) || (!name.isEmpty && matches(name.dropFirst(), pattern)) }
        return name.first == first && matches(name.dropFirst(), rest)
    }

    func read(_ app: AppModel) async {
        let asked = settings
        guard !asked.folder.isEmpty, let id = asked.host else { return }
        guard let host = app.host(id) else { return problem = "Its host was removed." }
        guard host.state == .online, let link = host.link else { return problem = "\(host.shortName) is not connected." }
        do {
            let read = try await link.groupFiles(folder: asked.folder)
            // Not when the folder was changed meanwhile
            if asked == settings { (files, problem) = (read, nil) }
        } catch ActError.BadInput {
            problem = "The folder is not a path. Use one like /srv/group or ~/group."
        } catch {
            problem = (error as? ActError)?.words ?? error.localizedDescription
        }
    }

    /// How many more there are than the file holds
    func missing(_ part: GroupPart) -> Int {
        guard let block = files.map({ part.block(in: $0) }), let total = block.total else { return 0 }
        return max(0, Int(total) - block.items.count)
    }

    /// The live sessions and what the files add. What a file says of a live session stands beside it:
    /// only a line with nothing but the session's name or title is the same one.
    func lines(_ part: GroupPart, _ app: AppModel) -> [GroupLine] {
        let live = app.sessions.filter { (part == .waiting ? $0.waits : $0.row.state == part.state) && app.group(of: $0) === self }
        var lines = live.map { session in
            GroupLine(id: "\(session.id.host)/\(session.id.name)", title: session.row.name,
                      detail: [session.summary, session.hostLabel].compactMap(\.self).joined(separator: ", "),
                      // A running session has always just said something
                      since: part == .running ? nil : session.quietSince,
                      session: session.id, group: id)
        }
        for (at, item) in (files.map { part.block(in: $0).items } ?? []).enumerated() {
            if let name = item.session, live.contains(where: { $0.row.name == name && ($0.row.name == item.title || $0.summary == item.title) }) { continue }
            // Asked on a computer that is off now
            if part == .waiting, let name = item.session, let known = app.session(named: name, near: settings.host),
               known.row.state == .waiting, !known.waits { continue }
            lines.append(GroupLine(
                id: "file \(at)", title: item.title,
                detail: [item.detail, item.from].compactMap(\.self).joined(separator: ", "),
                since: item.since.flatMap { ISO8601DateFormatter().date(from: $0) },
                session: item.session.flatMap { app.session(named: $0, near: settings.host)?.id }, group: id))
        }
        // The one that waits longest is first; without a time, last
        return part == .waiting ? lines.sorted { ($0.since ?? .distantFuture, $0.id) < ($1.since ?? .distantFuture, $1.id) } : lines
    }
}
