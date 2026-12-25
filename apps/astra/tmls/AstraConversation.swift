import SwiftUI
import GameController

struct AstraConversation: View {
    let session: SessionModel
    @Environment(WindowModel.self) private var window
    @Environment(AppModel.self) private var app

    var body: some View {
        let terminal = window.pane(of: session) == .terminal
        Group {
            if terminal { TerminalPane(session: session) }
            else { Transcript(session: session) }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let path = FileLink.path(of: url) else { return .systemAction }
            window.openFile(path, of: session.id)
            return .handled
        })
        .navigationTitle(session.row.name)
        .navigationSubtitle(session.subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let next = app.nextQuestion(after: session.id) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Next question", systemImage: "arrow.right.circle") { window.nextQuestion() }
                        .accessibilityHint(next.row.name)
                        .accessibilityIdentifier("nextQuestion")
                }
            }
            if session.hasChat {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(terminal ? "Chat" : "Terminal", systemImage: terminal ? "bubble.left" : "terminal") {
                        window.show(terminal ? .chat : .terminal, of: session)
                    }
                }
            }
        }
    }
}

private struct Transcript: View {
    let session: SessionModel
    @Environment(WindowModel.self) private var window
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var reviewMotion
    @State private var showingPrompts = false
    @State private var review: ReviewSnapshot?
    @State private var atEnd = true

    @ViewBuilder private var entries: some View {
        ForEach(session.chat) { block in
            TranscriptEntry(block: block)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
                .id(block.id)
        }
        if !session.writing.isEmpty {
            MarkdownView(blocks: session.writing)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
                .id("liveReply")
        }
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                Group {
                    if session.chat.count <= 20 {
                        VStack(alignment: .leading, spacing: 26) { entries }
                    } else {
                        LazyVStack(alignment: .leading, spacing: 26) { entries }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 22)
            }
            .contentMargins(.vertical, 20, for: .scrollContent)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.1) { ids in
                if let first = ids.first { window.places[session.id] = atEnd ? nil : first }
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY >= geometry.contentSize.height - 36
            } action: { _, bottom in atEnd = bottom }
            .onChange(of: session.writing) {
                if atEnd && !session.writing.isEmpty { reader.scrollTo("liveReply", anchor: .bottom) }
            }
            .onChange(of: session.chat.last?.id, initial: true) { old, new in
                guard let new else { return }
                if old == nil, let saved = window.places[session.id] {
                    reader.scrollTo(saved, anchor: .top)
                } else if atEnd && session.chat.count > 1 {
                    reader.scrollTo(new, anchor: .bottom)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Your prompts", systemImage: "text.bubble") {
                        typing = false
                        showingPrompts = true
                    }
                    .accessibilityIdentifier("promptHistory")
                    .popover(isPresented: $showingPrompts) {
                        PromptHistory(session: session) { id in
                            showingPrompts = false
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) {
                                reader.scrollTo(id, anchor: .top)
                            }
                        }
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !atEnd, let last = session.chat.last {
                    Button("Latest", systemImage: "arrow.down") {
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) { reader.scrollTo(session.writing.isEmpty ? last.id : "liveReply", anchor: .bottom) }
                    }
                    .buttonStyle(.glass).padding(14)
                }
            }
            .overlay {
                if session.chat.isEmpty && session.writing.isEmpty {
                    if session.chatLoaded { Text("Start the conversation below").foregroundStyle(.secondary) }
                    else { ProgressView() }
                }
            }
        }
        .accessibilityIdentifier("chat")
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                decision
                if !session.outgoing.isEmpty {
                    ScrollView {
                        ForEach(session.outgoing) { message in
                            DeliveryLine(session: session, message: message)
                        }
                    }
                    .frame(height: session.outgoing.count == 1 ? 68 : 112)
                }
                composer
            }
            .frame(maxWidth: 700).padding(.horizontal, 16).padding(.bottom, 10)
            .frame(maxWidth: .infinity)
        }
        .sheet(item: $review) { snapshot in
            let sheet = AstraReview(session: session, snapshot: snapshot)
            if reduceMotion {
                sheet
            } else {
                sheet.navigationTransition(.zoom(sourceID: "request", in: reviewMotion))
            }
        }
        .task {
            if session.id == window.app.main && GCKeyboard.coalesced != nil { typing = true }
            await session.readAlong()
        }
        .task(id: session.row.chat) { await session.followChat() }
    }

    @ViewBuilder private var decision: some View {
        switch session.asking {
        case .nothing: EmptyView()
        case .unclear:
            Button("Open terminal", systemImage: "terminal") { window.show(.terminal, of: session) }
                .buttonStyle(.glassProminent)
        case .permission(let dialog):
            Button {
                typing = false
                let prompt = session.chat.reversed().lazy.compactMap { block -> String? in
                    if case .item(let item) = block, item.kind == .user { return item.text }
                    return nil
                }.first
                review = ReviewSnapshot(dialog: dialog, pane: session.row.pane,
                                        chat: session.row.chat, prompt: prompt)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading) {
                        Text(dialog.question).font(.headline)
                        Text(dialog.title).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("Review").fontWeight(.semibold)
                    Image(systemName: "chevron.right")
                }
                .padding(14).background(.background, in: .rect(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).stroke(.orange.opacity(0.6)) }
            }
            .buttonStyle(.plain)
            .matchedTransitionSource(id: "request", in: reviewMotion)
            .accessibilityIdentifier("showQuestion")
        }
    }

    private func sendDraft() {
        guard session.hostState == .online, !session.draft.allSatisfy(\.isWhitespace) else { return }
        session.submit()
    }

    private var composer: some View {
        @Bindable var session = session
        return VStack(alignment: .leading, spacing: 6) {
            if session.hostState == .online {
                Text("To \(session.destination)").font(.caption.bold()).foregroundStyle(.secondary)
            } else {
                Label(session.draft.isEmpty ? "Offline · Write a draft for \(session.row.name)" :
                      "Offline · Draft saved for \(session.destination)", systemImage: "wifi.slash")
                    .font(.caption.bold()).foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom) {
                TextField(session.hostState != .online ? "Save a draft" :
                          (session.takesMessages ? "Write a message" : "Queue a follow-up"),
                          text: $session.draft, axis: .vertical)
                    .lineLimit(1...5).focused($typing).padding(.vertical, 8)
                    .accessibilityIdentifier("message")
                    .onKeyPress(.return, phases: .down) { key in
                        guard !key.modifiers.contains(.shift) else { return .ignored }
                        sendDraft()
                        return .handled
                    }
                if session.hostState == .online && session.draft.isEmpty && session.row.state == .running {
                    Button("Stop", systemImage: "stop.fill") { session.interrupt() }.buttonStyle(.bordered)
                } else {
                    Button("Send", systemImage: "arrow.up") { sendDraft() }
                        .buttonStyle(.glassProminent).labelStyle(.iconOnly)
                        .disabled(session.hostState != .online || session.draft.allSatisfy(\.isWhitespace))
                }
            }
        }
        .padding(14).glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}

