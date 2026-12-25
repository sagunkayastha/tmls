import GameController
import SwiftUI

extension EnvironmentValues {
    @Entry var startsWriting = false
}

/// The chat, the question if there is one, and the message box
struct ChatPane: View {
    let session: SessionModel
    /// A keyboard writes into the message box without a tap first
    @Environment(\.startsWriting) private var startsWriting
    @Environment(WindowModel.self) private var window
    @FocusState private var writing: Bool

    /// Wide enough to read, on any width
    static let width: CGFloat = 700
    private static let writingID = "writing"
    /// The user has scrolled up: the chat does not pull them back to its end. The place does not
    /// tell: it is an earlier block also when a question covers the last one.
    private var away: Bool { window.scrolledUp.contains(session.id) }

    var body: some View {
        ScrollViewReader { reader in
            chat(reader)
            // The iPad turns, a panel or a question opens: who was at the end stays there
            .onScrollGeometryChange(for: [CGFloat].self) { [$0.containerSize.width, $0.containerSize.height, $0.contentInsets.bottom] } action: { _, _ in
                Task {
                    // The blocks get their new sizes first
                    try? await Task.sleep(for: .milliseconds(60))
                    guard !away, let last = session.writing.isEmpty ? session.chat.last?.id : Self.writingID else { return }
                    reader.scrollTo(last, anchor: .bottom)
                }
            }
            .onChange(of: session.writing) {
                // The place is still the same block, which has grown out of sight
                guard !away, !session.writing.isEmpty, place.wrappedValue == nil || place.wrappedValue == Self.writingID else { return }
                withAnimation(.smooth(duration: 0.25)) { reader.scrollTo(Self.writingID, anchor: .bottom) }
            }
        }
    }

    private func chat(_ reader: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(session.chat) { block in
                    BlockView(block: block)
                        // What is already there is not drawn again
                        .equatable()
                        .frame(maxWidth: Self.width, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
                if !session.writing.isEmpty {
                    MarkdownView(blocks: session.writing)
                        .frame(maxWidth: Self.width, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .id(Self.writingID)
                        .accessibilityIdentifier(Self.writingID)
                        .accessibilityAddTraits(.updatesFrequently)
                        .transition(.opacity)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
        }
        // Margins, not padding: scrolling to the last block keeps them
        .contentMargins(.vertical, 14, for: .scrollContent)
        .defaultScrollAnchor(.bottom)
        .scrollPosition(id: place, anchor: .bottom)
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("chat")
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
                    window.scrolledUp.remove(session.id)
                    guard let last = session.writing.isEmpty ? session.chat.last?.id : Self.writingID else { return }
                    withAnimation(.smooth) { reader.scrollTo(last, anchor: .bottom) }
                }
                .buttonStyle(.glass)
                .padding(.bottom, 10)
                .transition(.opacity)
                .accessibilityIdentifier("latest")
            }
        }
        .animation(.smooth, value: away)
        .onChange(of: session.writing.isEmpty ? session.chat.last?.id : Self.writingID) { old, new in
            // Follow the end only for someone who is there
            if !away, place.wrappedValue == nil || place.wrappedValue == old {
                withAnimation(.smooth) { place.wrappedValue = new }
            }
        }
        .onScrollPhaseChange { old, new, context in
            // Only what fingers and the pointer did, not the chat's own scrolling
            guard new == .idle, old == .interacting || old == .decelerating else { return }
            let seen = context.geometry
            if seen.visibleRect.maxY < seen.contentSize.height - 60 { window.scrolledUp.insert(session.id) } else { window.scrolledUp.remove(session.id) }
        }
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 10) {
                AskCard(session: session) { writing = false }
                // The question gets the room these two leave
                OutgoingList(session: session).layoutPriority(1)
                MessageBox(session: session, focused: $writing).layoutPriority(1)
            }
            .frame(maxWidth: Self.width + 30)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .animation(.smooth, value: session.asking)
            .animation(.smooth, value: session.answering)
            .animation(.smooth, value: session.outgoing)
        }
        // Only with a real keyboard: the screen's own would cover half of the chat
        .task {
            // It is found a moment after the app has started
            for _ in 0..<10 where startsWriting && !writing {
                if GCKeyboard.coalesced != nil { writing = true }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        .task(id: session.row.chat) { await session.followChat() }
        .task { await session.readAlong() }
    }

    private var place: Binding<String?> {
        Binding(get: { window.places[session.id] }, set: { window.places[session.id] = $0 })
    }
}

