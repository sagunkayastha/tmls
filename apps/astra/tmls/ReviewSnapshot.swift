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
    @MainActor func answer(_ number: UInt32?, in session: SessionModel, exposure: CommandExposure) {
        guard exposure.complete, session.answering == .no, availability(in: session) == .ready else { return }
        session.answer(dialog, number: number)
    }


    @MainActor func availability(in session: SessionModel) -> Availability {
        availability(online: session.hostState == .online, waiting: session.row.state == .waiting,
                     asking: session.asking, pane: session.row.pane, chat: session.row.chat)
    }
}

/// Track the portions of the laid-out text that entered the review viewport.
/// Jumping straight to the bottom cannot unlock an unseen middle section.
struct CommandExposure {
    private var size = CGSize.zero
    private var spans: [ClosedRange<CGFloat>] = []

    var complete: Bool {
        size.height > 0 && spans.count == 1 && spans[0].lowerBound == 0 && spans[0].upperBound == size.height
    }

    mutating func observe(_ frame: CGRect, viewport: CGSize) {
        if size != frame.size {
            size = frame.size
            spans = []
        }
        guard !complete, frame.width > 0, frame.height > 0, viewport.height > 0,
              frame.minX >= -0.5, frame.maxX <= viewport.width + 0.5 else { return }
        let start = max(0, -frame.minY)
        let end = min(size.height, viewport.height - frame.minY)
        guard start < end else { return }
        spans.append(start...end)
        spans.sort { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<CGFloat>] = []
        for span in spans {
            if let last = merged.last, last.upperBound >= span.lowerBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                merged.append(span)
            }
        }
        spans = merged
    }
}
