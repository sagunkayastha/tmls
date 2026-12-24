import SwiftUI

/// Freeze what the user opened. A replacement must be opened separately.
struct AstraReview: View {
    let session: SessionModel
    let snapshot: ReviewSnapshot
    @State private var exposure = CommandExposure()
    @Namespace private var viewport
    private var dialog: Dialog { snapshot.dialog }
    @Environment(\.dismiss) private var dismiss

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass
    private var verticalAnswers: Bool { typeSize.isAccessibilitySize || widthClass == .compact }

    private func answer(_ number: UInt32?) {
        snapshot.answer(number, in: session, exposure: exposure)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { bounds in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Label("\(session.row.name) · \(session.hostLabel)", systemImage: "arrow.turn.up.right")
                            .font(.headline).foregroundStyle(.secondary)
                        Text(dialog.question).font(.title.bold())
                        if let prompt = snapshot.prompt {
                            DisclosureGroup("Your last prompt") {
                                Text(prompt).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 10)
                            }
                            .tint(.indigo)
                        }
                        Divider()
                        HStack(alignment: .firstTextBaseline) {
                            Label(dialog.title, systemImage: "doc.text.magnifyingglass").font(.headline)
                            Spacer()
                            Text(dialog.lines.count == 1 ? "1 line" : "\(dialog.lines.count) lines")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Text(verbatim: snapshot.command)
                            .lineLimit(nil)
                            .font(.body.monospaced()).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
                            .onGeometryChange(for: CGRect.self) { proxy in
                                proxy.frame(in: .named(viewport))
                            } action: { frame in
                                exposure.observe(frame, viewport: bounds.size)
                            }
                            .padding(16)
                            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
                            .accessibilityIdentifier("dialogText")
                        // Answers scroll with the text, so a long command comes first.
                        controls
                        Text("The session is checked again before your answer is sent.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(24)
                    .frame(maxWidth: 680, alignment: .leading)
                }
                .coordinateSpace(name: viewport)
            }
            .navigationTitle("Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .onChange(of: session.asking) { _, value in
            if value == .nothing { dismiss() }
        }
    }

    @ViewBuilder private var controls: some View {
        switch session.answering {
        case .sending:
            ProgressView("Checking the question…")
        case .done(let yes):
            Label(yes ? "Approved" : "Rejected", systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(.green)
        case .failed(let reason):
            Text(reason)
            Text("Check the terminal before taking another action.").foregroundStyle(.secondary)
        case .no:
            switch snapshot.availability(in: session) {
            case .changed:
                Text("The question or destination changed. Close this review and check again.")
            case .disconnected:
                Text("Disconnected. Wait for the host before reviewing.")
            case .unreadable:
                Text("Open the terminal to check this request.")
            case .ready where !exposure.complete:
                Label("Scroll through the full request to see the answers", systemImage: "arrow.up.and.down")
                    .font(.callout).frame(minHeight: 50)
                    .accessibilityIdentifier("readFullCommand")
            case .ready:
                let layout = verticalAnswers ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 18))
                layout {
                    Button("Reject") { answer(nil) }.buttonStyle(.bordered)
                    if !verticalAnswers { Spacer() }
                    if dialog.choices.count > 2 {
                        Menu("Other answers") {
                            ForEach(dialog.choices.dropFirst().dropLast(), id: \.number) { choice in
                                Button(choice.label) { answer(choice.number) }
                            }
                        }
                    }
                    Button("Approve") { answer(1) }.buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
            }
        }
    }
}
