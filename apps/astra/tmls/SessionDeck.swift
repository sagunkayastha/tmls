import SwiftUI

/// Keep tile positions independent of changing activity. Only the lead card
/// has priority order, and its target stays fixed through a touch or hover.
struct SessionDeck: View {
    let focus: Bool
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hold = ListHold()
    @State private var frozen: [SessionID]?
    @Binding var selected: SessionID?
    @State private var pinned: SessionID?

    private var tiles: [SessionID] {
        app.hosts.flatMap { host in
            host.sessions.map(\.id).sorted { $0.name < $1.name }
        }
    }

    private var oldest: SessionID? {
        app.waiting.max { ($0.row.quiet ?? 0) < ($1.row.quiet ?? 0) }?.id
    }

    private var current: SessionID? {
        if focus, let selected, app.session(selected)?.row.state == .waiting { return selected }
        return oldest
    }

    var body: some View {
        let ids = frozen ?? tiles
        let lead = frozen == nil ? current : pinned
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let session = app.session(lead), session.row.state == .waiting {
                    request(session)
                } else if frozen != nil && lead != nil {
                    Label("This request has ended", systemImage: "checkmark.circle")
                        .font(.title2.bold())
                } else {
                    Label(app.hosts.allSatisfy { $0.state == .online }
                          ? "Nothing waiting" : "Waiting for a connection",
                          systemImage: "tray")
                        .font(.title2.bold())
                }
                ForEach(app.hosts.filter { $0.problem != nil }) { host in
                    HostProblemRow(host: host)
                }
                if !focus {
                    Text("All sessions").font(.headline).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 300 : 238),
                                                 spacing: 16)], spacing: 16) {
                        ForEach(ids, id: \.self) { id in
                            if let session = app.session(id) {
                                tile(session)
                            } else {
                                Text("Ended").frame(minHeight: 152)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: focus ? 640 : 1100, alignment: .leading)
            .padding(22)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(focus ? "Focus" : "Board")
        .navigationSubtitle("\(app.waiting.count) waiting")
        .refreshable { app.refresh() }
        .onChange(of: current, initial: true) { _, id in
            if focus { selected = id }
        }
        .gesture(TouchWatch { hold.touch($0) })
        .onHover { hold.hover($0) }
        .onChange(of: hold.holds) { _, active in
            frozen = active ? tiles : nil
            pinned = active ? current : nil
        }
    }

    private func review(_ session: SessionModel) {
        if session.hasChat { window.show(.chat, of: session) }
        window.open = session.id
    }

    private func request(_ session: SessionModel) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Label("\(session.row.name) · \(session.hostLabel)", systemImage: session.railIcon)
                    .font(.headline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("focusDestination")
                Text(session.requestTitle)
                    .font(.system(focus ? .largeTitle : .title2, design: .rounded, weight: .bold))
                if let detail = session.requestDetail {
                    Text(detail).font(.body.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(focus ? 5 : 2, reservesSpace: true)
                }
            }
            .id(session.id)
            .transition(.opacity)
            Button("Review question", systemImage: "arrow.right.circle") { review(session) }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .accessibilityIdentifier("reviewQuestion")
            if focus, let next = app.nextQuestion(after: session.id) {
                Button("Skip to next question", systemImage: "forward.end") {
                    // A deliberate skip overrides the pointer hold, even on a trackpad.
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        selected = next.id
                        if frozen != nil { pinned = next.id }
                    }
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("skipQuestion")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.indigo.opacity(0.09), in: .rect(cornerRadius: 28))
    }

    private func tile(_ session: SessionModel) -> some View {
        Button {
            if session.row.state == .waiting { review(session) }
            else { window.open = session.id }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    StatusMark(state: session.row.state)
                    Text(session.row.state.words).font(.subheadline.weight(.medium))
                }
                Text(session.row.name).font(.title3.bold()).lineLimit(1)
                Text(session.hostLabel).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                Text(session.summary).lineLimit(2, reservesSpace: true)
            }
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
            .overlay {
                if session.row.state == .waiting {
                    RoundedRectangle(cornerRadius: 22).stroke(.orange.opacity(0.65), lineWidth: 2)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tile \(session.row.name)")
    }
}
