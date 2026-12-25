import SwiftUI

enum SidePanel { case list, files }

/// The session list on the left and the files on the right of whatever is open. Both follow the
/// finger from anywhere: Apple's own sidebar and inspector only open at the end of a gesture.
struct SidePanels<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @State private var size = CGSize(width: 1000, height: 700)
    /// The panel under the finger, and how far the finger has gone
    @State private var moved: (panel: SidePanel, by: CGFloat)?
    /// The files are not looked at before they are wanted
    @State private var filesUsed = false

    private static var dark: Double { 0.32 }

    var body: some View {
        let (list, files) = (shown(.list), shown(.files))
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Changes when the panel has arrived, not with the finger: a long chat is laid out once
            .padding(.trailing, beside && window.showsFiles ? besideWidth : 0)
            .accessibilityHidden(window.showsList || (window.showsFiles && (!beside || window.filesFill)))
            .overlay { dim(beside ? 0 : files / width(.files)) { window.closeFiles() } }
            .overlay(alignment: .trailing) {
                if filesUsed {
                    FilesPanel()
                        .frame(width: width(.files))
                        .modifier(PanelEdge(shadow: !beside))
                        .offset(x: width(.files) + 40 - files * (width(.files) + 40) / width(.files))
                        .accessibilityHidden(!window.showsFiles || window.showsList)
                        .accessibilityAction(.escape) { window.closeFiles() }
                }
            }
            .overlay { dim(list / width(.list)) { window.showsList = false } }
            .overlay(alignment: .leading) {
                NavigationStack { SessionList() }
                    .frame(width: width(.list))
                    .modifier(PanelEdge(shadow: true))
                    // Its shadow is out of sight as well
                    .offset(x: list * (width(.list) + 40) / width(.list) - width(.list) - 40)
                    .accessibilityHidden(!window.showsList)
                    .accessibilityAction(.escape) { window.showsList = false }
            }
            .background {
                // With the keyboard's part: it does not turn the iPad
                Color.clear.onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }.ignoresSafeArea()
            }
            .gesture(SidePan(may: panel, moved: { moved = ($0, $1) }, ended: settle))
            .onChange(of: window.showsFiles) { _, shows in if shows { filesUsed = true } }
            .onChange(of: window.showsList) { _, shows in if shows { Keyboard.hide() } }
            .sensoryFeedback(.selection, trigger: window.showsList)
            .sensoryFeedback(.selection, trigger: window.showsFiles)
    }

    /// Room for the chat and the files next to each other
    private var beside: Bool { size.width > size.height && size.width >= 900 }
    private var besideWidth: CGFloat { min(620, size.width * 0.46) }

    private func width(_ panel: SidePanel) -> CGFloat {
        switch panel {
        case .list: min(340, size.width * 0.86)
        case .files: window.filesFill ? size.width : beside ? besideWidth : min(720, size.width * 0.9)
        }
    }

    private func isOpen(_ panel: SidePanel) -> Bool { panel == .list ? window.showsList : window.showsFiles }

    /// How much of the panel is in sight
    private func shown(_ panel: SidePanel) -> CGFloat {
        let rest = isOpen(panel) ? width(panel) : 0
        guard let moved, moved.panel == panel else { return rest }
        return min(max(rest + (panel == .list ? moved.by : -moved.by), 0), width(panel))
    }

    /// What a slide that starts at `start` moves, if anything
    private func panel(toRight: Bool, start: CGPoint) -> SidePanel? {
        if window.showsList { return toRight ? nil : .list }
        if window.showsFiles {
            // Inside an open file the way back is the system's
            let inside = start.x > size.width - width(.files)
            return toRight && !(inside && !window.stops.isEmpty) ? .files : nil
        }
        if toRight { return window.look == .questions && window.open != nil ? nil : .list }
        guard app.session(window.open) != nil else { return nil }
        filesUsed = true
        return .files
    }

    private func settle(_ panel: SidePanel, by: CGFloat, speed: CGFloat) {
        moved = (panel, by)
        let speed = panel == .list ? speed : -speed
        let opens = shown(panel) + speed * 0.2 > width(panel) / 2
        withAnimation(.snappy(duration: 0.3)) {
            moved = nil
            if panel == .list { window.showsList = opens } else { if opens { window.showsFiles = true } else { window.closeFiles() } }
        }
    }

    /// Not for VoiceOver, where it would lie over the panel: the two fingers' Z closes one there
    @ViewBuilder private func dim(_ part: CGFloat, close: @escaping () -> Void) -> some View {
        if part > 0 {
            Color.black
                .opacity(Self.dark * part)
                .ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture { withAnimation(.snappy(duration: 0.3)) { close() } }
                .accessibilityHidden(true)
        }
    }
}

private struct PanelEdge: ViewModifier {
    let shadow: Bool

    func body(content: Content) -> some View {
        content.background {
            Color(.systemBackground)
                .shadow(color: .black.opacity(shadow ? 0.22 : 0), radius: 16)
                .overlay { Rectangle().strokeBorder(.separator, lineWidth: 0.5) }
                .ignoresSafeArea()
        }
    }
}

@MainActor enum Keyboard {
    static func hide() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// A sideways slide with one finger, or two on a trackpad. Whatever scrolls sideways itself, and
/// the text being written, keep theirs.
private struct SidePan: UIGestureRecognizerRepresentable {
    let may: (_ toRight: Bool, _ start: CGPoint) -> SidePanel?
    let moved: (SidePanel, CGFloat) -> Void
    let ended: (SidePanel, _ by: CGFloat, _ speed: CGFloat) -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var may: (Bool, CGPoint) -> SidePanel? = { _, _ in nil }
        var panel: SidePanel?

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            panel = nil
            guard let pan = recognizer as? UIPanGestureRecognizer, let window = pan.view?.window else { return false }
            let (gone, speed) = (pan.translation(in: window), pan.velocity(in: window))
            let way = gone == .zero ? speed : gone
            guard abs(way.x) > abs(way.y) * 1.3 else { return false }
            let start = pan.location(in: window)
            var view = window.hitTest(start, with: nil)
            while let at = view {
                if let scroller = at as? UIScrollView, scroller.isScrollEnabled, scroller.contentSize.width > scroller.bounds.width + 1 { return false }
                if at is UITextField || at is UISegmentedControl || (at as? UITextView)?.isEditable == true { return false }
                view = at.superview
            }
            panel = may(way.x > 0, start)
            return panel != nil
        }

        /// The chat scrolls up and down once it is clear that this is no slide
        func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.allowedScrollTypesMask = .continuous
        pan.delegate = context.coordinator
        context.coordinator.may = may
        return pan
    }

    func updateUIGestureRecognizer(_: UIPanGestureRecognizer, context: Context) { context.coordinator.may = may }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard let panel = context.coordinator.panel, let window = pan.view?.window else { return }
        let by = pan.translation(in: window).x
        switch pan.state {
        case .began, .changed: moved(panel, by)
        case .ended: ended(panel, by, pan.velocity(in: window).x)
        case .cancelled, .failed: ended(panel, 0, 0)
        default: break
        }
    }
}
