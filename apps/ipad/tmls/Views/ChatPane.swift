import Combine
import GameController
import SwiftUI

extension EnvironmentValues {
    @Entry var startsWriting = false
}

/// The chat, the question if there is one, and the message box
struct ChatPane: View {
    @Environment(\.theme) private var theme
    let session: SessionModel
    /// A keyboard writes into the message box without a tap first
    @Environment(\.scenePhase) private var phase
    @Environment(\.startsWriting) private var startsWriting
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.chatType) private var chatType
    @Environment(\.codeType) private var codeType
    @Environment(\.roomy) private var roomy
    @FocusState private var writing: Bool

    /// Wide enough to read, on any width
    static let width: CGFloat = 700
    private static let writingID = "writing"
    /// The user has scrolled up: the chat does not pull them back to its end
    private var away: Bool { window.scrolledUp.contains(session.id) }

    @State private var position = ScrollPosition(idType: String.self, edge: .bottom)
    /// A finger moves the chat, or it still runs from that
    @State private var moving = false

    @State private var settled = false
    @State private var today = Calendar.current.startOfDay(for: .now)

    /// Compare both edges in one scroll layout, including the bar over the last line.
    /// Only crossing the threshold needs a callback while the text moves.
    private struct Extent: Equatable {
        static let margin: CGFloat = 14
        let height: CGFloat
        let endInSight: Bool

        init(_ geometry: ScrollGeometry) {
            height = geometry.contentSize.height
            let bottom = geometry.contentOffset.y + geometry.containerSize.height - geometry.contentInsets.bottom
            endInSight = height - Self.margin <= bottom + 30
        }
    }

    /// So many blocks are laid out at first, and with each "Earlier"
    private static let few = 40

    /// The blocks laid out: all of them, not lazily. With guessed heights the chat came out empty
    /// when its width changed.
    private var shown: ArraySlice<ChatBlock> {
        let all = session.chat
        let start = window.firstShown[session.id].flatMap { id in all.firstIndex { $0.id == id } }
        return all[(start ?? max(0, all.count - Self.few))...]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: roomy ? 26 : 18) {
                let shown = self.shown
                if shown.startIndex > 0 {
                    Button("Earlier", systemImage: "arrow.up") {
                        let top = shown.first?.id
                        window.scrolledUp.insert(session.id)
                        window.firstShown[session.id] = session.chat[max(0, shown.startIndex - Self.few)].id
                        // What was on top stays in sight
                        if let top { position.scrollTo(id: top, anchor: .top) }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("earlier")
                }
                ForEach(ChatBlock.rows(of: session.chat, from: shown.startIndex, steps: app.preferences.showsSteps, today: today)) { row in
                    RowView(row: row)
                        // What is already there is not drawn again
                        .equatable()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !session.writing.isEmpty {
                    VStack(alignment: .leading, spacing: MessageStart.gap) {
                        // The time comes with the whole message; its place is there already
                        if session.chat.last?.isLastOfMessage != false { MessageStart(start: nil) }
                        MarkdownView(blocks: session.writing)
                            .accessibilityIdentifier(Self.writingID)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(Self.writingID)
                    .transition(.opacity)
                }
            }
            .scrollTargetLayout()
            // Offer the entire stack a stable width while there is room beside the panels.
            .frame(maxWidth: Self.width)
            .frame(maxWidth: .infinity)
            .dynamicTypeSize(chatType)
            .padding(.horizontal, 20)
        }
        // Margins, not padding: scrolling to the last block keeps them
        .contentMargins(.vertical, Extent.margin, for: .scrollContent)
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(away || moving ? nil : .bottom, for: .sizeChanges)
        .scrollPosition($position, anchor: .bottom)
        // Let the bottom anchor follow the keyboard. Its frame and safe-area inset can
        // finish separately. Only a change in the transcript or bar itself needs a request.
        .onScrollGeometryChange(for: Extent.self) { Extent($0) } action: { old, new in
            if old.height != new.height { followEnd() }
            if away, !moving, settled, new.endInSight { atEnd() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            today = Calendar.current.startOfDay(for: .now)
        }
        .onAppear {
            if app.preferences.opensAtEnd { atEnd() } else { toPlace() }
        }
        // Other sizes move all that is above
        .onChange(of: [chatType, codeType]) { toPlace() }
        .onChange(of: [roomy, app.preferences.showsSteps]) { toPlace() }
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { settled = true }
        }
        .ground(theme.page)
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("chat")
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in MotionMeter.chatWidthChanged() }
        .overlay {
            if session.chat.isEmpty {
                if session.chatLoaded {
                    ContentUnavailableView("Nothing written yet", systemImage: "bubble.left",
                                           description: Text("The first message starts the chat."))
                } else {
                    ProgressView()
                }
            }
        }
        .overlay(alignment: .bottom) {
            if away {
                Button("Latest", systemImage: "arrow.down") {
                    atEnd()
                    withAnimation(.smooth) { position.scrollTo(edge: .bottom) }
                }
                .buttonStyle(.glass)
                .padding(.bottom, 10)
                .transition(.opacity)
                .accessibilityIdentifier("latest")
            }
        }
        .animation(.smooth, value: away)
        .onScrollPhaseChange { _, new, context in
            // Only what fingers and the pointer did, not the chat's own scrolling
            if new == .interacting {
                moving = true
                MotionMeter.scrolling()
            }
            guard new == .idle, moving else { return }
            moving = false
            if Extent(context.geometry).endInSight {
                atEnd()
            } else {
                window.scrolledUp.insert(session.id)
                window.places[session.id] = position.viewID(type: String.self)
                // New blocks do not push out what is being read
                window.firstShown[session.id] = shown.first?.id
            }
        }
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 10) {
                AskCard(session: session) { writing = false }
                // The question gets the room these two leave
                // One view, not a bare ForEach: a first message there was once not drawn
                if !session.outgoing.isEmpty { OutgoingList(session: session).layoutPriority(1) }
                AttachmentList(session: session).layoutPriority(1)
                MessageBox(session: session, focused: $writing).layoutPriority(1)
            }
            .frame(maxWidth: Self.width + 30)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .animation(.smooth, value: session.asking)
            .animation(.smooth, value: session.answering)
            .animation(.smooth, value: session.outgoing)
            .animation(.smooth, value: session.attachments.map(\.id))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in followEnd() }
        }
        .modifier(ChatColumn())
        // Only with a real keyboard: the screen's own would cover half of the chat
        .task {
            // It is found a moment after the app has started
            for _ in 0..<10 where startsWriting && !writing {
                if GCKeyboard.coalesced != nil { writing = true }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        .task(id: phase == .background ? nil : session.row.chat) {
            if phase != .background { await session.followChat() }
        }
        .task(id: phase == .background) {
            if phase != .background { await session.readAlong() }
        }
    }

    private func followEnd() {
        if !away, !moving { position.scrollTo(edge: .bottom) }
    }

    /// To where the user was, if that is not the end
    private func toPlace() {
        if away, let place = window.places[session.id] { position.scrollTo(id: place, anchor: .bottom) }
    }

    private func atEnd() {
        window.scrolledUp.remove(session.id)
        window.firstShown[session.id] = nil
    }
}

