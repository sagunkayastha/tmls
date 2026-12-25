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
    @State private var frozen: Overview?
    @Binding var selected: SessionID?

    var body: some View {
        let overview = frozen ?? Overview(app)
        let tiles = overview.tiles.filter { overview.visible($0, in: window.tab) }
        let lead = focus ? (overview.waiting.first { $0.id == selected } ?? overview.waiting.first)
                         : overview.waiting.first { overview.visible($0, in: window.tab) }
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !focus {
                    SessionTabs(count: overview.waiting.count)
                        .frame(maxWidth: 460).frame(maxWidth: .infinity)
                }
                if let lead {
                    request(lead, next: overview.next(after: lead.id))
                } else if !focus && window.tab == .main && tiles.isEmpty {
                    ContentUnavailableView {
                        Label("No main sessions connected", systemImage: "person.2")
                    } actions: {
                        Button("Show all sessions") { window.tab = .all }
                        Button("Settings") { window.showsHosts = true }
                    }
                } else if focus || tiles.isEmpty {
                    Label(overview.hosts.allSatisfy { $0.online }
                          ? "Nothing waiting" : "Waiting for a connection",
                          systemImage: "tray")
                        .font(.title2.bold())
                }
                ForEach(overview.hosts.filter { $0.problem != nil }) { host in
                    HostProblemRow(host: host)
                }
                if !focus {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 300 : 238),
                                                 spacing: 16)], spacing: 16) {
                        ForEach(tiles) { session in tile(session) }
                    }
                }
            }
            .frame(maxWidth: focus ? 640 : 1100, alignment: .leading)
            .padding(22)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(focus ? "Focus" : "Board")
        .navigationSubtitle("\(overview.waiting.count) waiting")
        .refreshable { app.refresh() }
        .onChange(of: lead?.id, initial: true) { _, id in
            if focus { selected = id }
        }
        .holdOverview(overview, snapshot: $frozen, hold: hold)
    }

    private func review(_ entry: Overview.Entry) {
        guard let session = entry.resolve(in: app), session.row.state == .waiting else { return }
        if session.hasChat { window.show(.chat, of: session) }
        window.open = session.id
    }

    private func request(_ session: Overview.Entry, next: Overview.Entry?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Label(session.destination, systemImage: session.railIcon)
                    .font(.headline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("focusDestination \(session.row.name)")
                Text(session.requestTitle)
                    .font(.system(focus ? .largeTitle : .title2, design: .rounded, weight: .bold))
                if let detail = session.requestDetail {
                    Text(detail).font(.body.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(focus ? 5 : 2)
                }
            }
            .id(session.id)
            .transition(.opacity)
            Button("Review question", systemImage: "arrow.right.circle") { review(session) }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .accessibilityIdentifier("reviewQuestion")
            if focus, let next {
                Button("Skip to next question", systemImage: "forward.end") {
                    // A deliberate skip overrides the pointer hold, even on a trackpad.
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        selected = next.id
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

    private func tile(_ session: Overview.Entry) -> some View {
        Button {
            if session.row.state == .waiting { review(session) }
            else if session.resolve(in: app) != nil { window.showChat(session.id) }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    StatusMark(state: session.row.state)
                    Text(session.row.state.words).font(.subheadline.weight(.medium))
                }
                Text(session.row.name).font(.title3.bold()).lineLimit(1)
                if !session.hostLabel.isEmpty { Text(session.hostLabel).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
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
