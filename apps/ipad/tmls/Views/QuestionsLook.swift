import SwiftUI

/// Look C: one question at a time. The card in front is a session that waits; the ones behind it
/// follow. Under it, in short, what else goes on. A session opens over it.
struct QuestionsLook: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Namespace private var zoom

    var body: some View {
        @Bindable var window = window
        NavigationStack {
            QuestionsHome(zoom: zoom)
                .navigationDestination(item: $window.open) { id in
                    let session = app.session(id)
                    PageOrReason(id: id)
                        .id(id)
                        .navigationTitle(session?.row.name ?? id.name)
                        .navigationSubtitle(session?.subtitle ?? "")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { DetailBar(session: session, app: app, window: window) }
                        .navigationTransition(.zoom(sourceID: id, in: zoom))
                }
        }
    }
}

private struct QuestionsHome: View {
    let zoom: Namespace.ID
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        let pile = window.pile
        VStack(spacing: 16) {
            if app.hosts.isEmpty {
                OverviewView()
            } else {
                if let first = pile.first {
                    heading(pile)
                    CardPile(pile: Array(pile.prefix(3)), zoom: zoom)
                        // A new pile when the front changes would lose the movement
                        .onChange(of: first.id, initial: true) { window.front = first.id }
                } else {
                    ContentUnavailableView("Nothing waits for you", systemImage: "checkmark.circle",
                                           description: Text(app.hosts.contains { $0.problem != nil }
                                               ? "As far as this iPad knows: not every host is connected."
                                               : "The next question comes up here by itself."))
                }
                HomeTiles()
            }
        }
        .frame(maxWidth: 860)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Color(.systemGroupedBackground).ignoresSafeArea() }
        .animation(.smooth, value: pile.map(\.id))
        .onChange(of: pile.map(\.id)) { window.forgetLater() }
        .navigationTitle("One question at a time")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { LookMenu(window: window) }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Hosts", systemImage: "server.rack") { window.showsHosts = true }
            }
        }
    }

    private func heading(_ pile: [SessionModel]) -> some View {
        let questions = pile.count { $0.row.state == .waiting }
        let others = pile.count - questions
        return VStack(spacing: 2) {
            Text(questions == 0 ? "No question" : questions == 1 ? "1 question waits for you" : "\(questions) questions wait for you")
                .font(.title.bold())
                .contentTransition(.numericText())
                .accessibilityAddTraits(.isHeader)
            if others > 0 {
                Text(questions == 0 ? "\(others) to look at" : "Then \(others) to look at").foregroundStyle(.secondary)
            }
        }
        .padding(.top, 8)
    }
}

/// The front card whole, of the next ones the upper edge
private struct CardPile: View {
    let pile: [SessionModel]
    let zoom: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var calm

    private static let edge: CGFloat = 50

    var body: some View {
        ZStack {
            ForEach(Array(pile.enumerated()).reversed(), id: \.element.id) { at, session in
                QuestionCard(session: session, inFront: at == 0)
                    .matchedTransitionSource(id: session.id, in: zoom)
                    .padding(.horizontal, CGFloat(at) * 22)
                    .padding(.top, CGFloat(pile.count - 1 - at) * Self.edge)
                    .zIndex(Double(-at))
                    .transition(calm ? .opacity : .asymmetric(
                        insertion: .opacity,
                        removal: .move(edge: .leading).combined(with: .opacity)
                    ))
            }
        }
    }
}

private struct QuestionCard: View {
    let session: SessionModel
    let inFront: Bool
    @Environment(WindowModel.self) private var window
    /// A card that has just come to the front takes no answer yet: the finger may still be on its
    /// way to the one before
    @State private var ready = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                StatusMark(state: session.row.state)
                Text(session.row.name).font(.headline).lineLimit(1)
                Spacer(minLength: 8)
                Text(session.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            if inFront { content.transition(.opacity) }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 30))
        .overlay { RoundedRectangle(cornerRadius: 30).strokeBorder(.separator.opacity(0.6)) }
        .shadow(color: .black.opacity(inFront ? 0.10 : 0.04), radius: inFront ? 18 : 6, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(inFront ? "card \(session.row.name)" : "behind \(session.row.name)")
        .accessibilityHidden(!inFront)
    }

    @ViewBuilder private var content: some View {
        // The question first gets the room it needs, what Claude said last gets the rest
        LastWords(session: session)
        AskCard(session: session, bare: true) { open() }
            .layoutPriority(1)
            .disabled(!ready)
            .task {
                try? await Task.sleep(for: .milliseconds(800))
                ready = !Task.isCancelled
            }
            .animation(.smooth, value: session.asking)
            .animation(.smooth, value: session.answering)
        HStack {
            Button("Later") { withAnimation(.smooth) { window.putOff(session.id) } }
                .disabled(window.pile.count < 2)
                .accessibilityHint("Puts this card at the end")
            Spacer()
            Button("Open session", action: open)
        }
        .fontWeight(.medium)
        .frame(minHeight: 44)
        .layoutPriority(1)
        .task(id: session.row.chat) { if session.hasChat { await session.followChat() } }
    }

    private func open() { window.open = session.id }
}

/// Claude's last reply: why it asks, or what it has done
private struct LastWords: View {
    let session: SessionModel

    var body: some View {
        if let blocks = last {
            ScrollView {
                MarkdownView(blocks: blocks).frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.top)
        } else if session.hasChat, !session.chatLoaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !session.hasChat {
            Text(session.summary).foregroundStyle(.secondary)
        }
    }

    private var last: [MarkdownBlock]? {
        for block in session.chat.reversed() { if case let .reply(_, blocks) = block { return blocks } }
        return nil
    }
}

/// What else goes on, each in one tile that unfolds
private struct HomeTiles: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        // Times such as "16 min" go on
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            HStack(spacing: 12) {
                // Waiting sessions have cards; what only a file names has none
                let waiting = lines(.waiting).filter { $0.session == nil }
                if !waiting.isEmpty { Tile(part: .waiting, title: "\(waiting.count) more, not sessions", lines: waiting) }
                let running = lines(.running)
                Tile(part: .running, title: running.isEmpty ? "Nothing runs" : "\(running.count) running", lines: running)
                let failed = lines(.failed)
                if !failed.isEmpty { Tile(part: .failed, title: "\(failed.count) failed", lines: failed) }
                let results = lines(.results)
                if !results.isEmpty {
                    Tile(part: .results, title: results.count == 1 ? "1 new result" : "\(results.count) new results", lines: results)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func lines(_ part: GroupPart) -> [GroupLine] {
        app.groups.flatMap { group in
            group.lines(part, app).map {
                // Both halves count their lines from 0
                GroupLine(id: "\(group.id) \($0.id)", title: $0.title, detail: $0.detail, since: $0.since, session: $0.session)
            }
        }
    }
}

private struct Tile: View {
    let part: GroupPart
    let title: String
    let lines: [GroupLine]
    @State private var open = false
    @Environment(WindowModel.self) private var window

    var body: some View {
        Button { open = true } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if part != .running || !lines.isEmpty { StatusMark(state: part.state) }
                    Text(title).fontWeight(.semibold)
                }
                Text(lines.first?.title ?? " ").font(.subheadline).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
            .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .disabled(lines.isEmpty)
        .accessibilityIdentifier("tile \(part.title)")
        .popover(isPresented: $open) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(part.title).font(.headline)
                    ForEach(lines) { LineView(part: part, line: $0, open: false) }
                }
                .padding(18)
            }
            .frame(minWidth: 320, idealWidth: 380, maxHeight: 460)
        }
        .onChange(of: window.open) { open = false }
    }
}