private struct RowView: View, Equatable {
    let row: ChatRow

    nonisolated static func == (one: RowView, other: RowView) -> Bool { one.row == other.row }

    var body: some View {
        if let start = row.start {
            VStack(alignment: .leading, spacing: MessageStart.gap) {
                MessageStart(start: start)
                BlockView(block: row.block)
            }
        } else {
            BlockView(block: row.block)
        }
    }
}

/// Room over a message, and in it when it was written: hour and minute, and the day where that changes
private struct MessageStart: View {
    /// `nil` over an answer that is still being written
    let start: ChatRow.Start?
    @Environment(\.roomy) private var roomy

    static let gap: CGFloat = 6

    var body: some View {
        VStack(spacing: 14) {
            if let day = start?.day {
                Text(name(of: day))
                    .fontWeight(.medium)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("day")
            }
            if let start, let time = start.time {
                let words = time.formatted(date: .omitted, time: .shortened)
                Text(words)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: start.mine ? .trailing : .leading)
                    .accessibilityLabel(start.mine ? "You, \(words)" : "Claude, \(words)")
                    .accessibilityIdentifier("time")
            } else if start == nil {
                Text(verbatim: " ").accessibilityHidden(true)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        // With the room between any two blocks: twice as much between two messages
        .padding(.top, roomy ? 26 : 18)
    }

    private func name(of day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) || calendar.isDateInYesterday(day) {
            let format = DateFormatter()
            (format.dateStyle, format.timeStyle, format.doesRelativeDateFormatting) = (.medium, .none, true)
            return format.string(from: day)
        }
        let format = Date.FormatStyle.dateTime.day().month(.abbreviated)
        return day.formatted(calendar.isDate(day, equalTo: .now, toGranularity: .year) ? format : format.year())
    }
}

