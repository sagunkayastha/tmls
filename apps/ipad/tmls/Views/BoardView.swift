import SwiftUI

/// Main, all or waiting: the same choice over the list and over the board
struct TabPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        let waiting = app.waiting.count
        Picker("Sessions", selection: Binding(get: { window.tab }, set: { tab in withAnimation(.smooth) { window.chosenTab = tab } })) {
            ForEach(WindowModel.Tab.allCases, id: \.self) { tab in
                Text(tab == .waiting && waiting > 0 ? "\(tab.title) \(waiting)" : tab.title).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("tabs")
    }
}

/// Why a tab is empty
struct EmptyTab: View {
    let tab: WindowModel.Tab

    var body: some View {
        switch tab {
        case .main:
            ContentUnavailableView("No main session runs", systemImage: "person.2",
                                   description: Text("Choose them under Hosts, Start and overview."))
        case .all:
            ContentUnavailableView("No sessions", systemImage: "rectangle.stack")
        case .waiting:
            ContentUnavailableView("Nothing waits for you", systemImage: "checkmark.circle")
        }
    }
}

/// The page behind the Overview button: the two halves, or the board
struct OverviewPage: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        if app.hosts.isEmpty {
            OverviewView()
        } else {
            VStack(spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { choices }
                    VStack(spacing: 8) { choices }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                if window.showsBoard { BoardView() } else { OverviewView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Color(.systemGroupedBackground).ignoresSafeArea() }
        }
    }

    @ViewBuilder private var choices: some View {
        Picker("View", selection: Binding(get: { window.showsBoard }, set: { board in withAnimation(.smooth) { window.showsBoard = board } })) {
            Text("Overview").tag(false)
            Text("Board").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(width: 240)
        .accessibilityIdentifier("overviewOrBoard")
        if window.showsBoard {
            Spacer(minLength: 0)
            TabPicker().frame(width: 300)
        }
    }
}

/// A card for each session, in an order that stays; the question that waits longest is large on top
private struct BoardView: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        let sessions = window.sessions(in: window.tab)
        let machines = window.tab == .main ? [] : window.machines(in: window.tab)
        let oldest = sessions.filter { $0.row.state == .waiting }.max { ($0.row.quiet ?? 0) < ($1.row.quiet ?? 0) }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let oldest { OldestCard(session: oldest) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
                    if window.tab == .main {
                        ForEach(sessions) { BoardCard(session: $0, namesHost: true) }
                    } else {
                        ForEach(machines, id: \.host.id) { machine in
                            Section {
                                ForEach(machine.sessions) { BoardCard(session: $0, namesHost: false) }
                            } header: {
                                MachineHeading(host: machine.host, count: machine.sessions.count)
                                    .padding(.horizontal, 6)
                                    .padding(.top, 8)
                                    .accessibilityIdentifier("board machine \(machine.host.shortName)")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .animation(.smooth, value: sessions.map(\.id))
        }
        .overlay { if sessions.isEmpty, machines.isEmpty { EmptyTab(tab: window.tab) } }
        .refreshable { app.refresh() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("board")
    }
}

private struct OldestCard: View {
    let session: SessionModel
    @Environment(WindowModel.self) private var window

    var body: some View {
        Button { withAnimation(.smooth) { window.open = session.id } } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    StatusMark(state: .waiting)
                    Text([session.row.name, session.hostLabel].compactMap(\.self).joined(separator: " on ")).foregroundStyle(.secondary)
                }
                if case let .permission(dialog) = session.asking {
                    Text(dialog.question).font(.title2.bold())
                    Text(dialog.lines.joined(separator: "\n").trimmingCharacters(in: .newlines))
                        .font(.callout.monospaced())
                        .lineLimit(5)
                } else {
                    Text(session.summary).font(.title2.bold())
                }
                Label("Go to the question", systemImage: "arrow.right.circle")
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .background(.tint, in: .capsule)
                    .padding(.top, 4)
            }
            .multilineTextAlignment(.leading)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.16), in: .rect(cornerRadius: 26))
            .contentShape(.rect(cornerRadius: 26))
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityIdentifier("oldest question")
    }
}

private struct BoardCard: View {
    let session: SessionModel
    let namesHost: Bool
    @Environment(WindowModel.self) private var window

    var body: some View {
        let waits = session.row.state == .waiting
        Button { withAnimation(.smooth) { window.open = session.id } } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    StatusMark(state: session.row.state)
                    Text(session.row.state.words).font(.subheadline)
                }
                Text(session.row.name).font(.headline).lineLimit(1)
                if namesHost, let host = session.hostLabel { Text(host).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                Text(session.summary).font(.subheadline).lineLimit(2)
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
            .overlay { if waits { RoundedRectangle(cornerRadius: 22).strokeBorder(.orange, lineWidth: 2) } }
            .opacity(session.hostState == .online ? 1 : 0.55)
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityIdentifier("board \(session.row.name)")
    }
}