/// Construct the index only when requested. A jump never changes the draft.
private struct PromptHistory: View {
    let session: SessionModel
    let jump: (String) -> Void

    private var prompts: [ChatItem] {
        session.chat.reversed().compactMap { block in
            guard case .item(let item) = block, item.kind == .user else { return nil }
            return item
        }
    }

    var body: some View {
        let items = prompts
        VStack(alignment: .leading, spacing: 8) {
            Text("Your prompts").font(.title2.bold()).padding(.horizontal, 18).padding(.top, 16)
            if items.isEmpty {
                ContentUnavailableView("No prompts yet", systemImage: "text.bubble")
            } else {
                List(items, id: \.id) { item in
                    Button { jump(item.id) } label: {
                        HStack {
                            Text(item.text).lineLimit(3).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "arrow.up.left").foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("promptEntry")
                }
                .listStyle(.plain)
            }
        }
        .frame(idealWidth: 350, idealHeight: 360)
        .presentationDetents([.medium, .large])
    }
}

private struct DeliveryLine: View {
    let session: SessionModel
    let message: Outgoing

    private var status: String {
        switch message.state {
        case .queued: session.asking == .nothing ? "Queued for the next turn" : "Goes out after the answer"
        case .sending: "Sending…"
        case .sent: "Sent"
        case .failed(let error): error
        }
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(message.text).lineLimit(1)
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if message.state != .sending {
                Menu("Message options", systemImage: "ellipsis.circle") {
                    if message.state == .queued {
                        Button("Edit") {
                            // A queued item may have started sending while its menu was open.
                            guard session.outgoing.contains(where: { $0.id == message.id && $0.state == .queued }) else { return }
                            session.edit(message.id)
                        }
                    }
                    Button("Dismiss") { session.remove(message.id) }
                }.labelStyle(.iconOnly)
            }
        }.padding(8)
    }
}

private struct TranscriptEntry: View {
    let block: ChatBlock

    var body: some View {
        switch block {
        case .item(let item):
            if item.kind == .user {
                VStack(alignment: .leading, spacing: 6) {
                    Label("You", systemImage: "arrow.up.right").font(.caption.bold()).foregroundStyle(Color.indigo)
                    Text(item.text).textSelection(.enabled)
                }
                .padding(16)
                .background(Color.indigo.opacity(0.09), in: .rect(cornerRadius: 20))
                .padding(.leading, 36)
                .frame(maxWidth: .infinity, alignment: .trailing)
            } else if item.kind == .note {
                Label(item.text, systemImage: item.failed ? "exclamationmark.triangle" : "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                MarkdownView(blocks: MarkdownBlock.blocks(of: item.text))
            }
        case .reply(_, let blocks):
            MarkdownView(blocks: blocks)
        case .tools(let items):
            let failures = items.filter(\.failed).count
            DisclosureGroup(failures == 0 ? "\(items.count) work steps" : "\(items.count) steps · \(failures) failed") {
                ForEach(items, id: \.id) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        if item.changesFile, !item.failed, let url = FileLink.url(item.subject), !item.subject.isEmpty {
                            Link(item.subject, destination: url).font(.headline)
                        } else {
                            Text(item.subject.isEmpty ? item.text : item.subject).font(.headline)
                        }
                        Text(item.detail).font(.callout.monospaced())
                        if let output = item.output {
                            Text(output).font(.footnote.monospaced())
                                .foregroundStyle(item.failed ? Color.red : Color.secondary)
                        }
                    }
                    .textSelection(.enabled).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .tint(.secondary)
        }
    }
}