private struct BlockView: View {
    @Environment(\.theme) private var theme
    let block: ChatBlock

    var body: some View {
        switch block {
        case let .tools(items):
            ToolsView(items: items)
        case let .reply(_, blocks):
            MarkdownView(blocks: blocks)
        case let .item(item):
            switch item.kind {
            case .user:
                Text(item.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(theme.bubble.colour, in: .rect(cornerRadius: 20))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, 60)
            case .note, .reply, .tool:
                Label(item.text, systemImage: item.failed ? "exclamationmark.triangle" : "info.circle")
                    .font(.footnote)
                    .foregroundStyle(item.failed && !item.rejected ? AnyShapeStyle(theme.failed.colour) : AnyShapeStyle(.secondary))
                    .textSelection(.enabled)
            }
        }
    }
}

/// Tools used in a row: one line that unfolds, and the changes to files
private struct ToolsView: View {
    let items: [ChatItem]
    @Environment(AppModel.self) private var app
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if app.preferences.showsSteps || failures > 0 {
                Button { withAnimation(.smooth) { open.toggle() } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: failures > 0 ? "exclamationmark.triangle" : "wrench.and.screwdriver")
                        Text(summary).multilineTextAlignment(.leading)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect()
                .accessibilityHint(open ? "Hides the steps" : "Shows the steps")
            }
            ForEach(items, id: \.id) { item in
                if open || item.changesFile {
                    ToolCard(item: item)
                }
            }
        }
    }

    private var failures: Int { items.count { $0.failed && !$0.rejected } }

    /// "Read 4 files, changed 2 files, ran 1 command". A step that still runs, or waits for a yes,
    /// is not done.
    private var summary: String {
        let items = self.items.filter { $0.output != nil && !$0.rejected }
        let rejected = self.items.count { $0.rejected }
        let open = self.items.count - items.count - rejected
        let count = { (names: [String]) in items.count { names.contains($0.text) } }
        let (read, ran) = (count(["Read"]), count(["Bash"]))
        let changed = items.count { $0.changesFile }
        let other = items.count - read - ran - changed
        var parts: [String] = []
        if read > 0 { parts.append("read \(read) \(read == 1 ? "file" : "files")") }
        if changed > 0 { parts.append("changed \(changed) \(changed == 1 ? "file" : "files")") }
        if ran > 0 { parts.append("ran \(ran) \(ran == 1 ? "command" : "commands")") }
        if other > 0 { parts.append("\(other) other \(other == 1 ? "step" : "steps")") }
        if failures > 0 { parts.append("\(failures) failed") }
        if rejected > 0 { parts.append("\(rejected) rejected") }
        if open > 0 { parts.append("\(open) \(open == 1 ? "step" : "steps") not finished") }
        let text = parts.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

private struct ToolCard: View {
    @Environment(\.theme) private var theme
    let item: ChatItem
    @Environment(\.codeType) private var codeType
    @State private var whole = false
    private static let most = 14

    var body: some View {
        let lines = item.detail.split(separator: "\n", omittingEmptySubsequences: false)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.changesFile || item.subject.isEmpty ? "" : item.text).fontWeight(.medium)
                Text(item.subject.isEmpty ? item.text : item.subject).lineLimit(1).truncationMode(.middle)
                Spacer()
                if item.output == nil { ProgressView().controlSize(.mini) }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(lines.prefix(whole ? lines.count : Self.most).enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : String(line)).foregroundStyle(colour(of: line))
                }
            }
            .font(.footnote.monospaced())
            .dynamicTypeSize(codeType)
            .textSelection(.enabled)
            if let output = item.output, !output.isEmpty, !item.changesFile || item.failed {
                Divider()
                Text(output)
                    .font(.footnote.monospaced())
                    .dynamicTypeSize(codeType)
                    .foregroundStyle(item.failed && !item.rejected ? AnyShapeStyle(theme.failed.colour) : AnyShapeStyle(.secondary))
                    .lineLimit(whole ? nil : Self.most)
                    .textSelection(.enabled)
            }
            if lines.count > Self.most || (item.output?.count { $0 == "\n" } ?? 0) >= Self.most {
                Button(whole ? "Show less" : "Show all") { withAnimation(.smooth) { whole.toggle() } }
                    .font(.footnote)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.code.colour, in: .rect(cornerRadius: 14))
    }

    private func colour(of line: Substring) -> Color {
        guard item.changesFile else { return theme.text.colour }
        return line.hasPrefix("+ ") ? theme.added.colour : line.hasPrefix("- ") ? theme.failed.colour : theme.text.colour
    }
}

