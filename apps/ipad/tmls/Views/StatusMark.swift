import SwiftUI

extension SessionState {
    /// The order of the list
    static let sections: [SessionState] = [.waiting, .error, .done, .running, .idle]

    var words: String {
        switch self {
        case .waiting: "Waits for you"
        case .error: "Error"
        case .done: "Done"
        case .running: "Running"
        case .idle: "Idle"
        }
    }
}

/// Only waiting is loud. The shapes differ as well, not only the colours.
struct StatusMark: View {
    let state: SessionState
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        Group {
            switch state {
            case .waiting:
                Image(systemName: "questionmark.circle.fill")
                    .foregroundStyle(.white, .orange)
                    .symbolEffect(.bounce, options: .nonRepeating, isActive: !calm)
            case .error:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.white, .red)
            case .done:
                Image(systemName: "circle.fill").imageScale(.small).foregroundStyle(.blue)
            case .running:
                Image(systemName: "progress.indicator")
                    .foregroundStyle(.secondary)
                    // With rests: without them the screen is drawn 60 times a second all day
                    .symbolEffect(.variableColor.iterative, options: .repeat(.periodic(delay: 3)), isActive: !calm)
            case .idle:
                Image(systemName: "circle").imageScale(.small).foregroundStyle(.tertiary)
            }
        }
        .contentTransition(.symbolEffect(.replace))
        .frame(minWidth: 24)
        .accessibilityLabel(state.words)
    }
}
