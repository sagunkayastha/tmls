import Foundation
import Observation

struct SessionID: Codable, Hashable {
    let host: UUID
    let name: String
}

/// A message on its way: written while Claude asks or the host is away, or sent and not yet in the chat.
struct Outgoing: Identifiable, Equatable {
    enum State: Equatable { case queued, sending, sent, failed(String) }
    /// It waits only because words stand in the box, which the terminal shows
    var meetsDraft: Bool { if case let .failed(why) = state { why.hasPrefix(Self.draft) } else { false } }
    static let draft = "A draft is in its box"
    let id = UUID()
    let text: String
    /// The conversation it was written for
    var chat: String?
    var state: State
}

/// A picture or file for the next message, on its way to the host or there
struct Attachment: Identifiable {
    enum State: Equatable { case sending, there(String), failed(String) }
    let id = UUID()
    let picked: Picked
    var state = State.sending
    var name: String { picked.name }
}

/// One session: what the list says, the dialog it shows, its chat, its draft. All looks and
/// windows show this same object.
@MainActor @Observable
final class SessionModel: Identifiable {
    /// How far an answer to the dialog has come
    enum Answering: Equatable {
        case no
        case sending(yes: Bool)
        case done(yes: Bool)
        case failed(String)
    }

    nonisolated let id: SessionID
    private(set) var row: SessionRow
    /// Since when it is quiet. Each list counts again: a few seconds more or less are the same time,
    /// else two lines of the overview change places under the finger.
    private(set) var quietSince: Date?
    private(set) var asking = Asking.nothing
    private(set) var answering = Answering.no
    private(set) var chat: [ChatBlock] = []
    private(set) var chatLoaded = false
    /// The reply Claude is writing, which the chat does not have yet
    private(set) var writing: [MarkdownBlock] = []
    private(set) var outgoing: [Outgoing] = []
    private(set) var attachments: [Attachment] = []
    var draft: String { didSet { if draft != oldValue { saveDraft() } } }

    @ObservationIgnored private let host: HostModel
    @ObservationIgnored private var reader: Chat?
    @ObservationIgnored private var readerID: String?
    @ObservationIgnored private var readerLink: HostLink?
    @ObservationIgnored private let preparer = ChatPreparer()
    /// Which reading of the chat is on the screen, of how many
    @ObservationIgnored private var shown = 0
    @ObservationIgnored private var readings = 0
    /// The last word from the screen, and what `writing` shows of it
    @ObservationIgnored private var written = ""
    @ObservationIgnored private var writingText = ""
    @ObservationIgnored private var lastReplies: [String] = []
    @ObservationIgnored private var looking = false
    /// The user's messages that the chat has shown
    @ObservationIgnored private var read: Set<String> = []

    init(row: SessionRow, host: HostModel) {
        id = SessionID(host: host.id, name: row.name)
        self.row = row
        quietSince = Self.start(of: row)
        self.host = host
        draft = UserDefaults.standard.dictionary(forKey: "drafts")?["\(host.id)/\(row.name)"] as? String ?? ""
        outgoing = Outbox.messages(of: id)
        if row.state == .waiting { look() }
    }

    /// Only while there are sessions on more than one computer
    var hostLabel: String? { host.nameInLists }
    var hostState: HostState { host.state }
    /// For the user. Not on a computer that is off: nobody can answer there.
    var waits: Bool { row.state == .waiting && !host.isOff }
    var isClaude: Bool { row.agent == "claude" }
    /// Chat and message box; other sessions have the terminal only
    var hasChat: Bool { row.chat != nil }
    /// Not one that a program of its own runs
    var canEnd: Bool { row.attach == nil && hostState == .online }

    /// The host object, for a terminal of its own
    func terminalTarget() -> Target? {
        host.login().map { Target(login: $0, session: row.name, command: row.attach) }
    }

    private func saveDraft() {
        var drafts = UserDefaults.standard.dictionary(forKey: "drafts") ?? [:]
        drafts["\(id.host)/\(id.name)"] = draft.isEmpty ? nil : draft
        UserDefaults.standard.set(drafts, forKey: "drafts")
    }

    // MARK: from the list

    private static func start(of row: SessionRow) -> Date? { row.quiet.map { Date.now.addingTimeInterval(-Double($0)) } }

    func update(_ row: SessionRow) {
        if row != self.row { self.row = row }
        let since = Self.start(of: row)
        let same = if let since, let known = quietSince { abs(since.timeIntervalSince(known)) < 60 } else { since == quietSince }
        if !same { quietSince = since }
        if row.state == .waiting {
            look()
        } else {
            if asking != .nothing, !isAnswering { asking = .nothing }
            sendQueued()
        }
    }

