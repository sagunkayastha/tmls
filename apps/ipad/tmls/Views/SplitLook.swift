import SwiftUI

/// Look A: the list beside the open session
struct SplitLook: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        @Bindable var window = window
        NavigationSplitView(columnVisibility: $window.columns, preferredCompactColumn: $window.compactColumn) {
            SessionList()
                .navigationSplitViewColumnWidth(min: 280, ideal: 330, max: 420)
        } detail: {
            NavigationStack {
                if let session = app.session(window.open) {
                    SessionDetail(session: session).id(session.id)
                } else {
                    TodayView()
                }
            }
        }
    }
}

private enum Place: Hashable {
    case today
    case session(SessionID)
}

struct SessionList: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var severalWindows
    @Environment(\.horizontalSizeClass) private var width
    @State private var hold = ListHold()
    /// The rows as they were when the hold began
    @State private var held: ListRows?

    var body: some View {
        let rows = held ?? current
        List(selection: place) {
            Label("Today", systemImage: "sun.max")
                .tag(Place.today)
                .accessibilityIdentifier("today")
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
                                    .tag(Place.session(session.id))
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
                            // Orange letters are too pale to read: the marks in the rows have the colour
                            Text(state.words).fontWeight(state == .waiting ? .semibold : nil)
                            Spacer()
                            Text(found.count, format: .number).contentTransition(.numericText())
                        }
                        .foregroundStyle(state == .waiting ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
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

    /// In one column nothing is chosen while the list itself is in front
    private var place: Binding<Place?> {
        Binding {
            if let open = window.open { .session(open) } else { width == .compact ? nil : .today }
        } set: { place in
            switch place {
            case let .session(id): window.open = id
            case .today: window.showToday()
            case nil: window.open = nil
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
    /// Increased on the coloured background of the chosen row, where grey is too pale
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            StatusMark(state: session.row.state)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(session.row.name)
                        .fontWeight(session.row.unread || session.row.state == .waiting ? .semibold : .medium)
                    Spacer(minLength: 8)
                    Text(session.hostLabel).font(.footnote).foregroundStyle(quiet)
                }
                .lineLimit(1)
                Text(session.summary)
                    .font(.subheadline)
                    .foregroundStyle(session.row.state == .waiting ? AnyShapeStyle(.primary) : quiet)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("session \(session.row.name)")
    }

    private var quiet: AnyShapeStyle { prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary) }
}

extension SessionModel {
    /// The second line of a row
    var summary: String {
        if case let .permission(dialog) = asking {
            guard let first = dialog.lines.firstIndex(where: { !$0.isEmpty }) else { return dialog.title }
            // Not the backslash of a command that goes on, but that it does
            let line = dialog.lines[first].trimmingCharacters(in: .whitespaces)
            return line.hasSuffix("\\") ? line.dropLast().trimmingCharacters(in: .whitespaces) + " …" : line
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