/// Messages on their way
private struct OutgoingList: View {
    @Environment(\.theme) private var theme
    let session: SessionModel
    @Environment(WindowModel.self) private var window

    var body: some View {
        VStack(spacing: 10) {
            ForEach(session.outgoing) { row($0) }
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("outgoing")
    }

    private func row(_ message: Outgoing) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(message.text).lineLimit(2)
                status(of: message.state).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if message.state != .sending, message.state != .sent {
                if message.meetsDraft {
                    Button("Open terminal") { window.show(.terminal, of: session) }.accessibilityIdentifier("openDraft")
                }
                Button("Send now") { session.send(message.id) }
                    .disabled(session.asking != .nothing || session.hostState != .online
                              || session.outgoing.contains { $0.state == .sending })
                Button("Edit", systemImage: "pencil") { session.edit(message.id) }.labelStyle(.iconOnly)
            }
            if message.state != .sending {
                Button("Remove", systemImage: "xmark") { session.remove(message.id) }.labelStyle(.iconOnly)
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(theme.card.colour, in: .rect(cornerRadius: 18))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func status(of state: Outgoing.State) -> Text {
        switch state {
        case .queued where session.hostState != .online: Text("Goes out when the host is connected again")
        case .queued: Text(session.asking == .nothing ? "Goes out when Claude's message box is free" : "Goes out after the answer")
        case .sending: Text("Sending…")
        case .sent: Text(session.row.state == .running ? "Sent, Claude reads it after this step" : "Sent, not read yet")
        case let .failed(why): Text(why)
        }
    }
}

private struct MessageBox: View {
    let session: SessionModel
    let focused: FocusState<Bool>.Binding
    @Environment(AppModel.self) private var app
    @Environment(\.chatType) private var chatType

    var body: some View {
        @Bindable var session = session
        HStack(alignment: .bottom, spacing: 8) {
            AttachMenu { session.attach($0) }
                .buttonStyle(.bordered)
            TextField("Message", text: $session.draft, prompt: Text(hint), axis: .vertical)
                .lineLimit(1...8)
                .dynamicTypeSize(chatType)
                .focused(focused)
                // Hide Keyboard can collapse the keys to the input assistant without
                // ending editing. Only finish a full-to-compact dismissal in this field.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)) { note in
                    guard focused.wrappedValue, let screen = note.object as? UIScreen,
                          let before = note.userInfo?[UIResponder.keyboardFrameBeginUserInfoKey] as? CGRect,
                          let after = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                          screen.bounds.intersection(before).height > 100,
                          after.width == before.width, after.maxY >= screen.bounds.maxY else { return }
                    let remaining = screen.bounds.intersection(after).height
                    if remaining > 0 && remaining <= 100 { focused.wrappedValue = false }
                }
                .padding(.vertical, 8)
                .padding(.leading, 2)
                // A keyboard's Return sends; with Shift, or on the screen's keyboard, it is a new line
                .onKeyPress(.return, phases: .down) { press in
                    guard app.preferences.returnSends, !press.modifiers.contains(.shift) else { return .ignored }
                    session.submit()
                    return .handled
                }
                .accessibilityIdentifier("message")
            if empty, session.row.state == .running {
                Button("Stop", systemImage: "stop.fill") { session.interrupt() }
                    .buttonStyle(.bordered)
            } else {
                Button("Send", systemImage: "arrow.up") { session.submit() }
                    .prominent()
                    .keyboardShortcut(.return)
                    .disabled(!session.canSubmit)
            }
        }
        .labelStyle(.iconOnly)
        .buttonBorderShape(.circle)
        .padding(8)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 26))
        .alert("Message could not be saved", isPresented: $session.saveFailed) {
            Button("OK") {}
        } message: {
            Text("Nothing was sent. Your draft is still here. Check available storage and try again.")
        }
        .sensoryFeedback(.impact(weight: .light), trigger: session.outgoing.count) { $1 > $0 }
    }

    private var empty: Bool { session.draft.allSatisfy(\.isWhitespace) && session.attachments.isEmpty }

    private var hint: String {
        if session.asking != .nothing { "Answer above, or write what comes next" }
        else if session.row.state == .running { "Message to Claude while it works" }
        else { "Message to Claude" }
    }
}
