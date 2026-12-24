import SwiftUI

/// The question of a session with its answers. Solid, not glass: what it says must be easy to read.
struct AskCard: View {
    let session: SessionModel
    @Environment(WindowModel.self) private var window

    var body: some View {
        switch session.asking {
        case .nothing:
            EmptyView()
        case .unclear:
            card {
                Label("It waits for an answer", systemImage: "questionmark.circle.fill").font(.headline)
                Text("This question can only be answered in the terminal.").foregroundStyle(.secondary)
                if window.pane(of: session) != .terminal {
                    Button { window.show(.terminal, of: session) } label: {
                        Text("Open terminal").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        case let .permission(dialog):
            card {
                VStack(alignment: .leading, spacing: 2) {
                    Label(dialog.question, systemImage: "questionmark.circle.fill").font(.headline)
                    Text(dialog.title).font(.subheadline).foregroundStyle(.secondary)
                }
                DialogText(lines: dialog.lines)
                answers(dialog)
            }
        }
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.primary, .orange)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: .rect(cornerRadius: 26))
            .overlay { RoundedRectangle(cornerRadius: 26).strokeBorder(.separator) }
            .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("question")
    }

    @ViewBuilder private func answers(_ dialog: Dialog) -> some View {
        switch session.answering {
        case .no, .failed:
            if case let .failed(why) = session.answering {
                Label(why, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.red)
            }
            HStack(spacing: 10) {
                Button { session.answer(dialog, number: nil) } label: {
                    Text("Reject").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button { session.answer(dialog, number: 1) } label: {
                    Text("Approve").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                if dialog.choices.count > 2 {
                    Menu("Other answers", systemImage: "ellipsis") {
                        ForEach(dialog.choices.dropFirst().dropLast(), id: \.number) { choice in
                            Button(choice.label) { session.answer(dialog, number: choice.number) }
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                }
            }
            .fontWeight(.semibold)
        case let .sending(yes):
            HStack(spacing: 10) {
                ProgressView()
                Text(yes ? "Approving…" : "Rejecting…")
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        case let .done(yes):
            Label(yes ? "Approved" : "Rejected", systemImage: yes ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(.white, yes ? .green : .gray)
                .frame(maxWidth: .infinity, minHeight: 44)
                .transition(.scale(0.8).combined(with: .opacity))
                .sensoryFeedback(.success, trigger: yes, condition: { _, _ in true })
        }
    }
}

/// Everything Claude wants to run or change. Never cut: when it is too long for the card it
/// scrolls, and says so.
private struct DialogText: View {
    let lines: [String]

    var body: some View {
        ViewThatFits(in: .vertical) {
            text
            VStack(alignment: .leading, spacing: 6) {
                ScrollView { text }.scrollIndicators(.visible)
                Label("Scroll to read all of it", systemImage: "arrow.up.and.down")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxHeight: 320)
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.quaternary, in: .rect(cornerRadius: 14))
        .accessibilityIdentifier("dialogText")
    }

    private var text: some View {
        Text(unindented.joined(separator: "\n"))
            .font(.callout.monospaced())
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Without the space all lines have in front
    private var unindented: [String] {
        let least = lines.filter { !$0.isEmpty }.map { $0.prefix { $0 == " " }.count }.min() ?? 0
        return lines.map { String($0.dropFirst(least)) }
    }
}
