import Foundation

/// The value displayed under a finger. Copy fields that can change row heights,
/// including host warnings and day summaries, along with the session order.
struct Overview {
    struct Host: Identifiable {
        let id: UUID
        let label: String
        let problem: (title: String, detail: String)?
        let online: Bool
        let model: HostModel

        @MainActor init(_ host: HostModel) {
            id = host.id
            label = host.nameInLists ?? ""
            problem = host.problem
            online = host.state == .online
            model = host
        }
    }

    struct Entry: Identifiable {
        let id: SessionID
        let row: SessionRow
        let hostLabel: String
        var destination: String { hostLabel.isEmpty ? row.name : "\(row.name) · \(hostLabel)" }
        let railIcon: String
        let railCaption: String
        let requestTitle: String
        let requestDetail: String?
        let summary: String
        let draft: String
        private let original: SessionModel

        @MainActor init(_ session: SessionModel) {
            id = session.id
            row = session.row
            hostLabel = session.hostLabel ?? ""
            railIcon = session.railIcon
            railCaption = session.railCaption
            requestTitle = session.requestTitle
            requestDetail = session.requestDetail
            summary = session.summary
            draft = session.draft
            original = session
        }

        /// A session which ended and was recreated under the same name is a new target.
        @MainActor func resolve(in app: AppModel) -> SessionModel? {
            guard let live = app.session(id), live === original,
                  live.row.pane == row.pane, live.row.chat == row.chat else { return nil }
            return live
        }
    }

    let hosts: [Host]
    let entries: [Entry]
    let waiting: [Entry]
    let mains: Set<SessionID>

    func visible(_ entry: Entry, in tab: WindowModel.Tab) -> Bool {
        switch tab {
        case .main: mains.contains(entry.id)
        case .all: true
        case .waiting: entry.row.state == .waiting
        }
    }

    @MainActor init(_ app: AppModel) {
        mains = Set(app.groups.compactMap { app.main(of: $0) })
        hosts = app.hosts.map { Host($0) }
        entries = app.sessions.map { Entry($0) }
        waiting = entries.filter { $0.row.state == .waiting }
            .sorted { ($0.row.quiet ?? 0) > ($1.row.quiet ?? 0) }
    }

    var tiles: [Entry] {
        hosts.flatMap { host in
            entries.filter { $0.id.host == host.id }.sorted { $0.row.name < $1.row.name }
        }
    }

    func next(after id: SessionID) -> Entry? {
        guard waiting.count > 1, let index = waiting.firstIndex(where: { $0.id == id }) else { return nil }
        return waiting[(index + 1) % waiting.count]
    }
}