    /// An answer is on its way, or has just arrived
    var isAnswering: Bool {
        switch answering {
        case .sending, .done: true
        case .no, .failed: false
        }
    }

    /// Reads the dialog off the screen. For Claude only: for anything else a question is for the
    /// terminal.
    private func look() {
        guard isClaude else { asking = .unclear; return }
        guard !looking, !isAnswering, let link = host.link else { return }
        looking = true
        Task {
            defer { looking = false }
            guard let seen = try? await link.look(name: row.name, pane: row.pane), !isAnswering else { return }
            let now: Asking = row.state == .waiting && seen.asking == .nothing ? .unclear : seen.asking
            guard now != asking else { return }
            asking = now
            if case .failed = answering { answering = .no }
        }
    }

    // MARK: files

    /// The files it changed or named, newest first
    func files() async throws -> [HostFile] {
        guard let link = host.link else { throw ActError.NotConnected }
        // Its chat may not have been open yet
        if reader == nil, hasChat { _ = await readChat() }
        let named = await reader?.paths() ?? []
        return try await link.sessionFiles(name: row.name, pane: row.pane, paths: named)
    }

    func find(_ path: String) async throws -> HostFile {
        guard let link = host.link else { throw ActError.NotConnected }
        return try await link.findFile(name: row.name, path: path)
    }

    /// Brings a file to this iPad, in pieces: `step` hears how much of it is there
    func load(_ file: HostFile, step: (Double) -> Void) async throws -> URL {
        let place = try FileStore.place(for: file, of: id.host)
        if FileManager.default.fileExists(atPath: place.path(percentEncoded: false)) { return place }
        // Under another name until it is whole
        let part = place.deletingLastPathComponent().appending(path: UUID().uuidString)
        try Data().write(to: part)
        let writer = try FileHandle(forWritingTo: part)
        defer { try? writer.close() }
        var at: UInt64 = 0
        while at < file.size {
            try Task.checkCancellation()
            guard let link = host.link else { throw ActError.NotConnected }
            let bytes = try await link.readFile(path: file.path, start: at, length: 512 << 10)
            // It has become shorter
            if bytes.isEmpty { break }
            try writer.write(contentsOf: bytes)
            at += UInt64(bytes.count)
            step(min(1, Double(at) / Double(file.size)))
        }
        if !FileManager.default.fileExists(atPath: place.path(percentEncoded: false)) {
            try FileManager.default.moveItem(at: part, to: place)
        }
        return place
    }

    static func words(for error: any Error) -> String { (error as? ActError)?.words ?? error.localizedDescription }

    // MARK: answer

    /// `number` is one of the dialog's choices; nil says no.
    func answer(_ dialog: Dialog, number: UInt32?) {
        guard !isAnswering, let link = host.link else { return }
        let yes = number != nil
        answering = .sending(yes: yes)
        Task {
            do {
                let answer: Answer = if let number { .choice(number: number) } else { .no }
                switch try await link.answer(name: row.name, pane: row.pane, seen: dialog, answer: answer) {
                case .done:
                    answering = .done(yes: yes)
                    // Long enough to see that it worked
                    try? await Task.sleep(for: .seconds(1.2))
                    asking = .nothing
                    answering = .no
                case .changed:
                    answering = .failed("Not sent: the screen shows something else now.")
                    look()
                case .unconfirmed:
                    answering = .failed("Sent, but the question still stands. Look in the terminal.")
                }
            } catch {
                answering = .failed((error as? ActError)?.words ?? error.localizedDescription)
            }
        }
    }

    // MARK: messages

    /// What Claude asks with choices, as its conversation has it. Only with a dialog on the screen.
    var questions: [Question] {
        guard asking == .unclear else { return [] }
        for block in chat.reversed() {
            guard case let .tools(items) = block else { continue }
            return items.last { $0.output == nil && !$0.questions.isEmpty }?.questions ?? []
        }
        return []
    }

    /// Whether a message goes out at once. Also while Claude works: it reads it between two steps.
    var takesMessages: Bool { hostState == .online && row.state != .waiting && asking == .nothing }

    var saveFailed = false

