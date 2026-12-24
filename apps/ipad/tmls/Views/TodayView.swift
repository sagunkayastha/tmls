import SwiftUI

/// Beside the list while no session is open: what waits for the user first, then their day
struct TodayView: View {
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
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    WaitingCard()
                    ForEach(app.hosts.filter { $0.address.dayFolder != nil }) { host in
                        DayOfHost(host: host)
                    }
                    RunningCard()
                }
                .frame(maxWidth: 820)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .refreshable {
                app.refresh()
                await readDays()
            }
            .navigationTitle(Text(.now, format: .dateTime.weekday(.wide)))
            .navigationSubtitle(connection)
            .navigationBarTitleDisplayMode(.inline)
            // Again when a host comes back or gets another folder, and every minute
            .task(id: app.hosts.map { "\($0.state == .online) \($0.address.dayFolder ?? "")" }) {
                while !Task.isCancelled {
                    await readDays()
                    try? await Task.sleep(for: .seconds(60))
                }
            }
        }
    }

    private func readDays() async {
        for host in app.hosts { await host.readDay() }
    }

    private var connection: String {
        let away = app.hosts.filter { $0.state != .online }.map(\.label)
        return away.isEmpty ? "Connected" : "Not connected: \(away.joined(separator: ", "))"
    }
}

/// The session that has waited longest, or that none does
private struct WaitingCard: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        let waiting = app.waiting.sorted { ($0.row.quiet ?? 0) > ($1.row.quiet ?? 0) }
        if let first = waiting.first {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Label {
                        Text(waiting.count == 1 ? "Waits for you" : "\(waiting.count) wait for you")
                    } icon: {
                        Image(systemName: "questionmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .orange)
                    }
                    .font(.headline)
                    Text("\(first.row.name) on \(first.hostLabel)").font(.title3.weight(.semibold))
                    Text(first.summary).foregroundStyle(.secondary).lineLimit(2)
                    if let quiet = first.row.quiet, quiet >= 60 {
                        Text("For \(Duration.seconds(quiet).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 1)))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Button("Open") { withAnimation(.smooth) { window.open = first.id } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("openWaiting")
            }
            .padding(18)
            .background(.orange.opacity(0.14), in: .rect(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.orange.opacity(0.5)) }
        } else if app.hosts.contains(where: { $0.state == .online }) {
            Card { Label("No session waits for you", systemImage: "checkmark.circle").foregroundStyle(.secondary) }
        }
    }
}

private struct RunningCard: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        let running = app.sessions.filter { $0.row.state == .running }
        if !running.isEmpty {
            Card {
                Text("Running").font(.headline)
                ForEach(running) { session in
                    Button { withAnimation(.smooth) { window.open = session.id } } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            StatusMark(state: .running)
                            Text(session.row.name)
                            Text(session.summary).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Text(session.hostLabel).font(.footnote).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect()
                }
            }
        }
    }
}

/// The files of one host. A part without entries is one quiet line, never an empty card.
private struct DayOfHost: View {
    let host: HostModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let problem = host.dayProblem {
                Label("Could not read today from \(host.label): \(problem)", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let day = host.day {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        needs(day).frame(minWidth: 300)
                        results(day).frame(minWidth: 300)
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        needs(day)
                        results(day)
                    }
                }
                BlockCard(title: "Failed", none: "Nothing failed", block: day.failed, bad: true)
            } else if host.dayProblem == nil, host.state == .online {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }

    private func needs(_ day: Home) -> some View { BlockCard(title: "Needs you", none: "Nothing needs you", block: day.needs) }
    private func results(_ day: Home) -> some View { BlockCard(title: "New results", none: "No new results", block: day.results) }
}

private struct BlockCard: View {
    let title: String
    let none: String
    let block: HomeBlock
    var bad = false
    @State private var all = false
    /// More at once is a pile, not a day
    private static let few = 3

    var body: some View {
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                age
            }
            if let problem = block.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
            } else if block.items.isEmpty {
                Text(none).foregroundStyle(.secondary)
            }
            ForEach(Array(block.items.prefix(all ? block.items.count : Self.few).enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .fontWeight(.medium)
                        .foregroundStyle(bad ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                    if let detail = item.detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                    if let label = item.label { Text(label).font(.footnote).foregroundStyle(.secondary) }
                }
                .lineLimit(all ? nil : 3)
                .accessibilityElement(children: .combine)
            }
            if block.items.count > Self.few {
                Button(all ? "Show less" : "\(block.items.count - Self.few) more") { withAnimation(.smooth) { all.toggle() } }
                    .font(.footnote)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("day \(title)")
    }

    /// How old it is; what is old may no longer be true
    @ViewBuilder private var age: some View {
        if let updated = block.updated.flatMap({ ISO8601DateFormatter().date(from: $0) }), let limit = block.oldAfterMin {
            TimelineView(.periodic(from: .now, by: 60)) { time in
                let old = time.date.timeIntervalSince(updated) > Double(limit) * 60
                let day = Calendar.current.isDateInToday(updated) ? Date.FormatStyle.DateStyle.omitted : .abbreviated
                Text("\(old ? "Old, from" : "As of") \(updated.formatted(date: day, time: .shortened))")
                    .font(.footnote)
                    .foregroundStyle(old ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            }
        }
    }
}

private struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
    }
}
