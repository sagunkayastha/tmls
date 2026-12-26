import Observation
import SwiftTerm
import UIKit

/// One attached tmux session: the terminal view stays the same while connections come and go, so
/// the last screen is there during a reconnect.
@MainActor @Observable
final class TerminalModel {
    enum State: Equatable {
        case connecting
        case attached
        /// Dropped; the next try comes by itself
        case waiting(String)
        /// Over until the user does something
        case stopped(title: String, detail: String)
    }

    private(set) var state = State.connecting
    let name: String
    @ObservationIgnored let view: TerminalView

    @ObservationIgnored let target: Target
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private var connection: Session?
    /// Calls from an older connection are ignored
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var wasAttached = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private var pendingSize: (cols: Int, rows: Int)?
    @ObservationIgnored private var active = true
    @ObservationIgnored private var size: (cols: Int, rows: Int)?

    init(target: Target, log: AppLog) {
        self.target = target
        self.log = log
        name = target.session
        // A blinking cursor redraws all the time, which costs battery
        var options = TerminalOptions.default
        options.cursorStyle = .steadyBlock
        view = TerminalView(frame: .zero, font: .monospacedSystemFont(ofSize: 14, weight: .regular), options: options)
        view.nativeBackgroundColor = .black
        view.nativeForegroundColor = UIColor(white: 0.9, alpha: 1)
        view.keyboardAppearance = .dark
        view.overrideUserInterfaceStyle = .dark
        view.inputAccessoryView?.overrideUserInterfaceStyle = .dark
        view.inputAccessoryView?.backgroundColor = UIColor(white: 0.11, alpha: 1)
        view.contentInsetAdjustmentBehavior = .never
        view.accessibilityIdentifier = "terminal"
        view.terminalDelegate = self
    }

    func setFont(_ points: CGFloat) {
        guard view.font.pointSize != points else { return }
        view.font = .monospacedSystemFont(ofSize: points, weight: .regular)
    }

    /// Send the first layout on the next main-actor turn. During a drag, send the latest
    /// grid at most once every 66 ms, including the final one even if the finger stops.
    private func resized(cols: Int, rows: Int) {
        guard cols > 1, rows > 1 else { return }
        pendingSize = (cols, rows)
        guard settling == nil else { return }
        settling = Task { [weak self] in
            while !Task.isCancelled, let self, let next = self.pendingSize {
                self.pendingSize = nil
                if let size = self.size, size == next { break }
                let first = self.size == nil
                self.size = next
                if first { self.connect() } else { self.connection?.resize(cols: UInt32(next.cols), rows: UInt32(next.rows)) }
                try? await Task.sleep(for: .milliseconds(66))
            }
            self?.settling = nil
        }
    }

    func connect() {
        guard let size else { return }
        retry?.cancel()
        connection?.close()
        generation += 1
        state = .connecting
        connection = Session.start(target: target, cols: UInt32(size.cols), rows: UInt32(size.rows),
                                   listener: Events(model: self, generation: generation, view: view))
    }

    func end() {
        retry?.cancel()
        settling?.cancel()
        pendingSize = nil
        generation += 1
        connection?.close()
        connection = nil
        _ = view.resignFirstResponder()
    }

    /// False when nothing is attached to type into
    func enter(_ text: String) -> Bool {
        guard state == .attached, let connection else { return false }
        connection.write(data: Data(text.utf8))
        return true
    }

    func sceneChanged(active: Bool) {
        guard active != self.active else { return }
        self.active = active
        if active {
            switch state {
            case .attached: connection?.check()
            case .waiting: connect()
            default: break
            }
        } else {
            retry?.cancel()
        }
    }

    // MARK: from the connection

    fileprivate func logged(_ line: String) {
        log.add(line)
    }

    fileprivate func attached(_ generation: Int) {
        guard generation == self.generation else { return }
        state = .attached
        wasAttached = true
        failures = 0
        if let size { connection?.resize(cols: UInt32(size.cols), rows: UInt32(size.rows)) }
        _ = view.becomeFirstResponder()
    }

    fileprivate func closed(_ generation: Int, _ reason: CloseReason) {
        guard generation == self.generation else { return }
        connection = nil
        switch reason {
        case .unreachable where wasAttached, .lost:
            let detail = reason.words.detail
            log.add("terminal lost")
            tryAgain(detail)
        case .closed:
            break
        default:
            if case let .ended(status) = reason { log.add("ended, status \(status.map(String.init) ?? "none")") }
            let words = reason.words
            state = .stopped(title: words.title, detail: words.detail)
        }
    }

    private func tryAgain(_ detail: String) {
        state = .waiting(detail)
        guard active else { return }
        let delay = min(0.3 * pow(2, Double(failures)), 10)
        failures += 1
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { self?.connect() }
        }
    }
}

/// Background thread to main thread. Output goes straight to the view, which takes it from any
/// thread and in order.
private final class Events: Listener, @unchecked Sendable {
    private weak var model: TerminalModel?
    private let generation: Int
    private weak var view: TerminalView?

    @MainActor init(model: TerminalModel, generation: Int, view: TerminalView) {
        (self.model, self.generation, self.view) = (model, generation, view)
    }

    private func onMain(_ body: @escaping @MainActor (TerminalModel) -> Void) {
        DispatchQueue.main.async { [weak model] in
            MainActor.assumeIsolated { if let model { body(model) } }
        }
    }

    func log(line: String) { onMain { $0.logged(line) } }
    func attached() { onMain { [generation] in $0.attached(generation) } }
    func output(data: Data) { view?.feed(byteArray: ArraySlice(data)) }
    func closed(reason: CloseReason) { onMain { [generation] in $0.closed(generation, reason) } }
}

extension TerminalModel: TerminalViewDelegate {
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        resized(cols: newCols, rows: newRows)
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if state == .attached { connection?.write(data: Data(data)) }
    }

    /// Only the host may fill the clipboard (a copy in tmux); it can never read it.
    func clipboardCopy(source: TerminalView, content: Data) {
        if let text = String(data: content, encoding: .utf8) { UIPasteboard.general.string = text }
    }

    func clipboardRead(source: TerminalView) -> Data? { nil }

    /// Links in terminal text are not opened in this version.
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func bell(source: TerminalView) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