    /// Sends the draft, or queues it while Claude asks
    func submit() {
        guard canSubmit else { return }
        // Claude opens a file by its path
        let paths = attachments.compactMap { if case let .there(path) = $0.state { path } else { nil } }
        let words = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = ([words] + paths).filter { !$0.isEmpty }.joined(separator: "\n")
        let message = Outgoing(text: text, chat: row.chat, state: .queued)
        guard Outbox.save(outgoing + [message], of: id) else {
            saveFailed = true
            return
        }
        outgoing.append(message)
        draft = ""
        attachments = []
        sendQueued()
    }

    /// The first message of a new session: it waits until Claude is there. What is left of an older
    /// session with this name is not for this one, and does not go out by itself.
    func sendFirst(_ text: String) {
        for at in outgoing.indices { outgoing[at].state = .failed("Not sent: it was for an earlier session with this name.") }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { outgoing.append(Outgoing(text: text, chat: nil, state: .queued)) }
        _ = saveOutgoing()
    }

    /// Something to send, and every file is on the host
    var canSubmit: Bool {
        attachments.allSatisfy { if case .there = $0.state { true } else { false } }
            && !(attachments.isEmpty && draft.allSatisfy(\.isWhitespace))
    }

    func attach(_ files: [Picked]) {
        let new = files.map { Attachment(picked: $0) }
        attachments += new
        for file in new { upload(file.id) }
    }

    func detach(_ file: Attachment.ID) { attachments.removeAll { $0.id == file } }

    func upload(_ file: Attachment.ID) {
        guard let picked = attachments.first(where: { $0.id == file })?.picked else { return }
        mark(file, .sending)
        Task {
            do throws(UploadError) { mark(file, .there(try await put(picked))) } catch { mark(file, .failed(error.words)) }
        }
    }

    private func mark(_ file: Attachment.ID, _ state: Attachment.State) {
        if let at = attachments.firstIndex(where: { $0.id == file }) { attachments[at].state = state }
    }

    struct UploadError: Error { let words: String }

    /// Puts it on the session's host and returns its path there
    func put(_ picked: Picked) async throws(UploadError) -> String {
        guard let data = await picked.load(), !data.isEmpty else { throw UploadError(words: "It cannot be read") }
        guard data.count <= 32 << 20 else { throw UploadError(words: "Larger than 32 MB") }
        guard let link = host.link else { throw UploadError(words: "No connection to the host") }
        do { return try await link.putFile(session: row.name, name: picked.name, data: data) } catch {
            throw UploadError(words: (error as? ActError)?.uploadWords ?? error.localizedDescription)
        }
    }

    func send(_ message: Outgoing.ID) {
        guard let at = outgoing.firstIndex(where: { $0.id == message }),
              outgoing[at].state != .sent, !outgoing.contains(where: { $0.state == .sending }) else { return }
        // Manual and automatic sends must agree about the destination.
        if let intended = outgoing[at].chat {
            guard let current = row.chat else { return }
            guard intended == current else {
                return fail(message, "Not sent: another conversation is open in this session now.")
            }
        }
        // Nothing goes out without a connection: it waits for the next list
        guard let link = host.link, hostState == .online else { return set(message, .queued) }
        outgoing[at].state = .sending
        // Not sent unless the file knows: else it could go out twice after the app ended
        guard saveOutgoing() else { return fail(message, "Not sent: this iPad could not save it first.") }
        let text = outgoing[at].text
        let destination = row
        Task {
            guard host.link === link, row.chat == destination.chat, row.pane == destination.pane else {
                return fail(message, "Not sent: the connection or conversation changed.")
            }
            do {
                try await link.send(name: row.name, pane: row.pane, text: text)
                set(message, .sent)
                // The next one does not need another list
                sendQueued()
                _ = await readChat()
            } catch ActError.Asks, ActError.NotConnected {
                // Neither of them typed anything
                set(message, .queued)
            } catch ActError.NoMessageBox where row.state == .running || outgoing.contains(where: { $0.id == message && $0.chat == nil }) {
                // Claude works behind a page of its own, or still starts and this is the first message
                set(message, .queued)
            } catch {
                fail(message, (error as? ActError)?.words ?? error.localizedDescription)
            }
        }
    }

    func remove(_ message: Outgoing.ID) {
        outgoing.removeAll { $0.id == message && $0.state != .sending }
        _ = saveOutgoing()
    }

    /// Back into the message box, to change it
    func edit(_ message: Outgoing.ID) {
        guard let found = outgoing.first(where: { $0.id == message }), found.state != .sending else { return }
        draft = draft.isEmpty ? found.text : found.text + "\n" + draft
        remove(message)
    }

