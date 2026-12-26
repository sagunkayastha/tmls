import SwiftUI

/// Keeps rows where they are while a finger or the pointer is on them, and for a second after:
/// a row that moves away under a finger opens another session than the one meant.
@MainActor @Observable
final class ListHold {
    private(set) var holds = false
    @ObservationIgnored private var touched = false
    @ObservationIgnored private var hovered = false
    @ObservationIgnored private var release: Task<Void, Never>?

    func touch(_ on: Bool) { touched = on; changed() }
    func hover(_ on: Bool) { hovered = on; changed() }

    private func changed() {
        release?.cancel()
        if touched || hovered {
            if !holds { holds = true }
        } else if holds {
            release = Task {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { holds = false }
            }
        }
    }
}

/// Says when fingers are on the view. It only watches: taps, scrolling and menus work as without it.
struct TouchWatch: UIGestureRecognizerRepresentable {
    let changed: (Bool) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }

        /// Not on the tabs: they are there to change the rows, and are not drawn again under the finger
        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let one = view, !(one is UIScrollView) {
                if one is UISegmentedControl { return false }
                view = one.superview
            }
            return true
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let watch = UILongPressGestureRecognizer()
        watch.minimumPressDuration = 0
        watch.cancelsTouchesInView = false
        watch.delaysTouchesEnded = false
        watch.delegate = context.coordinator
        return watch
    }

    func handleUIGestureRecognizerAction(_ watch: UILongPressGestureRecognizer, context: Context) {
        switch watch.state {
        case .began: changed(true)
        case .ended, .cancelled, .failed: changed(false)
        default: break
        }
    }
}
