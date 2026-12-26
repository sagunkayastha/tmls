import Combine
import SwiftUI

enum SidePanel { case list, files }

extension EnvironmentValues {
    /// The transcript and terminal grid need only the width at rest.
    @Entry var sessionColumnWidth: CGFloat? = nil
}

struct ChatColumn: ViewModifier {
    @Environment(\.sessionColumnWidth) private var width
    @Environment(WindowModel.self) private var window
    let session: SessionID
    let writing: FocusState<Bool>.Binding
    private enum Keys { case absent, visible, editing }
    @State private var keys = Keys.absent

    func body(content: Content) -> some View {
        content
            .frame(width: width)
            .transaction(value: width) { $0.animation = nil }
            // Accept even a narrower proposal. Centre the fixed transcript in the live column.
            .frame(minWidth: 0, maxWidth: .infinity)
            .geometryGroup()
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { frame($0) }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)) { frame($0) }
            .onChange(of: writing.wrappedValue) { _, focused in
                // The first frame can arrive before SwiftUI publishes focus.
                if focused && keys == .visible { keys = .editing }
            }
            .onDisappear {
                keys = .absent
                if window.compactKeyboardFor == session { window.compactKeyboardFor = nil }
            }
    }

    // The simulator reports 428 -> 81 without a hide notification. Focus may have
    // left by the second frame. Remember the full keys, including across repeated frames.
    private func frame(_ note: Notification) {
        guard window.open == session, let screen = note.object as? UIScreen,
              let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let height = screen.bounds.intersection(end).height
        if height > 100 {
            keys = writing.wrappedValue ? .editing : .visible
            if window.compactKeyboardFor != nil { window.compactKeyboardFor = nil }
        } else if height > 0 && keys == .editing {
            if window.compactKeyboardFor != session { window.compactKeyboardFor = session }
        } else if note.name == UIResponder.keyboardDidChangeFrameNotification {
            keys = .absent
            if window.compactKeyboardFor != nil { window.compactKeyboardFor = nil }
        }
    }
}

