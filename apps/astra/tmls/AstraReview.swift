import SwiftUI

/// Freeze what the user opened. A replacement must be opened separately.
struct AstraReview: View {
    let session: SessionModel
    let dialog: Dialog
    @Environment(\.dismiss) private var dismiss

    private var command: String {
        let margin = dialog.lines.filter { !$0.isEmpty }.map { $0.prefix(while: { $0 == " " }).count }.min() ?? 0
        return dialog.lines.map { String($0.dropFirst(margin)) }.joined(separator: "\n")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label("\(session.row.name) · \(session.hostLabel)", systemImage: "arrow.turn.up.right")
                        .font(.headline).foregroundStyle(.secondary)
                    Text(dialog.question).font(.title.bold())
                    Text(dialog.title).font(.headline)
                    Text(command)
                        .font(.body.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
                        .padding(16)
                        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
                        .accessibilityIdentifier("dialogText")
                    // Answers scroll with the text, so a long command comes first.
                    controls
                }
                .padding(24)
                .frame(maxWidth: 680, alignment: .leading)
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
            if session.asking != .permission(dialog) || session.row.state != .waiting {
                Text("The question changed. Close this review and check again.")
            } else if session.hostState != .online {
                Text("Disconnected. Wait for the host before reviewing.")
            } else if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        dialog.choices.count < 2 || dialog.choices.first?.number != 1 {
                Text("Open the terminal to check this request.")
            } else {
                HStack(spacing: 18) {
                    Button("Reject") { session.answer(dialog, number: nil) }.buttonStyle(.bordered)
                    Spacer()
                    if dialog.choices.count > 2 {
                        Menu("Other answers") {
                            ForEach(dialog.choices.dropFirst().dropLast(), id: \.number) { choice in
                                Button(choice.label) { session.answer(dialog, number: choice.number) }
                            }
                        }
                    }
                    Button("Approve") { session.answer(dialog, number: 1) }.buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
            }
        }
    }
}
