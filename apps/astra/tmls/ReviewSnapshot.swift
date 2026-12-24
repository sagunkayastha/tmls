import Foundation

/// Keep the displayed command and destination together until the review closes.
/// The core still rereads the remote question immediately before sending.
struct ReviewSnapshot: Identifiable {
    let id = UUID()
    let dialog: Dialog
    let pane: String?
    let chat: String?
    let prompt: String?

    var command: String {
        let margin = dialog.lines.filter { !$0.isEmpty }
            .map { $0.prefix(while: { $0 == " " }).count }.min() ?? 0
        return dialog.lines.map { String($0.dropFirst(margin)) }.joined(separator: "\n")
    }

    enum Availability: Equatable { case ready, disconnected, changed, unreadable }

    func availability(online: Bool, waiting: Bool, asking: Asking,
                      pane currentPane: String?, chat currentChat: String?) -> Availability {
        guard online else { return .disconnected }
        guard waiting, asking == .permission(dialog: dialog),
              currentPane == pane, currentChat == chat else { return .changed }
        let numbers = dialog.choices.map(\.number)
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              numbers.count >= 2, numbers.first == 1,
              Set(numbers).count == numbers.count else { return .unreadable }
        return .ready
    }
}

extension ReviewSnapshot {
    @MainActor func availability(in session: SessionModel) -> Availability {
        availability(online: session.hostState == .online, waiting: session.row.state == .waiting,
                     asking: session.asking, pane: session.row.pane, chat: session.row.chat)
    }
}
