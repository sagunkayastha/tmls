// In-memory transport only. The real SessionModel, ListHold and Overview are compiled below.
enum WindowModel { enum Tab { case main, all, waiting } }
struct MarkdownBlock: Equatable, Sendable {
    static func blocks(of text: String) -> [Self] { [] }
}
func sameReply(reply: String, writing: String) -> Bool { reply == writing }
enum Outbox {
    static func messages(of id: SessionID) -> [Outgoing] { [] }
    static func save(_ messages: [Outgoing], of id: SessionID) -> Bool { true }
}
struct Chat {
    func changed() async {}
    func refresh() async throws -> [ChatItem]? { nil }
}

@MainActor final class HostLink {
    var messages: [String] = []
    var answers: [Answer] = []
    var shown: Asking = .nothing
    var dropAfterSend = false

    func send(name: String, pane: String?, text: String) async throws {
        messages.append(text)
        if dropAfterSend { throw ActError.Dropped }
    }
    func answer(name: String, pane: String?, seen: Dialog, answer: Answer) async throws -> Answered {
        guard shown == .permission(dialog: seen) else { return .changed }
        answers.append(answer)
        return .unconfirmed
    }
    func look(name: String, pane: String?) async throws -> Look { Look(asking: shown, working: false) }
    func interrupt(name: String, pane: String?) async throws -> Bool { false }
    func chat(id: String) -> Chat { Chat() }
}

@MainActor final class HostModel {
    let id = UUID()
    let label = "Example"
    var state = HostState.online
    var link: HostLink? = HostLink()
    var problem: (title: String, detail: String)?
    var nameInLists: String? { nil }
    func readAlong(_ name: String, _ on: Bool) {}
    func login() -> Login? { nil }
}

@MainActor final class AppModel {
    let groups = [0, 1]
    func main(of group: Int) -> SessionID? { group == 0 ? sessions.first?.id : nil }
    var hosts: [HostModel] = [HostModel()]
    var sessions: [SessionModel] = []
    func session(_ id: SessionID) -> SessionModel? { sessions.first { $0.id == id } }
}

@MainActor func exerciseInteractions() async throws {
    let app = AppModel()
    let host = app.hosts[0]
    let link = host.link!
    var row = SessionRow(name: "Example", state: .running, reason: nil, agent: "claude", title: nil,
                         context: nil, quiet: 1, unread: false, chat: nil, pane: "test")
    let session = SessionModel(row: row, host: host)
    app.sessions = [session]
    let hold = ListHold()
    hold.touch(true)
    let held = Overview(app)
    host.problem = ("Offline", "Try again")
    session.draft = "one"
    session.submit()
    session.submit()
    precondition(session.outgoing.count == 1)
    row.state = .idle
    for _ in 0..<10 { session.update(row) }
    try await Task.sleep(for: .milliseconds(60))
    session.update(row)
    precondition(link.messages == ["one"])
    precondition(hold.holds && held.hosts[0].problem == nil && held.entries[0].row.state == .running)
    precondition(held.entries[0].resolve(in: app) === session)
    hold.touch(false)
    hold.touch(true)
    hold.touch(false)
    precondition(hold.holds)
    link.dropAfterSend = true
    session.draft = "two"
    session.submit()
    try await Task.sleep(for: .milliseconds(60))
    for _ in 0..<10 { session.update(row) }
    try await Task.sleep(for: .milliseconds(60))
    precondition(link.messages == ["one", "two"])
    let dialog = Dialog(question: "Continue?", title: "Command", lines: ["echo example"],
                        choices: [Choice(number: 1, label: "Yes"), Choice(number: 2, label: "No")])
    link.shown = .permission(dialog: dialog)
    row.state = .waiting
    session.update(row)
    try await Task.sleep(for: .milliseconds(60))
    let snapshot = ReviewSnapshot(dialog: dialog, pane: row.pane, chat: row.chat, prompt: nil)
    var exposure = CommandExposure()
    snapshot.answer(1, in: session, exposure: exposure)
    precondition(session.answering == .no)
    exposure.observe(CGRect(x: 0, y: 0, width: 150, height: 100), viewport: CGSize(width: 200, height: 200))
    snapshot.answer(1, in: session, exposure: exposure)
    snapshot.answer(nil, in: session, exposure: exposure)
    try await Task.sleep(for: .milliseconds(60))
    snapshot.answer(1, in: session, exposure: exposure)
    try await Task.sleep(for: .milliseconds(60))
    precondition(link.answers == [.choice(number: 1)])
    let waiting = Overview(app)
    precondition(waiting.visible(waiting.entries[0], in: .main))
    precondition(waiting.visible(waiting.entries[0], in: .waiting))
    precondition(!held.visible(held.entries[0], in: .waiting))
    row.pane = "replacement"
    session.update(row)
    precondition(waiting.waiting[0].resolve(in: app) == nil)
    app.sessions = [SessionModel(row: held.entries[0].row, host: host)]
    precondition(held.entries[0].resolve(in: app) == nil)
    try await Task.sleep(for: .milliseconds(800))
    precondition(!hold.holds)
    print("Passed double submit, repeated refresh, dropped delivery, double answer, touch hold and target replacement")
}
try await exerciseInteractions()