/// The session list on the left and the files on the right of whatever is open: columns of their own
/// where there is room, else over it. Both follow the finger from anywhere: Apple's own sidebar and
/// inspector only open at the end of a gesture.
struct SidePanels<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var size = CGSize(width: 1000, height: 700)
    /// Keep only the visible distance. A finger can travel well beyond either stop.
    @State private var moved: (panel: SidePanel, visible: CGFloat)?
    /// The files are not looked at before they are wanted
    @State private var filesUsed = false

    private static var dark: Double { 0.32 }
    /// What a chat needs between two columns, and the files beside it
    private static var leastChat: CGFloat { 480 }
    private static var leastFiles: CGFloat { 440 }

    var body: some View {
        let (list, files) = (shown(.list), shown(.files))
        let fileWidth = width(.files)
        // Full screen covers the chat, keeping its normal column ready underneath.
        let filePart = files / max(1, fileWidth)
        let leading = columns ? list : 0
        let trailing = columns ? columnOfFiles * filePart : 0
        content
            .environment(\.sessionColumnWidth, columns ? settledWidth : nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Every page and its navigation bar share the same two moving edges.
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            // Apply above NavigationStack so the scroll view and its safeAreaBar
            // get the same bottom edge. Keep the container's home-indicator inset.
            .ignoresSafeArea(window.compactKeyboardFor == nil ? [] : .keyboard, edges: .bottom)
            .background { theme.page.colour.ignoresSafeArea() }
            .accessibilityHidden(columns ? window.showsFiles && window.filesFill : window.showsList || window.showsFiles)
            .overlay { dim(columns ? 0 : list / max(1, width(.list))) { window.showsList = false } }
            .overlay(alignment: .leading) {
                ListColumn(width: width(.list), shadow: !columns)
                    .equatable()
                    .offset(x: -hidden(.list, shown: list))
                    .accessibilityHidden(!window.showsList || window.filesFill)
                    .accessibilityAction(.escape) { window.showsList = false }
            }
            // Expand over both columns without disturbing their layout or reading place.
            .overlay { dim(columns ? 0 : filePart) { window.closeFiles() } }
            .overlay(alignment: .trailing) {
                // A first button tap inserts the panel in the same animation as the inset.
                if filesUsed || window.showsFiles {
                    FilesPanel()
                        .frame(width: fileWidth)
                        .modifier(PanelEdge(shadow: !columns))
                        .geometryGroup()
                        .offset(x: hidden(.files, shown: files))
                        .accessibilityHidden(!window.showsFiles || (window.showsList && !columns))
                        .accessibilityAction(.escape) { window.closeFiles() }
                        .transition(.move(edge: .trailing))
                }
            }
            .transaction(value: [window.showsList, window.showsFiles, window.filesFill]) {
                if calm { $0.animation = nil }
            }
            .background {
                // With the keyboard's part: it does not turn the iPad
                Color.clear.onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }.ignoresSafeArea()
            }
            .gesture(SidePan(may: panel, moved: move, ended: settle))
            .onChange(of: columns, initial: true) { _, columns in window.columns = columns }
            .onChange(of: three, initial: true) { _, fits in
                window.fitsBoth = fits
                if !fits && window.showsFiles { window.showsList = false }
            }
            .onChange(of: window.showsFiles) { _, shows in
                if shows { filesUsed = true }
            }
            .onChange(of: window.showsList) { _, shows in
                if shows && !columns { Keyboard.hide() }
            }
            .sensoryFeedback(.selection, trigger: window.showsList)
            .sensoryFeedback(.selection, trigger: window.showsFiles)
    }

    /// Room for the chat and a panel next to each other
    private var columns: Bool { size.width > size.height && size.width >= 900 }
    /// Room for the chat between both
    private var three: Bool { columns && size.width >= width(.list) + Self.leastChat + Self.leastFiles }
    private var settledWidth: CGFloat {
        let left = window.showsList ? width(.list) : 0
        let right = window.showsFiles ? filesBeside(left) : 0
        return max(1, size.width - left - right)
    }

    private func filesBeside(_ left: CGFloat) -> CGFloat {
        let alone = min(620, size.width * 0.46)
        return three ? min(alone, size.width - left - Self.leastChat) : alone
    }

    private var columnOfFiles: CGFloat {
        // Keep the navigation path and loaded file, but don't lay out a hidden file
        // at every intermediate width of a three-column sidebar drag.
        filesBeside(window.showsFiles || moved?.panel == .files ? shown(.list) : 0)
    }

    /// Only overlays have a shadow to move off screen.
    private func hidden(_ panel: SidePanel, shown: CGFloat) -> CGFloat {
        let total = width(panel)
        return total - shown + (columns ? 0 : 40 * (1 - shown / max(1, total)))
    }

    private func width(_ panel: SidePanel) -> CGFloat {
        switch panel {
        case .list: min(330, size.width * 0.86)
        case .files:
            if window.filesFill { size.width }
            else { columns ? columnOfFiles : min(720, size.width * 0.9) }
        }
    }

    private func isOpen(_ panel: SidePanel) -> Bool { panel == .list ? window.showsList : window.showsFiles }

    /// How much of the panel is in sight
    private func shown(_ panel: SidePanel) -> CGFloat {
        if let moved, moved.panel == panel { return min(moved.visible, width(panel)) }
        return isOpen(panel) ? width(panel) : 0
    }

    private func shown(_ panel: SidePanel, by: CGFloat) -> CGFloat {
        let total = width(panel)
        let rest = isOpen(panel) ? total : 0
        return min(max(rest + (panel == .list ? by : -by), 0), total)
    }

    private func move(_ panel: SidePanel, by: CGFloat) {
        // Always use absolute pan translation, so a reversal catches the edge exactly.
        let visible = shown(panel, by: by)
        let changed = moved?.panel != panel || moved?.visible != visible
        MotionMeter.panSample(changed: changed)
        guard changed else { return }
        var transaction = Transaction()
        transaction.isContinuous = true
        withTransaction(transaction) { moved = (panel, visible) }
    }

    /// What a slide that starts at `start` moves, if anything
    private func panel(toRight: Bool, start: CGPoint) -> SidePanel? {
        let inFiles = window.showsFiles && start.x > size.width - width(.files)
        if window.showsList && !window.filesFill {
            if !toRight { return columns && inFiles ? nil : .list }
            // Beside the list the files can be open as well
            if !columns || !window.showsFiles || start.x < width(.list) { return nil }
        }
        if window.showsFiles {
            // Inside an open file the way back is the system's
            return toRight && !(inFiles && !window.stops.isEmpty) ? .files : nil
        }
        if toRight { return window.look == .questions && window.open != nil ? nil : .list }
        guard app.session(window.open) != nil else { return nil }
        filesUsed = true
        return .files
    }

    private func settle(_ panel: SidePanel, by: CGFloat, speed: CGFloat) {
        MotionMeter.panEnded(panel)
        let direction: CGFloat = panel == .list ? 1 : -1
        let opens = shown(panel, by: by) + direction * speed * 0.2 > width(panel) / 2
        withAnimation(calm ? nil : .smooth(duration: 0.3)) {
            moved = nil
            guard opens != isOpen(panel) else { return }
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

/// Changes inside SessionList still update its rows. Its stack does not need a
/// new root for every change of the offset outside this view.
private struct ListColumn: View, Equatable {
    let width: CGFloat
    let shadow: Bool

    var body: some View {
        NavigationStack { SessionList() }
            .frame(width: width)
            .modifier(PanelEdge(shadow: shadow))
            .geometryGroup()
    }
}

private struct PanelEdge: ViewModifier {
    @Environment(\.theme) private var theme
    let shadow: Bool

    func body(content: Content) -> some View {
        content.background {
            theme.page.colour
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
