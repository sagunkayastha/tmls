import SwiftUI

/// Look A: the open session or the overview. The list and the files slide in over it.
struct SplitLook: View {
    @Environment(WindowModel.self) private var window

    var body: some View {
        NavigationStack { DetailView(open: window.open) }
    }
}

/// All sessions, in the panel on the left. A tap opens one.
struct SessionList: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var severalWindows
    @State private var hold = ListHold()
    /// The rows as they were when the hold began
    @State private var held: ListRows?
    @State private var search = ""
    private var words: String { search.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(spacing: 0) {
            // The rows end under the bar and do not run on behind it, so nothing shines through its glass
            Color.clear.frame(height: 1)
            list
        }
        .background { theme.page.colour.ignoresSafeArea() }
    }

    private var list: some View {
        let rows = held ?? current
        return List {
            // It scrolls away with the rows
            TabPicker()
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            ForEach(app.hosts.filter { rows.problems.contains($0.id) }) { host in
                HostProblemRow(host: host)
            }
            ForEach(rows.sections) { section in
                let found = section.sessions
                if section.id != nil || !found.isEmpty {
                    let folds = section.id.map { app.preferences.folded.contains($0) } ?? false
                    Section {
                        ForEach(found, id: \.self) { id in
                            if let session = app.session(id) {
                                Button { withAnimation(.snappy(duration: 0.3)) { choose(id) } } label: {
                                    SessionRowView(session: session, namesHost: section.id == nil).contentShape(.rect)
                                }
                                    .buttonStyle(.plain)
                                    .hoverEffect()
                                    .listRowBackground(RoundedRectangle(cornerRadius: 14)
                                        .fill(window.open == id ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear)))
                                    .accessibilityAddTraits(window.open == id ? .isSelected : [])
                                    .accessibilityIdentifier("session \(session.row.name)")
                                    .contextMenu {
                                        if severalWindows {
                                            Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                                                openWindow(id: "main", value: session.id)
                                            }
                                        }
                                        if session.canEnd {
                                            Button("End Session…", systemImage: "xmark.circle", role: .destructive) { window.ending = session.id }
                                        }
                                    }
                            } else {
                                // Ended while the rows are held: its place stays until they move again
                                Text("Ended").foregroundStyle(.secondary).padding(.vertical, 12)
                            }
                        }
                    } header: {
                        if let host = app.hosts.first(where: { $0.id == section.id }) {
                            MachineHeading(host: host, count: section.count, waits: section.waits, folds: folding ? folds : nil) {
                                withAnimation(.snappy(duration: 0.3)) { fold(host.id) }
                            }
                            .accessibilityIdentifier("machine \(host.shortName)")
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        // The bar with the search has room of its own
        .contentMargins(.top, 0, for: .scrollContent)
        .ground(theme.page)
        .animation(.smooth, value: rows)
        .gesture(TouchWatch { hold.touch($0) })
        .onHover { hold.hover($0) }
        .onChange(of: hold.holds) { _, holds in held = holds ? current : nil }
        .refreshable { app.refresh() }
        .overlay { if rows.sections.allSatisfy({ $0.id == nil && $0.sessions.isEmpty }), rows.problems.isEmpty {
            // The tabs under it can be tapped
            Group { if words.isEmpty { EmptyTab(tab: window.tab) } else { ContentUnavailableView.search(text: words) } }
                .allowsHitTesting(false)
        } }
        // In all sessions, whatever the tab
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Session or computer")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        // Another tab is meant to change the rows, also under the finger that chose it
        .onChange(of: window.tab) {
            search = ""
            if held != nil { held = current }
        }
        .onChange(of: search) { if held != nil { held = current } }
        .onChange(of: app.preferences.folded) { if held != nil { held = current } }
        .navigationTitle("Sessions")
        // The same height at every place of the list
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { LookMenu(window: window) }
            ToolbarItem(placement: .topBarTrailing) {
                Button { window.showsNew = true } label: { BarLabel("New Session", "plus") }
                    .tint(Color.primary)
                    .disabled(app.hosts.isEmpty)
                    .accessibilityIdentifier("newSession")
            }
        }
    }

    /// Only in All: the other tabs and the search show what they find
    private var folding: Bool { window.tab == .all && words.isEmpty }

    private func fold(_ host: HostModel.ID) {
        if app.preferences.folded.remove(host) == nil { app.preferences.folded.insert(host) }
    }

    private func choose(_ id: SessionID) {
        window.open = id
        window.leaveList()
    }

    private var current: ListRows {
        let tab = window.tab
        guard tab != .main || !words.isEmpty else {
            return ListRows(problems: app.hosts.filter { $0.problem != nil }.map(\.id),
                            sections: [ListRows.Section(id: nil, sessions: window.sessions(in: tab).map(\.id), count: 0, waits: 0)])
        }
        return ListRows(problems: [], sections: (words.isEmpty ? window.machines(in: tab) : window.found(words)).map { machine in
            let hidden = folding && app.preferences.folded.contains(machine.host.id)
            // What waits comes first
            return ListRows.Section(id: machine.host.id, sessions: hidden ? [] : SessionState.sections.flatMap { state in
                machine.sessions.filter { $0.row.state == state }.map(\.id)
            }, count: machine.sessions.count, waits: machine.sessions.count(where: \.waits))
        })
    }
}

/// Which rows the list has, and in which order
private struct ListRows: Equatable {
    struct Section: Identifiable, Equatable {
        /// The computer; none: the main sessions, in their own order
        let id: HostModel.ID?
        let sessions: [SessionID]
        /// Also of those that are folded away
        let count: Int
        let waits: Int
    }

    /// Only for the main sessions: else the headings say it
    let problems: [HostModel.ID]
    let sections: [Section]
}

/// Over the sessions of a computer: its name, how many they are, and what is wrong with it
struct MachineHeading: View {
    let host: HostModel
    let count: Int
    var waits = 0
    /// Whether its sessions are folded away; `nil` where they cannot be
    var folds: Bool?
    var fold: () -> Void = {}
    @State private var showsDetail = false

    var body: some View {
        HStack(spacing: 8) {
            if let folds {
                Button(action: fold) {
                    HStack(spacing: 6) {
                        name
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(folds ? 0 : 90))
                    }
                    .frame(minHeight: 32)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect()
                .accessibilityLabel(host.shortName)
                .accessibilityValue(folds ? "Folded, \(count) sessions, \(waits) waiting" : "Unfolded, \(count) sessions")
                .accessibilityIdentifier("fold \(host.shortName)")
            } else {
                name
            }
            if let problem = host.problem {
                Button { showsDetail = true } label: {
                    Label(problem.title, systemImage: "wifi.exclamationmark").font(.subheadline).lineLimit(1)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect()
                .popover(isPresented: $showsDetail) { HostProblemDetail(host: host) { showsDetail = false } }
            } else if host.state == .connecting {
                Text("Connecting").font(.subheadline)
            }
            Spacer(minLength: 8)
            if folds == true, waits > 0 {
                StatusMark(state: .waiting).accessibilityLabel("\(waits) waiting").accessibilityIdentifier("folded waits")
            }
            Text(count, format: .number).contentTransition(.numericText())
        }
        // All of the line, not only the name
        .contentShape(.rect)
        .onTapGesture { if folds != nil { fold() } }
        .foregroundStyle(.secondary)
        .textCase(nil)
        .accessibilityElement(children: .contain)
    }

    private var name: some View { Text(host.shortName).fontWeight(.semibold).foregroundStyle(.primary) }
}

private struct HostProblemDetail: View {
    let host: HostModel
    let close: () -> Void

    var body: some View {
        // Solved while this is open
        let problem = host.problem ?? ("Connected", "The host is connected again.")
        VStack(alignment: .leading, spacing: 12) {
            Text(problem.title).font(.headline)
            Text(problem.detail).font(.callout).textSelection(.enabled)
            Button("Try again") {
                close()
                host.refresh()
            }
            .prominent()
        }
        .padding(20)
        .frame(maxWidth: 420, alignment: .leading)
    }
}

struct SessionRowView: View {
    let session: SessionModel
    /// Not under a heading that says it
    let namesHost: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            StatusMark(state: session.row.state)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(session.row.name)
                        .fontWeight(session.row.unread || session.row.state == .waiting ? .semibold : .medium)
                    Spacer(minLength: 8)
                    if namesHost, let host = session.hostLabel { Text(host).font(.footnote).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                Text(session.summary)
                    .font(.subheadline)
                    .foregroundStyle(session.row.state == .waiting ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        // As it was when last heard of
        .opacity(session.hostState == .online ? 1 : 0.55)
        .accessibilityElement(children: .combine)
    }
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
        var words = row.agent?.capitalized ?? "Shell"
        if let hostLabel { words += " on \(hostLabel)" }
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
                    Text(host.shortName.prefix(1).uppercased() + host.shortName.dropFirst())
                    Text(problem.title).font(.subheadline).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "wifi.exclamationmark").foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .popover(isPresented: $showsDetail) { HostProblemDetail(host: host) { showsDetail = false } }
    }
}
