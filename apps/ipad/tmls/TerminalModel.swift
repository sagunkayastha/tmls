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
        case askHostKey(key: String, fingerprint: String)
        /// Over until the user does something
        case stopped(title: String, detail: String)
    }

    private(set) var state = State.connecting
    let name: String
    @ObservationIgnored let view: TerminalView

    @ObservationIgnored private var target: Target
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let acceptHostKey: (String) -> Void
    @ObservationIgnored private var connection: Session?
    /// Calls from an older connection are ignored
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var wasAttached = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var active = true
    @ObservationIgnored private var size: (cols: Int, rows: Int)?

    init(target: Target, log: AppLog, acceptHostKey: @escaping (String) -> Void) {
        self.target = target
        self.log = log
        self.acceptHostKey = acceptHostKey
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

    /// Starts once the view knows its size, so that tmux draws once and at the right size.
    private func resized(cols: Int, rows: Int) {
        guard cols > 1, rows > 1 else { return }
        let first = size == nil
        size = (cols, rows)
        if first { connect() } else { connection?.resize(cols: UInt32(cols), rows: UInt32(rows)) }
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

    func trust(_ key: String) {
        target.hostKey = key
        acceptHostKey(key)
        log.add("host key accepted by the user")
        connect()
    }

    func end() {
        retry?.cancel()
        generation += 1
        connection?.close()
        connection = nil
        _ = view.resignFirstResponder()
    }

    func sceneChanged(active: Bool) {
        guard active != self.active else { return }
        self.active = active
        log.add(active ? "app in front" : "app left")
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
        case let .hostKeyUnknown(key, fingerprint):
            log.add("new host: asking about its key")
            state = .askHostKey(key: key, fingerprint: fingerprint)
        case let .hostKeyChanged(fingerprint, accepted):
            log.add("REFUSED: the host key changed")
            state = .stopped(title: "Host key changed", detail: """
                This host shows another key than the one you accepted. Nothing was sent to it. \
                Someone may be in between, or the host was set up again.

                Accepted: \(accepted)
                Now: \(fingerprint)

                If you know why it changed, use Forget host key on the first screen.
                """)
        case .keyRefused:
            log.add("the host refused the key")
            state = .stopped(title: "Key not accepted",
                             detail: "Add this iPad's public key to ~/.ssh/authorized_keys of that user, then try again.")
        case let .ended(status):
            log.add("ended, status \(status.map(String.init) ?? "none")")
            state = switch status {
            case 0: .stopped(title: "Detached", detail: "The tmux session was detached or has ended.")
            case 127: .stopped(title: "No tmux", detail: "The host does not find the tmux command.")
            default: .stopped(title: "Not attached", detail: "tmux ended with an error. Is the session name right?")
            }
        case let .badInput(detail):
            log.add("not usable: \(detail)")
            state = .stopped(title: "Check the entries", detail: "Not usable: \(detail).")
        case let .unreachable(detail):
            log.add("no connection: \(detail)")
            if wasAttached {
                tryAgain(detail)
            } else {
                state = .stopped(title: "No connection", detail: """
                    \(detail)

                    If iPadOS asked to find devices on your local network, allow it and try again. \
                    The switch is in Settings > Privacy & Security > Local Network.
                    """)
            }
        case let .lost(detail):
            log.add("lost: \(detail)")
            tryAgain(detail)
        case .closed:
            break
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