    private func set(_ message: Outgoing.ID, _ state: Outgoing.State) {
        guard let at = outgoing.firstIndex(where: { $0.id == message }) else { return }
        outgoing[at].state = state
        _ = saveOutgoing()
    }

    private func saveOutgoing() -> Bool { Outbox.save(outgoing, of: id) }

    private func fail(_ message: Outgoing.ID, _ why: String) { set(message, .failed(why)) }

    /// One queued message at a time: with each list, and after each one that went out
    private func sendQueued() {
        guard takesMessages, !outgoing.contains(where: { $0.state == .sending }),
              let next = outgoing.first(where: { $0.state == .queued }) else { return }
        send(next.id)
    }

    func interrupt() {
        guard let link = host.link else { return }
        Task { _ = try? await link.interrupt(name: row.name, pane: row.pane) }
    }

    // MARK: chat

    /// Shows the reply while Claude writes it, for as long as a view shows the chat
    func readAlong() async {
        guard isClaude else { return }
        host.readAlong(row.name, true)
        defer { host.readAlong(row.name, false) }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
    }

    func writes(_ text: String) {
        written = text
        if inChat(text) {
            if !writing.isEmpty { writing = [] }
        } else {
            Task {
                // A complete reply leaves the screen a moment before the chat has it
                if text.isEmpty { try? await Task.sleep(for: .seconds(2)) }
                let blocks = await preparer.blocks(of: text)
                guard written == text, !inChat(text), blocks != writing else { return }
                (writing, writingText) = (blocks, text)
            }
        }
    }

    private func inChat(_ text: String) -> Bool {
        lastReplies.contains { sameReply(reply: $0, writing: text) }
    }