private struct BlockView: View, Equatable {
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
                    .background(.fill.tertiary, in: .rect(cornerRadius: 20))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, 60)
            case .note, .reply, .tool:
                Label(item.text, systemImage: item.failed ? "exclamationmark.triangle" : "info.circle")
                    .font(.footnote)
                    .foregroundStyle(item.failed && !item.rejected ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .textSelection(.enabled)
            }
        }
    }
}

/// Tools used in a row: one line that unfolds, and the changes to files
private struct ToolsView: View {
    let items: [ChatItem]
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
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
    let item: ChatItem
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
            .textSelection(.enabled)
            if let output = item.output, !output.isEmpty, !item.changesFile || item.failed {
                Divider()
                Text(output)
                    .font(.footnote.monospaced())
                    .foregroundStyle(item.failed && !item.rejected ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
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
        .background(.fill.quaternary, in: .rect(cornerRadius: 14))
    }

    private func colour(of line: Substring) -> Color {
        guard item.changesFile else { return .primary }
        return line.hasPrefix("+ ") ? .green : line.hasPrefix("- ") ? .red : .primary
    }
}

/// Messages on their way
private struct OutgoingList: View {
    let session: SessionModel
    @Environment(WindowModel.self) private var window

    var body: some View {
        ForEach(session.outgoing) { message in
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
                        .disabled(session.asking != .nothing || session.hostState != .online)
                    Button("Edit", systemImage: "pencil") { session.edit(message.id) }.labelStyle(.iconOnly)
                }
                if message.state != .sending {
                    Button("Remove", systemImage: "xmark") { session.remove(message.id) }.labelStyle(.iconOnly)
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.background.secondary, in: .rect(cornerRadius: 18))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func status(of state: Outgoing.State) -> Text {
        switch state {
        case .queued where session.hostState != .online: Text("Goes out when the host is connected again")
        case .queued: Text(session.asking == .nothing ? "Goes out when Claude is done" : "Goes out after the answer")
        case .sending: Text("Sending…")
        case .sent: Text("Sent, not read yet")
        case let .failed(why): Text(why)
        }
    }
}

private struct MessageBox: View {
    let session: SessionModel
    let focused: FocusState<Bool>.Binding

    var body: some View {
        @Bindable var session = session
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $session.draft, prompt: Text(hint), axis: .vertical)
                .lineLimit(1...8)
                .focused(focused)
                .padding(.vertical, 8)
                .padding(.leading, 8)
                // A keyboard's Return sends; with Shift, or on the screen's keyboard, it is a new line
                .onKeyPress(.return, phases: .down) { press in
                    guard !press.modifiers.contains(.shift) else { return .ignored }
                    session.submit()
                    return .handled
                }
                .accessibilityIdentifier("message")
            if empty, session.row.state == .running {
                Button("Stop", systemImage: "stop.fill") { session.interrupt() }
                    .buttonStyle(.bordered)
            } else {
                Button("Send", systemImage: "arrow.up") { session.submit() }
                    .buttonStyle(.borderedProminent)
                    .disabled(empty)
            }
        }
        .labelStyle(.iconOnly)
        .buttonBorderShape(.circle)
        .padding(8)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 26))
        .sensoryFeedback(.impact(weight: .light), trigger: session.outgoing.count) { $1 > $0 }
    }

    private var empty: Bool { session.draft.allSatisfy(\.isWhitespace) }

    private var hint: String {
        if session.asking != .nothing { "Answer above, or write what comes next" }
        else if session.row.state == .running { "Queue for after this turn" }
        else { "Message to Claude" }
    }
}
