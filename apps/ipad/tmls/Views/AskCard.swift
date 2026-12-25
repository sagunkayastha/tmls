import SwiftUI

/// The question of a session with its answers. Solid, not glass: what it says must be easy to read.
struct AskCard: View {
    @Environment(\.theme) private var theme
    let session: SessionModel
    /// Without an edge of its own, inside another card
    var bare = false
    /// Takes the keyboard away, for when it leaves no room for the question
    let makeRoom: () -> Void
    @Environment(WindowModel.self) private var window

    var body: some View {
        switch session.asking {
        case .nothing:
            EmptyView()
        case .unclear:
            let questions = session.questions
            card {
                if questions.isEmpty {
                    marked("It waits for an answer", "questionmark.circle.fill", .orange).font(.headline)
                } else {
                    AtMost(height: 420) {
                        ViewThatFits(in: .vertical) {
                            QuestionTexts(questions: questions)
                            ScrollView { QuestionTexts(questions: questions) }.scrollIndicators(.visible)
                        }
                    }
                }
                Text(questions.count > 1 ? "These questions can only be answered in the terminal." : "This question can only be answered in the terminal.")
                    .foregroundStyle(.secondary)
                if window.pane(of: session) != .terminal || window.open != session.id {
                    Button {
                        window.show(.terminal, of: session)
                        window.open = session.id
                    } label: {
                        Text("Open terminal").frame(maxWidth: .infinity)
                    }
                    .prominent()
                }
            }
        case let .permission(dialog):
            // The answers stand only beside a text that can be read: all of it, or enough of it to
            // scroll. With less room there is one line, and no Approve.
            AtMost(height: 560) {
                ViewThatFits(in: .vertical) {
                    permission(dialog, scrolls: nil)
                    permission(dialog, scrolls: 260)
                    permission(dialog, scrolls: 110)
                    card {
                        HStack {
                            marked(dialog.question, "questionmark.circle.fill", .orange).font(.headline).lineLimit(1)
                            Spacer()
                            Button("Show", action: makeRoom)
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                                .accessibilityIdentifier("showQuestion")
                        }
                    }
                }
            }
        }
    }

    private func permission(_ dialog: Dialog, scrolls height: CGFloat?) -> some View {
        card {
            VStack(alignment: .leading, spacing: 2) {
                marked(dialog.question, "questionmark.circle.fill", .orange).font(.headline)
                Text(dialog.title).font(.subheadline).foregroundStyle(.secondary)
            }
            DialogText(lines: dialog.lines, scrolls: height)
            answers(dialog)
        }
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(bare ? 0 : 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if !bare {
                    RoundedRectangle(cornerRadius: 26).fill(.background).strokeBorder(.separator)
                        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                }
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("question")
    }

    /// Only the symbol has the colour
    private func marked(_ words: String, _ symbol: String, _ colour: Color) -> some View {
        Label {
            Text(words)
        } icon: {
            Image(systemName: symbol).symbolRenderingMode(.palette).foregroundStyle(.white, colour)
        }
    }

    @ViewBuilder private func answers(_ dialog: Dialog) -> some View {
        switch session.answering {
        case .no, .failed:
            if case let .failed(why) = session.answering {
                Label(why, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(theme.failed.colour)
            }
            HStack(spacing: 10) {
                Button { session.answer(dialog, number: nil) } label: {
                    Text("Reject").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Color.primary)
                Button { session.answer(dialog, number: 1) } label: {
                    Text("Approve").frame(maxWidth: .infinity)
                }
                .prominent()
                if dialog.choices.count > 2 {
                    Menu("Other answers", systemImage: "ellipsis") {
                        ForEach(dialog.choices.dropFirst().dropLast(), id: \.number) { choice in
                            Button(choice.label) { session.answer(dialog, number: choice.number) }
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .tint(Color.primary)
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
            marked(yes ? "Approved" : "Rejected", yes ? "checkmark.circle.fill" : "xmark.circle.fill", yes ? .green : .gray)
                .frame(maxWidth: .infinity, minHeight: 44)
                .transition(.scale(0.8).combined(with: .opacity))
                .sensoryFeedback(.success, trigger: yes, condition: { _, _ in true })
        }
    }
}

/// Questions with their choices, to read; the answer is given in the terminal
private struct QuestionTexts: View {
    let questions: [Question]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(questions.enumerated()), id: \.offset) { _, question in
                VStack(alignment: .leading, spacing: 10) {
                    Label {
                        Text(question.text)
                    } icon: {
                        Image(systemName: "questionmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .orange)
                    }
                    .font(.headline)
                    if question.several { Text("More than one may be chosen").font(.footnote).foregroundStyle(.secondary) }
                    ForEach(Array(question.options.enumerated()), id: \.offset) { at, option in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(at + 1).").monospacedDigit().foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.label).fontWeight(.medium)
                                if !option.detail.isEmpty { Text(option.detail).font(.subheadline).foregroundStyle(.secondary) }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("questionTexts")
    }
}

/// Everything Claude wants to run or change. Never cut: where it scrolls it says so.
private struct DialogText: View {
    @Environment(\.theme) private var theme
    let lines: [String]
    /// The height to scroll in, or none to show all of it
    let scrolls: CGFloat?

    @Environment(\.codeType) private var codeType

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let scrolls {
                ScrollView { text }
                    .scrollIndicators(.visible)
                    .frame(height: scrolls)
                Label("Scroll to read all of it", systemImage: "arrow.up.and.down")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                text
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.code.colour, in: .rect(cornerRadius: 14))
        .accessibilityIdentifier("dialogText")
    }

    private var text: some View {
        Text(unindented.joined(separator: "\n"))
            .font(.callout.monospaced())
            .dynamicTypeSize(codeType)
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

/// As high as its content, but no higher than this or than there is room. A frame with a maximum
/// would take all of it even for one line.
private struct AtMost: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(limited(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }

    private func limited(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width, height: min(proposal.height ?? height, height))
    }
}