    /// Reads on while a view shows the chat; ends with the view's task.
    func followChat() async {
        while !Task.isCancelled {
            if await readChat(), !Task.isCancelled, let reader {
                // The host tells when the chat grew
                await reader.changed()
            } else {
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    /// False when it could not be read
    private func readChat() async -> Bool {
        guard let id = row.chat, let link = host.link else { return false }
        if readerID != id {
            // Another conversation in the same session
            (reader, readerID) = (link.chat(id: id), id)
            (chat, chatLoaded, read) = ([], false, [])
            (writing, written, writingText, lastReplies) = ([], "", "", [])
            readerLink = link
        } else if readerLink !== link {
            // The host was connected again by hand
            (reader, readerLink) = (link.chat(id: id), link)
        }
        guard let reader else { return false }
        let news: [ChatItem]?
        do { news = try await reader.refresh() } catch { return false }
        // A manual reconnect can replace the reader without changing the chat ID.
        guard self.reader === reader, host.link === link else { return false }
        if let items = news {
            readings += 1
            let reading = readings
            let blocks = await preparer.blocks(of: items)
            // Meanwhile another conversation, or a newer reading of this one
            guard self.reader === reader, host.link === link else { return false }
            guard reading > shown else { return true }
            (chat, shown) = (blocks, reading)
            // In the same moment, so that the reply neither goes nor shows twice
            lastReplies = items.filter { $0.kind == .reply }.suffix(5).map(\.text)
            if !writing.isEmpty, inChat(writingText) { writing = [] }
            // One message in the chat stands for one that was sent. The first time the chat is
            // read it holds old ones too, which say nothing about one that is still going out
            let first = !chatLoaded
            for item in items where item.kind == .user && read.insert(item.id).inserted {
                if let at = outgoing.firstIndex(where: {
                    $0.text == item.text && ($0.state == .sent || ($0.state == .sending && !first))
                }) { outgoing.remove(at: at) }
            }
            _ = saveOutgoing()
        }
        chatLoaded = true
        return true
    }
}

extension ActError {
    /// The same for a file on its way there: nothing of it is in the terminal
    var uploadWords: String { self == .Dropped ? "The connection dropped on the way" : words }

    /// What to tell the user
    var words: String {
        switch self {
        case .NotConnected: "No connection to the host."
        case .Dropped: "The connection dropped on the way. Look in the terminal whether it arrived."
        case let .Failed(detail): "The host said no (\(detail))."
        case let .Refused(why): why.prefix(1).uppercased() + why.dropFirst() + "."
        case .Asks: "It waits for an answer first."
        case .NoMessageBox: "Its message box is not on the screen. Use the terminal."
        case .BadInput: "This cannot be sent."
        case .NotThere: "The host has no such file now."
        case let .Draft(held): "\(Outgoing.draft): \"\(held)\". Send or clear it there first."
        case .Elsewhere: "This session runs on another computer; its files cannot be opened here yet."
        }
    }
}

/// A chat as it is shown: tools used one after another are one block
/// Makes a chat's blocks away from the main thread, each reply once
actor ChatPreparer {
    private var replies: [String: (text: String, blocks: [MarkdownBlock])] = [:]

    func blocks(of text: String) -> [MarkdownBlock] { MarkdownBlock.blocks(of: text) }

    func blocks(of items: [ChatItem]) -> [ChatBlock] {
        var kept: [String: (text: String, blocks: [MarkdownBlock])] = [:]
        for item in items where item.kind == .reply {
            if let known = replies[item.id], known.text == item.text {
                kept[item.id] = known
            } else {
                kept[item.id] = (item.text, MarkdownBlock.blocks(of: item.text))
            }
        }
        replies = kept
        return ChatBlock.blocks(of: items) { kept[$0.id]?.blocks ?? [] }
    }
}

enum ChatBlock: Identifiable, Equatable, Sendable {
    /// What the user wrote, or a note
    case item(ChatItem)
    case reply(ChatItem, [MarkdownBlock])
    case tools([ChatItem])

    var id: String {
        switch self {
        case let .item(item), let .reply(item, _): item.id
        case let .tools(items): items[0].id
        }
    }

    private var first: ChatItem {
        switch self {
        case let .item(item), let .reply(item, _): item
        case let .tools(items): items[0]
        }
    }

    /// After it Claude writes a new message, not more of the same one
    var isLastOfMessage: Bool {
        switch self {
        case let .item(item): item.kind != .tool
        case let .reply(item, _): item.ends
        case let .tools(items): items.last?.ends == true
        }
    }

    /// Shown also when the tool steps are not
    var staysWithoutSteps: Bool {
        if case let .tools(items) = self { items.contains { $0.changesFile || ($0.failed && !$0.rejected) } } else { true }
    }

    static func blocks(of items: [ChatItem], reply: (ChatItem) -> [MarkdownBlock]) -> [ChatBlock] {
        var blocks: [ChatBlock] = []
        var tools: [ChatItem] = []
        for item in items {
            if item.kind == .tool {
                // The steps of two answers in a row are not one line
                if item.begins, !tools.isEmpty {
                    blocks.append(.tools(tools))
                    tools = []
                }
                tools.append(item)
                continue
            }
            if !tools.isEmpty {
                blocks.append(.tools(tools))
                tools = []
            }
            if item.kind == .reply {
                blocks.append(.reply(item, reply(item)))
            } else {
                blocks.append(.item(item))
            }
        }
        if !tools.isEmpty { blocks.append(.tools(tools)) }
        return blocks
    }

    /// The blocks from `start` on that are shown, each with what stands over it
    static func rows(of blocks: [ChatBlock], from start: Int, steps: Bool, today: Date) -> [ChatRow] {
        var rows: [ChatRow] = []
        var begun: ChatItem?
        var day: Date?
        for (at, block) in blocks.enumerated() {
            if block.first.begins { begun = block.first }
            guard steps || block.staysWithoutSteps else { continue }
            var row = ChatRow(block: block)
            if let item = begun {
                // An answer that starts with a hidden step has its time over its first words
                let time = item.at.map { Date(timeIntervalSince1970: Double($0) / 1000) }
                let new = time.map { time in !Calendar.current.isDate(time, inSameDayAs: day ?? today) } ?? false
                row.start = ChatRow.Start(mine: item.kind == .user, time: time, day: new ? time : nil, today: new ? today : nil)
                (day, begun) = (time ?? day, nil)
            }
            if at >= start { rows.append(row) }
        }
        return rows
    }
}

/// A block in the chat, and over the first one of a message when that was written
struct ChatRow: Identifiable, Equatable, Sendable {
    struct Start: Equatable, Sendable {
        let mine: Bool
        /// By the record; `nil` when it does not say
        let time: Date?
        /// Only where the day is another one than that of the message before
        let day: Date?
        /// "Yesterday" is not that for ever
        let today: Date?
    }

    let block: ChatBlock
    var start: Start?
    var id: String { block.id }
}

extension ChatItem {
    /// The user said no: it did not run. Claude Code writes that into the step as an error.
    var rejected: Bool { failed && output?.hasPrefix("The user doesn't want to proceed with this tool use") == true }

    var changesFile: Bool { ["Edit", "MultiEdit", "Write", "NotebookEdit"].contains(text) }
}
