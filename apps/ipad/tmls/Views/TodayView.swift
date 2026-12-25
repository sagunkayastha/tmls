import SwiftUI

/// The second start page: two halves of the same size, each a group of sessions with its files
struct OverviewView: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @State private var wide = true

    var body: some View {
        if app.hosts.isEmpty {
            ContentUnavailableView {
                Label("No hosts yet", systemImage: "server.rack")
            } description: {
                Text("Add a computer with tmux that you reach over SSH.")
            } actions: {
                Button("Add a host") { window.showSettings(.machines) }.prominent()
            }
        } else {
            let halves = wide ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 16))
            VStack(alignment: .leading, spacing: 10) {
                // Times such as "16 min" go on
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    halves {
                        ForEach(app.groups) { HalfView(group: $0, columns: wide ? 1 : 2) }
                    }
                }
                ForEach(app.waitingElsewhere.prefix(1)) { session in
                    let more = app.waitingElsewhere.count - 1
                    Button { withAnimation(.smooth) { window.open = session.id } } label: {
                        Label {
                            Text("\(session.row.name) waits for you too, in neither half" + (more > 0 ? ", and \(more) more" : ""))
                        } icon: { StatusMark(state: .waiting) }
                    }
                    .foregroundStyle(.primary)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("elsewhere")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { wide = $0 }
            .ground(theme.desk)
        }
    }
}

private struct HalfView: View {
    @Environment(\.theme) private var theme
    let group: GroupModel
    let columns: Int
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let lines = GroupPart.allCases.map { ($0, group.lines($0, app)) }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    if let main = app.main(of: group) {
                        Button { withAnimation(.smooth) { window.open = main } } label: {
                            HStack(spacing: 6) {
                                Text(group.name).font(.title2.weight(.semibold))
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .hoverEffect()
                        .accessibilityHint("Opens \(main.name)")
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("heading \(group.id + 1)")
                    } else {
                        Text(group.name).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    }
                    if let problem = group.problem {
                        Text(problem + (group.files == nil ? "" : " What its files said last is still here."))
                            .font(.footnote)
                    }
                    if !group.settings.isEmpty, group.problem == nil, lines.allSatisfy(\.1.isEmpty),
                       GroupPart.allCases.allSatisfy({ part in group.files.map { part.block(in: $0).problem == nil } ?? true }) {
                        Text("Nothing here now").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if group.settings.isEmpty {
                    Text("Choose its sessions and its folder.").foregroundStyle(.secondary)
                    Button("Set up") { window.showSettings(.start) }.buttonStyle(.bordered)
                } else if columns == 2, !size.isAccessibilitySize {
                    HStack(alignment: .top, spacing: 20) {
                        parts(Array(lines.prefix(2)))
                        parts(Array(lines.suffix(2)))
                    }
                } else {
                    parts(lines)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .refreshable { app.refresh() }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.card.colour, in: .rect(cornerRadius: 26))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("half \(group.id + 1)")
    }

    private func parts(_ parts: [(GroupPart, [GroupLine])]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(parts, id: \.0) { part, lines in
                PartView(part: part, lines: lines, block: group.files.map { part.block(in: $0) }, missing: group.missing(part))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// At most three lines, then "n more"
private struct PartView: View {
    let part: GroupPart
    let lines: [GroupLine]
    let block: FileBlock?
    /// More than the file holds
    let missing: Int
    @State private var all = false
    private static let few = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(part.title)
                    if !lines.isEmpty {
                        Text(lines.count + missing, format: .number).monospacedDigit().foregroundStyle(.secondary).contentTransition(.numericText())
                    }
                }
                .font(.headline)
                .animation(.smooth, value: lines.count + missing)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("part \(part.title)")
                Spacer()
                // Without its file nobody knows
                if lines.isEmpty, block?.problem == nil { Text("Nothing").font(.subheadline).foregroundStyle(.secondary) }
            }
            if let note { Text(note).font(.footnote.weight(.semibold)) }
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(all ? lines : Array(lines.prefix(Self.few))) { LineView(part: part, line: $0, open: all) }
                }
            }
            if lines.count > Self.few {
                Button(all ? "Show less" : "\(lines.count + missing - Self.few) more") { withAnimation(.smooth) { all.toggle() } }
                    .font(.subheadline)
                    .frame(minHeight: 32)
                    .accessibilityIdentifier("more \(part.title)")
            }
            if missing > 0, all || lines.count <= Self.few {
                Text("\(missing) more, not in this list").font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("missing \(part.title)")
            }
        }
    }

    /// Why what stands here may not be true any more
    private var note: String? {
        guard let block else { return nil }
        if let problem = block.problem { return problem.prefix(1).uppercased() + problem.dropFirst() }
        guard let limit = block.oldAfterMin, let updated = block.updated.flatMap({ ISO8601DateFormatter().date(from: $0) }),
              Date.now.timeIntervalSince(updated) > Double(limit) * 60 else { return nil }
        let day = Calendar.current.isDateInToday(updated) ? Date.FormatStyle.DateStyle.omitted : .abbreviated
        return "Old, from \(updated.formatted(date: day, time: .shortened))"
    }
}

struct LineView: View {
    let part: GroupPart
    let line: GroupLine
    /// Everything is shown whole
    let open: Bool
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        let speaker = app.main(of: app.groups[line.group]) ?? app.main
        let agent = line.session.flatMap { $0 != speaker && app.session($0) != nil ? $0 : nil }
        if speaker == nil, agent == nil {
            content
        } else {
            Menu {
                // Two lines cut off what stands here whole
                Section(line.title) {
                    if let speaker {
                        Button("Talk to \(speaker.name)", systemImage: "bubble.left") {
                            withAnimation(.smooth) { window.talk(to: speaker, about: line.title) }
                        }
                    }
                    if let agent {
                        Button("Talk to agent", systemImage: "person.bubble") { withAnimation(.smooth) { window.open = agent } }
                    }
                }
            } label: { content.contentShape(.rect) }
                .buttonStyle(.plain)
                .hoverEffect()
                .accessibilityIdentifier("line \(line.title)")
        }
    }

    private var content: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            StatusMark(state: part.state)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(line.title).fontWeight(.medium)
                    Spacer(minLength: 8)
                    if let age { Text(age).font(.footnote).foregroundStyle(.secondary).fixedSize() }
                }
                if let detail = line.detail, !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .lineLimit(open ? nil : 2)
            .multilineTextAlignment(.leading)
        }
        .frame(minHeight: 40)
        .accessibilityElement(children: .combine)
    }

    /// "16 min"
    private var age: String? {
        guard let since = line.since else { return nil }
        let seconds = max(60, Date.now.timeIntervalSince(since))
        return Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 1))
    }
}
