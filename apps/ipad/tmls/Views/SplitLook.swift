import SwiftUI

/// Look A: the list beside the open session
struct SplitLook: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        @Bindable var window = window
        NavigationSplitView(columnVisibility: $window.columns) {
            SessionList()
                .navigationSplitViewColumnWidth(min: 280, ideal: 330, max: 420)
        } detail: {
            NavigationStack {
                if let session = app.session(window.open) {
                    SessionDetail(session: session).id(session.id)
                } else {
                    NothingOpen()
                }
            }
        }
    }
}

struct NothingOpen: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        if app.hosts.isEmpty {
            ContentUnavailableView {
                Label("No hosts yet", systemImage: "server.rack")
            } description: {
                Text("Add a computer with tmux that you reach over SSH.")
            } actions: {
                Button("Add a host") { window.showsHosts = true }.buttonStyle(.glassProminent)
            }
        } else if let next = app.nextQuestion(after: nil) {
            ContentUnavailableView {
                Label("\(app.waiting.count) waiting for you", systemImage: "questionmark.circle")
            } actions: {
                Button("Open \(next.row.name)") { window.nextQuestion() }.buttonStyle(.glassProminent)
            }
        } else {
            ContentUnavailableView("No session open", systemImage: "terminal",
                                   description: Text(app.hosts.allSatisfy { $0.state == .online } ? "Nothing waits for you." : "Not all hosts are connected."))
        }
    }
}

struct SessionList: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var severalWindows
    @State private var hold = ListHold()
    /// The rows as they were when the hold began
    @State private var held: ListRows?

    var body: some View {
        @Bindable var window = window
        let rows = held ?? current
        List(selection: $window.open) {
            ForEach(app.hosts.filter { rows.problems.contains($0.id) }) { host in
                HostProblemRow(host: host)
            }
            ForEach(rows.sections) { section in
                let state = section.id
                let found = section.sessions
                if !found.isEmpty {
                    Section {
                        ForEach(found, id: \.self) { id in
                            if let session = app.session(id) {
                                SessionRowView(session: session)
                                    .tag(session.id)
                                    .contextMenu {
                                        if severalWindows {
                                            Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                                                openWindow(id: "main", value: session.id)
                                            }
                                        }
                                    }
                            } else {
                                // Ended while the rows are held: its place stays until they move again
                                Text("Ended").foregroundStyle(.secondary).padding(.vertical, 12).selectionDisabled()
                            }
                        }
                    } header: {
                        HStack {
                            Text(state.words)
                            Spacer()
                            Text(found.count, format: .number).contentTransition(.numericText())
                        }
                        .foregroundStyle(state == .waiting ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .animation(.smooth, value: rows)
        .gesture(TouchWatch { hold.touch($0) })
        .onHover { hold.hover($0) }
        .onChange(of: hold.holds) { _, holds in held = holds ? current : nil }
        .refreshable { app.refresh() }
        .navigationTitle("Sessions")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Hosts", systemImage: "server.rack") { window.showsHosts = true }
            }
        }
    }

    private var current: ListRows {
        let sessions = app.sessions
        return ListRows(
            problems: app.hosts.filter { $0.problem != nil }.map(\.id),
            sections: SessionState.sections.map { state in
                ListRows.Section(id: state, sessions: sessions.filter { $0.row.state == state }.map(\.id))
            }
        )
    }
}

/// Which rows the list has, and in which order
private struct ListRows: Equatable {
    struct Section: Identifiable, Equatable {
        let id: SessionState
        let sessions: [SessionID]
    }

    let problems: [HostModel.ID]
    let sections: [Section]
}

struct SessionRowView: View {
    let session: SessionModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            StatusMark(state: session.row.state)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(session.row.name)
                        .fontWeight(session.row.unread || session.row.state == .waiting ? .semibold : .medium)
                    Spacer(minLength: 8)
                    Text(session.hostLabel).font(.footnote).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Text(session.summary)
                    .font(.subheadline)
                    .foregroundStyle(session.row.state == .waiting ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("session \(session.row.name)")
    }
}

extension SessionModel {
    /// The second line of a row
    var summary: String {
        if case let .permission(dialog) = asking {
            return dialog.lines.first { !$0.isEmpty }.map { $0.trimmingCharacters(in: .whitespaces) } ?? dialog.title
        }
        if row.state == .waiting, let reason = row.reason { return reason.prefix(1).uppercased() + reason.dropFirst() }
        return row.title ?? row.agent?.capitalized ?? "Shell"
    }

    /// Under the name in the bar
    var subtitle: String {
        var words = "\(row.agent?.capitalized ?? "Shell") on \(hostLabel)"
        if let context = row.context { words += ", context \(context) %" }
        return words
    }
}

struct HostProblemRow: View {
    let host: HostModel
    @State private var showsDetail = false

    var body: some View {
        // Solved while the rows are held: the row stays until they move again
        let problem = host.problem ?? ("Connected", "The host is connected again.")
        Button { showsDetail = true } label: {
            Label {
                VStack(alignment: .leading) {
                    Text(host.label)
                    Text(problem.title).font(.subheadline).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "wifi.exclamationmark").foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .selectionDisabled()
        .popover(isPresented: $showsDetail) {
            VStack(alignment: .leading, spacing: 12) {
                Text(problem.title).font(.headline)
                Text(problem.detail).font(.callout).textSelection(.enabled)
                Button("Try again") {
                    showsDetail = false
                    host.refresh()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(20)
            .frame(maxWidth: 420, alignment: .leading)
        }
    }
}
