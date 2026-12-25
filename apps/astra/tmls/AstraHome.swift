import SwiftUI

struct AstraRail: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multi
    @State private var search = ""
    private enum Filter: String, CaseIterable {
        case all = "All"
        case waiting = "Waiting"
        case drafts = "Drafts"
    }
    @State private var filter = Filter.all
    @State private var hold = ListHold()
    @State private var snapshot: Overview?

    private func visible(_ overview: Overview) -> [Overview.Entry] {
        overview.entries.filter { session in
            (filter != .waiting || session.row.state == .waiting) &&
            (filter != .drafts || !session.draft.isEmpty) &&
            (search.isEmpty || session.row.name.localizedCaseInsensitiveContains(search)
             || session.hostLabel.localizedCaseInsensitiveContains(search))
        }.sorted { $0.row.name.localizedStandardCompare($1.row.name) == .orderedAscending }
    }

    var body: some View {
        let overview = snapshot ?? Overview(app)
        let rows = visible(overview)
        List {
            Button { window.showToday() } label: {
                Label("Inbox", systemImage: "tray.full")
                    .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            }
            .badge(overview.waiting.count)
            .accessibilityIdentifier("today")
            Picker("Show sessions", selection: $filter) {
                ForEach(Filter.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("sessionFilter")
            ForEach(overview.hosts) { host in
                Section(host.label) {
                    if host.problem != nil { HostProblemRow(host: host) }
                    ForEach(rows.filter { $0.id.host == host.id }) { session in
                        row(session)
                    }
                }
            }
            if rows.isEmpty && !overview.hosts.isEmpty {
                Text(filter == .drafts ? "No saved drafts" : "No matching sessions")
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Astra")
        .searchable(text: $search, prompt: "Session or computer")
        .toolbar {
            Button("Hosts", systemImage: "server.rack") { window.showsHosts = true }
        }
        .holdOverview(overview, snapshot: $snapshot, hold: hold)
        .refreshable { app.refresh() }
    }

    private func row(_ session: Overview.Entry) -> some View {
        Button {
            guard let session = session.resolve(in: app) else { return }
            if filter != .all && session.hasChat { window.show(.chat, of: session) }
            window.open = session.id
            window.compactColumn = .detail
        } label: {
            HStack(spacing: 12) {
                Image(systemName: session.railIcon)
                    .font(.body.weight(.medium))
                    .foregroundStyle(session.row.state == .waiting ? Color.orange : Color.secondary)
                    .frame(width: 32, height: 32)
                    .background(session.row.state == .waiting ? Color.orange.opacity(0.13) : Color.secondary.opacity(0.08),
                                in: .circle)
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.row.name).font(.headline).lineLimit(1)
                    Text(filter == .drafts ? session.draft : session.railCaption)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if !session.draft.isEmpty {
                    Image(systemName: "pencil").font(.caption).foregroundStyle(Color.indigo)
                        .accessibilityLabel("Saved draft")
                }
                if session.row.unread { Circle().fill(.blue).frame(width: 7, height: 7) }
            }
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .listRowBackground(RoundedRectangle(cornerRadius: 16)
            .fill(window.open == session.id ? Color.indigo.opacity(0.16) : Color.clear))
        .accessibilityIdentifier("session \(session.row.name)")
        .contextMenu {
            if multi {
                Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                    guard session.resolve(in: app) != nil else { return }
                    openWindow(id: "main", value: session.id)
                }
            }
        }
    }
}

struct AstraHome: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @State private var hold = ListHold()
    @State private var held: Overview?
    @State private var expanded = false

    var body: some View {
        let overview = held ?? Overview(app)
        let queue = overview.waiting
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if overview.hosts.isEmpty {
                    ContentUnavailableView {
                        Label("Connect a computer", systemImage: "laptopcomputer")
                    } description: {
                        Text("Use SSH to open your tmux sessions.")
                    } actions: {
                        Button("Add a host") { window.showsHosts = true }.buttonStyle(.glassProminent)
                    }
                } else {
                    if queue.isEmpty {
                        Label(overview.hosts.allSatisfy { $0.online } ? "All caught up" : "Checking sessions",
                              systemImage: overview.hosts.allSatisfy { $0.online } ? "checkmark.circle" : "antenna.radiowaves.left.and.right")
                            .font(.title.bold())
                    } else {
                        HStack {
                            Text("\(queue.count) waiting for you").font(.title2.bold())
                            Spacer()
                            Text("Oldest first").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(overview.hosts.filter { $0.problem != nil }) { host in HostProblemRow(host: host) }
                    ForEach(Array(queue.prefix(expanded ? queue.count : 3))) { session in
                        request(session, first: session.id == queue.first?.id)
                    }
                    if queue.count > 3 {
                        Button(expanded ? "Show fewer" : "Show \(queue.count - 3) more") {
                            withAnimation(.smooth(duration: 0.22)) { expanded.toggle() }
                        }
                    }
                    ForEach(overview.hosts.filter { $0.hasDay }) { host in
                        DayBrief(host: host)
                    }
                    let running = overview.entries.filter { $0.row.state == .running }
                    if !running.isEmpty {
                        DisclosureGroup("\(running.count) running") {
                            ForEach(running) { session in
                                Button("\(session.row.name) · \(session.hostLabel)") {
                                    if session.resolve(in: app)?.row.state == .running { window.open = session.id }
                                }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 760, alignment: .leading).padding(28)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Inbox")
        .navigationBarTitleDisplayMode(.inline)
        .holdOverview(overview, snapshot: $held, hold: hold)
        .refreshable {
            app.refresh()
            for host in app.hosts { await host.readDay() }
        }
    }

    private func request(_ session: Overview.Entry, first: Bool) -> some View {
        Button {
            guard let session = session.resolve(in: app), session.row.state == .waiting else { return }
            if session.hasChat { window.show(.chat, of: session) }
            window.open = session.id
        } label: {
            if first {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label(session.row.name, systemImage: session.railIcon)
                            .font(.headline)
                        Text(session.hostLabel).foregroundStyle(.secondary)
                        Spacer()
                        WaitTime(session: session)
                    }
                    Text(session.requestTitle)
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = session.requestDetail {
                        Text(detail).font(.callout.monospaced()).lineLimit(2)
                            .foregroundStyle(.secondary)
                    }
                    Label("Open session", systemImage: "arrow.up.right")
                        .font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .background(Color.indigo.gradient, in: .capsule)
                }
                .padding(22)
                .background(LinearGradient(colors: [Color.indigo.opacity(0.14), Color.indigo.opacity(0.04)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: .rect(cornerRadius: 26))
                .overlay { RoundedRectangle(cornerRadius: 26).stroke(Color.indigo.opacity(0.2)) }
            } else {
                HStack(spacing: 14) {
                    Image(systemName: session.railIcon).foregroundStyle(.orange).frame(width: 26)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.requestTitle).font(.headline).lineLimit(2)
                        Text("\(session.row.name) · \(session.hostLabel)").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    WaitTime(session: session)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10).frame(minHeight: 55).contentShape(.rect)
            }
        }
        .multilineTextAlignment(.leading)
        .buttonStyle(.plain)
        .accessibilityIdentifier(first ? "openWaiting" : "request \(session.row.name)")
    }
}

private struct WaitTime: View {
    let session: Overview.Entry
    var body: some View {
        if let seconds = session.row.quiet {
            Group {
                if seconds < 60 { Text("Just now") }
                else {
                    Text(Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes],
                                                                     width: .abbreviated, maximumUnitCount: 1)))
                }
            }
            .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

private struct DayBrief: View {
    let host: Overview.Host
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Divider()
            Text("Today · \(host.label)").font(.title2.bold())
            if let problem = host.dayProblem { Text(problem).foregroundStyle(.secondary) }
            if let day = host.day {
                BriefSection(title: "Needs you", block: day.needs)
                BriefSection(title: "Failed", block: day.failed)
                BriefSection(title: "Results", block: day.results)
            }
        }
        .task(id: "\(host.model.state == .online) \(host.model.address.dayFolder ?? "")") {
            while !Task.isCancelled && host.model.state == .online {
                await host.model.readDay()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}

private struct BriefSection: View {
    let title: String
    let block: HomeBlock
    @State private var all = false

    var body: some View {
        if !block.items.isEmpty || block.problem != nil {
            HStack {
                Text(title).font(.headline)
                if let raw = block.updated, let date = ISO8601DateFormatter().date(from: raw),
                   let minutes = block.oldAfterMin {
                    Text("\(Date.now.timeIntervalSince(date) > Double(minutes) * 60 ? "Old, from" : "As of") \(date.formatted())")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let problem = block.problem { Text(problem).foregroundStyle(.secondary) }
            ForEach(Array(block.items.prefix(all ? block.items.count : 3).enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading) {
                    Text(item.title)
                    if let detail = item.detail { Text(detail).foregroundStyle(.secondary) }
                    if let label = item.label { Text(label).font(.caption) }
                }
            }
            if block.items.count > 3 {
                Button(all ? "Show fewer" : "Show all") { all.toggle() }
            }
        }
    }
}

extension SessionModel {
    var railIcon: String {
        switch row.state {
        case .waiting:
            if case .permission = asking { return "hand.raised" }
            return "questionmark.bubble"
        case .running: return "play.fill"
        case .done: return "checkmark"
        case .idle: return "moon"
        case .error: return "exclamationmark.triangle"
        }
    }

    var railCaption: String {
        if hostState != .online { return "Disconnected" }
        if case .permission(let dialog) = asking { return dialog.title }
        return row.state.words
    }

    var requestTitle: String {
        if case .permission(let dialog) = asking { return dialog.question }
        if asking == .unclear { return "Choose an answer in the terminal" }
        return row.title ?? row.reason ?? "Check the session"
    }

    var requestDetail: String? {
        if case .permission(let dialog) = asking {
            return dialog.lines.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? dialog.title
        }
        return row.title
    }

    var summary: String {
        if case .permission(let dialog) = asking { return dialog.question }
        return row.reason ?? row.title ?? row.state.words
    }

    var subtitle: String {
        hostState == .online ? "\(hostLabel) · \(row.state.words)" : "\(hostLabel) · Disconnected"
    }
}

struct HostProblemRow: View {
    let host: Overview.Host

    var body: some View {
        if let problem = host.problem {
            DisclosureGroup {
                Text(problem.detail).textSelection(.enabled)
                Button("Try again") { host.model.refresh() }
            } label: {
                Label("\(host.label) · \(problem.title)", systemImage: "wifi.exclamationmark")
                    .font(.subheadline)
            }
        }
    }
}

extension View {
    /// Take the snapshot from the rendered view immediately, before new model data arrives.
    @MainActor func holdOverview(_ rendered: Overview, snapshot: Binding<Overview?>, hold: ListHold) -> some View {
        gesture(TouchWatch { down in
            if down && snapshot.wrappedValue == nil { snapshot.wrappedValue = rendered }
            hold.touch(down)
        })
        .onContinuousHover { phase in
            // An idle pointer must not freeze an empty list through the first connection.
            if case .active = phase {
                if snapshot.wrappedValue == nil { snapshot.wrappedValue = rendered }
                hold.hover(true)
                hold.hover(false)
            }
        }
        .onChange(of: hold.holds) { _, active in
            if !active { snapshot.wrappedValue = nil }
        }
    }
}
